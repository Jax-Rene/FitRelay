package main

import (
	"context"
	"encoding/json"
	"log"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

const defaultGeminiLiveWSURL = "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"

var liveWSUpgrader = websocket.Upgrader{
	ReadBufferSize:  4096,
	WriteBufferSize: 4096,
	CheckOrigin:     func(*http.Request) bool { return true },
}

func resolveGeminiLiveConfig() (wsURL string, apiKey string, model string) {
	apiKey = strings.TrimSpace(env("GEMINI_API_KEY", env("GOOGLE_API_KEY", "")))
	if apiKey == "" && strings.ToLower(strings.TrimSpace(env("LLM_PROVIDER", ""))) == "gemini" {
		apiKey = strings.TrimSpace(env("LLM_API_KEY", ""))
	}
	wsURL = strings.TrimSpace(env("GEMINI_WS_URL", defaultGeminiLiveWSURL))
	if wsURL == "" {
		wsURL = defaultGeminiLiveWSURL
	}
	model = strings.TrimSpace(env("GEMINI_LIVE_TRANSCRIBE_MODEL", "models/gemini-transcribe-live-1"))
	if model == "" {
		model = "models/gemini-transcribe-live-1"
	}
	if !strings.HasPrefix(model, "models/") {
		model = "models/" + model
	}
	return wsURL, apiKey, model
}

func (s *server) liveTranscribe(w http.ResponseWriter, r *http.Request) {
	id, ok := s.authenticateRequest(w, r)
	if !ok {
		return
	}
	wsURL, apiKey, model := resolveGeminiLiveConfig()
	if apiKey == "" {
		writeError(w, http.StatusServiceUnavailable, "voice_not_configured", "服务端尚未配置 Gemini 语音密钥（GEMINI_API_KEY）。", "", false)
		return
	}

	clientConn, err := liveWSUpgrader.Upgrade(w, r, nil)
	if err != nil {
		log.Printf("live voice upgrade failed installation_id=%s err=%v", id, err)
		return
	}
	defer clientConn.Close()

	var clientMu sync.Mutex
	sendClient := func(payload map[string]any) error {
		clientMu.Lock()
		defer clientMu.Unlock()
		_ = clientConn.SetWriteDeadline(time.Now().Add(5 * time.Second))
		return clientConn.WriteJSON(payload)
	}

	dialCtx, cancelDial := context.WithTimeout(r.Context(), 10*time.Second)
	defer cancelDial()
	headers := http.Header{}
	headers.Set("x-goog-api-key", apiKey)
	upstreamConn, resp, err := websocket.DefaultDialer.DialContext(dialCtx, wsURL, headers)
	if err != nil {
		status := 0
		if resp != nil {
			status = resp.StatusCode
		}
		log.Printf("live voice upstream dial failed status=%d err=%v", status, err)
		_ = sendClient(map[string]any{
			"type":    "error",
			"message": "无法连接实时语音服务，已准备自动切换整段识别。",
		})
		return
	}
	defer upstreamConn.Close()

	setupMsg := map[string]any{
		"setup": map[string]any{
			"model": model,
			"generationConfig": map[string]any{
				"responseModalities": []string{"TEXT"},
				"speechConfig":       map[string]any{"voiceConfig": map[string]any{}},
			},
			"inputAudioTranscription": map[string]any{
				"mode": "SMART",
				"customVocabulary": []string{
					"随练", "腿举", "高位下拉", "卧推", "哑铃", "杠铃", "深蹲", "硬拉",
					"有氧", "热身", "上肢", "下肢", "肩部", "核心", "坐姿划船", "蝴蝶机",
				},
			},
		},
	}
	if err := upstreamConn.WriteJSON(setupMsg); err != nil {
		log.Printf("live voice setup send failed err=%v", err)
		_ = sendClient(map[string]any{
			"type":    "error",
			"message": "实时语音初始化失败，请重试。",
		})
		return
	}

	done := make(chan struct{})
	var closeOnce sync.Once
	finish := func() {
		closeOnce.Do(func() {
			close(done)
			_ = upstreamConn.Close()
			_ = clientConn.Close()
		})
	}
	defer finish()

	// Upstream Gemini -> client relay
	go func() {
		defer finish()
		for {
			_, msgBytes, err := upstreamConn.ReadMessage()
			if err != nil {
				return
			}
			var raw map[string]any
			if err := json.Unmarshal(msgBytes, &raw); err != nil {
				continue
			}
			if _, hasSetup := raw["setupComplete"]; hasSetup {
				if err := sendClient(map[string]any{"type": "ready"}); err != nil {
					return
				}
				continue
			}
			sc, _ := raw["serverContent"].(map[string]any)
			if sc == nil {
				continue
			}
			if interim, ok := sc["interimInputTranscription"].(map[string]any); ok {
				text, _ := interim["text"].(string)
				if err := sendClient(map[string]any{"type": "interim", "text": text}); err != nil {
					return
				}
			}
			if finalTx, ok := sc["inputTranscription"].(map[string]any); ok {
				text, _ := finalTx["text"].(string)
				if err := sendClient(map[string]any{"type": "final", "text": text}); err != nil {
					return
				}
			}
			turnComplete, _ := sc["turnComplete"].(bool)
			genComplete, _ := sc["generationComplete"].(bool)
			if turnComplete || genComplete {
				if err := sendClient(map[string]any{"type": "done"}); err != nil {
					return
				}
			}
		}
	}()

	// Client -> upstream Gemini relay
	clientConn.SetReadLimit(1 << 20)
	for {
		var msg struct {
			Type string `json:"type"`
			Data string `json:"data"`
		}
		if err := clientConn.ReadJSON(&msg); err != nil {
			break
		}
		switch msg.Type {
		case "audio":
			if strings.TrimSpace(msg.Data) == "" {
				continue
			}
			upstreamPayload := map[string]any{
				"realtimeInput": map[string]any{
					"audio": map[string]any{
						"data":     msg.Data,
						"mimeType": "audio/pcm;rate=16000",
					},
				},
			}
			if err := upstreamConn.WriteJSON(upstreamPayload); err != nil {
				return
			}
		case "end":
			upstreamPayload := map[string]any{
				"realtimeInput": map[string]any{
					"audioStreamEnd": true,
				},
			}
			if err := upstreamConn.WriteJSON(upstreamPayload); err != nil {
				return
			}
		}
	}
}
