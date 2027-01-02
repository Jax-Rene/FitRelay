package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"strings"
	"time"
)

type aiClient interface {
	providerName() string
	modelName() string
	completeJSON(ctx context.Context, operation string, input any, output any) error
}

func newAIClientFromEnv() aiClient {
	provider := strings.ToLower(strings.TrimSpace(env("LLM_PROVIDER", "")))
	switch provider {
	case "rules", "none", "local":
		return nil
	case "gemini":
		return newGeminiClientFromEnv()
	case "deepseek":
		if ds := newDeepSeekClientFromEnv(); ds != nil {
			return ds
		}
		return nil
	case "", "auto":
		if strings.TrimSpace(env("GEMINI_API_KEY", env("GOOGLE_API_KEY", ""))) != "" {
			return newGeminiClientFromEnv()
		}
		if strings.TrimSpace(env("DEEPSEEK_API_KEY", env("LLM_API_KEY", ""))) != "" {
			if ds := newDeepSeekClientFromEnv(); ds != nil {
				return ds
			}
		}
		return nil
	default:
		return nil
	}
}

type geminiClient struct {
	apiKey     string
	baseURL    string
	apiVersion string
	model      string
	client     *http.Client
}

type geminiResponseFormat struct {
	Type     string         `json:"type"`
	MimeType string         `json:"mime_type"`
	Schema   map[string]any `json:"schema,omitempty"`
}

type audioTranscriber interface {
	providerName() string
	modelName() string
	transcribeAudio(ctx context.Context, audioBase64 string, mimeType string) (string, error)
}

type geminiInteractionRequest struct {
	Model             string                `json:"model"`
	SystemInstruction string                `json:"system_instruction,omitempty"`
	Input             any                   `json:"input"`
	Store             bool                  `json:"store"`
	GenerationConfig  map[string]any        `json:"generation_config,omitempty"`
	ResponseFormat    *geminiResponseFormat `json:"response_format,omitempty"`
}

type geminiInputItem struct {
	Type     string `json:"type"`
	Text     string `json:"text,omitempty"`
	Data     string `json:"data,omitempty"`
	MimeType string `json:"mime_type,omitempty"`
}

type geminiHTTPError struct {
	StatusCode int
	Detail     string
}

func (e *geminiHTTPError) Error() string {
	if e.Detail != "" {
		return fmt.Sprintf("Gemini returned HTTP %d: %s", e.StatusCode, e.Detail)
	}
	return fmt.Sprintf("Gemini returned HTTP %d", e.StatusCode)
}

func safeGeminiErrorDetail(body []byte) string {
	cleaned := strings.Join(strings.Fields(string(body)), " ")
	if len(cleaned) > 300 {
		cleaned = cleaned[:300]
	}
	return cleaned
}

type geminiContent struct {
	Type string `json:"type"`
	Text string `json:"text"`
}

type geminiStep struct {
	Type    string          `json:"type"`
	Content []geminiContent `json:"content"`
}

type geminiInteractionResponse struct {
	ID     string       `json:"id"`
	Status string       `json:"status"`
	Steps  []geminiStep `json:"steps"`
}

func newGeminiClientFromEnv() aiClient {
	apiKey := strings.TrimSpace(env("GEMINI_API_KEY", env("GOOGLE_API_KEY", env("LLM_API_KEY", ""))))
	if apiKey == "" {
		return nil
	}
	baseURL := strings.TrimRight(env("GEMINI_BASE_URL", "https://generativelanguage.googleapis.com"), "/")
	apiVersion := strings.Trim(env("GEMINI_API_VERSION", "v1"), "/")
	if apiVersion == "" {
		apiVersion = "v1"
	}
	model := strings.TrimSpace(env("GEMINI_MODEL", ""))
	if model == "" {
		candidate := strings.TrimSpace(env("LLM_MODEL", ""))
		if strings.HasPrefix(strings.ToLower(candidate), "gemini") {
			model = candidate
		}
	}
	if model == "" {
		model = "gemini-4-hydrogen"
	}
	timeout, err := time.ParseDuration(env("GEMINI_TIMEOUT", env("LLM_TIMEOUT", "22s")))
	if err != nil || timeout <= 0 {
		timeout = 22 * time.Second
	}
	return &geminiClient{
		apiKey:     apiKey,
		baseURL:    baseURL,
		apiVersion: apiVersion,
		model:      model,
		client:     &http.Client{Timeout: timeout},
	}
}

func (c *geminiClient) providerName() string {
	return "gemini"
}

func (c *geminiClient) modelName() string {
	return c.model
}

func (c *geminiClient) completeJSON(ctx context.Context, operation string, input any, output any) error {
	var userContent any
	instruction := deepSeekSystemPrompt
	if source, ok := input.(courseSource); ok && operation == importOperation {
		instruction = importPrompt
		parts := []geminiInputItem{{Type: "text", Text: "请抄录以下课程资料。\n" + source.Text}}
		for _, img := range source.Images {
			parts = append(parts, geminiInputItem{Type: "image", Data: img.Data, MimeType: img.MimeType})
		}
		userContent = parts
	} else {
		inputJSON, err := json.Marshal(input)
		if err != nil {
			return fmt.Errorf("marshal %s input: %w", operation, err)
		}
		userContent = fmt.Sprintf("任务：%s。请根据以下输入返回符合约定的 JSON：\n%s", operation, inputJSON)
	}
	payload, err := json.Marshal(geminiInteractionRequest{
		Model:             c.model,
		SystemInstruction: instruction,
		Input:             userContent,
		Store:             false,
		ResponseFormat: &geminiResponseFormat{
			Type:     "text",
			MimeType: "application/json",
			Schema:   geminiSchemaForOperation(operation),
		},
	})
	if err != nil {
		return fmt.Errorf("marshal Gemini request: %w", err)
	}
	endpoint := fmt.Sprintf("%s/%s/interactions", c.baseURL, c.apiVersion)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return fmt.Errorf("create Gemini request: %w", err)
	}
	req.Header.Set("x-goog-api-key", c.apiKey)
	req.Header.Set("Content-Type", "application/json")

	response, err := clientForOperation(c.client, operation).Do(req)
	if err != nil {
		return fmt.Errorf("call Gemini: %w", err)
	}
	defer response.Body.Close()

	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("read Gemini response: %w", err)
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return &geminiHTTPError{
			StatusCode: response.StatusCode,
			Detail:     safeGeminiErrorDetail(body),
		}
	}

	var interaction geminiInteractionResponse
	if err := json.Unmarshal(body, &interaction); err != nil {
		return fmt.Errorf("decode Gemini response envelope: %w", err)
	}
	if interaction.Status != "completed" {
		return fmt.Errorf("Gemini interaction status=%q", interaction.Status)
	}

	content := extractGeminiOutputText(interaction.Steps)
	if content == "" {
		return errors.New("Gemini returned empty JSON content")
	}
	return decodeStrictJSON("Gemini", content, output)
}

func extractGeminiOutputText(steps []geminiStep) string {
	var parts []string
	// Collect trailing consecutive model_output text parts per Interactions API spec.
	for i := len(steps) - 1; i >= 0; i-- {
		step := steps[i]
		if step.Type != "model_output" {
			if len(parts) > 0 {
				break
			}
			continue
		}
		var stepTexts []string
		for _, item := range step.Content {
			if item.Type == "text" && item.Text != "" {
				stepTexts = append(stepTexts, item.Text)
			}
		}
		if len(stepTexts) > 0 {
			parts = append(stepTexts, parts...)
		}
	}
	return strings.TrimSpace(strings.Join(parts, ""))
}

type geminiTranscriber struct {
	apiKey          string
	baseURL         string
	primaryVersion  string
	primaryModel    string
	fallbackVersion string
	fallbackModel   string
	client          *http.Client
}

func newGeminiTranscriberFromEnv() audioTranscriber {
	apiKey := strings.TrimSpace(env("GEMINI_API_KEY", env("GOOGLE_API_KEY", "")))
	if apiKey == "" && strings.ToLower(strings.TrimSpace(env("LLM_PROVIDER", ""))) == "gemini" {
		apiKey = strings.TrimSpace(env("LLM_API_KEY", ""))
	}
	if apiKey == "" {
		return nil
	}
	baseURL := strings.TrimRight(env("GEMINI_BASE_URL", "https://generativelanguage.googleapis.com"), "/")
	primaryVersion := strings.Trim(env("GEMINI_TRANSCRIBE_API_VERSION", "v1beta"), "/")
	if primaryVersion == "" {
		primaryVersion = "v1beta"
	}
	primaryModel := strings.TrimSpace(env("GEMINI_TRANSCRIBE_MODEL", "gemini-transcribe-1"))
	if primaryModel == "" {
		primaryModel = "gemini-transcribe-1"
	}
	fallbackVersion := strings.Trim(env("GEMINI_API_VERSION", "v1"), "/")
	if fallbackVersion == "" {
		fallbackVersion = "v1"
	}
	fallbackModel := strings.TrimSpace(env("GEMINI_MODEL", "gemini-4-hydrogen"))
	if fallbackModel == "" {
		fallbackModel = "gemini-4-hydrogen"
	}
	timeout, err := time.ParseDuration(env("GEMINI_TRANSCRIBE_TIMEOUT", "30s"))
	if err != nil || timeout <= 0 {
		timeout = 30 * time.Second
	}
	return &geminiTranscriber{
		apiKey:          apiKey,
		baseURL:         baseURL,
		primaryVersion:  primaryVersion,
		primaryModel:    primaryModel,
		fallbackVersion: fallbackVersion,
		fallbackModel:   fallbackModel,
		client:          &http.Client{Timeout: timeout},
	}
}

func (t *geminiTranscriber) providerName() string {
	return "gemini"
}

func (t *geminiTranscriber) modelName() string {
	return t.primaryModel
}

func (t *geminiTranscriber) transcribeAudio(ctx context.Context, audioBase64 string, mimeType string) (string, error) {
	text, err := t.callTranscribe(ctx, t.primaryVersion, t.primaryModel, audioBase64, mimeType)
	if err == nil {
		return text, nil
	}
	var httpErr *geminiHTTPError
	if errors.As(err, &httpErr) && (httpErr.StatusCode == http.StatusBadRequest || httpErr.StatusCode == http.StatusNotFound) && t.fallbackModel != "" && (t.fallbackModel != t.primaryModel || t.fallbackVersion != t.primaryVersion) {
		return t.callTranscribe(ctx, t.fallbackVersion, t.fallbackModel, audioBase64, mimeType)
	}
	return "", err
}

func (t *geminiTranscriber) callTranscribe(ctx context.Context, apiVersion, model, audioBase64, mimeType string) (string, error) {
	normalizedMime := normalizeAudioMimeType(mimeType)
	var input []geminiInputItem
	var generationConfig map[string]any
	if strings.Contains(strings.ToLower(model), "transcribe") {
		input = []geminiInputItem{
			{Type: "audio", Data: audioBase64, MimeType: normalizedMime},
		}
		generationConfig = map[string]any{
			"transcription_config": map[string]any{
				"mode":           "smart",
				"language_codes": []string{"zh-CN"},
			},
		}
	} else {
		input = []geminiInputItem{
			{Type: "text", Text: "请把这段健身用户的中文语音准确转写为简体中文纯文本。只输出转写后的句子，不要添加解释、引号或前缀。"},
			{Type: "audio", Data: audioBase64, MimeType: normalizedMime},
		}
	}
	payload, err := json.Marshal(geminiInteractionRequest{
		Model:            model,
		Input:            input,
		Store:            false,
		GenerationConfig: generationConfig,
	})
	if err != nil {
		return "", fmt.Errorf("marshal Gemini transcribe request: %w", err)
	}
	endpoint := fmt.Sprintf("%s/%s/interactions", t.baseURL, apiVersion)
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(payload))
	if err != nil {
		return "", fmt.Errorf("create Gemini transcribe request: %w", err)
	}
	req.Header.Set("x-goog-api-key", t.apiKey)
	req.Header.Set("Content-Type", "application/json")

	response, err := t.client.Do(req)
	if err != nil {
		return "", fmt.Errorf("call Gemini transcribe: %w", err)
	}
	defer response.Body.Close()

	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return "", fmt.Errorf("read Gemini transcribe response: %w", err)
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return "", &geminiHTTPError{
			StatusCode: response.StatusCode,
			Detail:     safeGeminiErrorDetail(body),
		}
	}

	var interaction geminiInteractionResponse
	if err := json.Unmarshal(body, &interaction); err != nil {
		return "", fmt.Errorf("decode Gemini transcribe envelope: %w", err)
	}
	if interaction.Status != "completed" {
		return "", fmt.Errorf("Gemini transcribe status=%q", interaction.Status)
	}

	text := strings.TrimSpace(extractGeminiOutputText(interaction.Steps))
	if text == "" {
		return "", errors.New("Gemini transcribe returned empty text")
	}
	return text, nil
}

func geminiSchemaForOperation(operation string) map[string]any {
	if operation == importOperation {
		return importSchema()
	}
	if operation == "coach_chat" {
		return map[string]any{
			"type": "object",
			"properties": map[string]any{
				"reply": map[string]any{"type": "string"},
				"mood":  map[string]any{"type": "string", "enum": []string{"wave", "night", "cheer", "rest", "ready", "proud"}},
				"new_memories": map[string]any{
					"type": "array",
					"items": map[string]any{
						"type": "object",
						"properties": map[string]any{
							"memory_type": map[string]any{"type": "string", "enum": []string{"preference", "constraint", "habit", "context", "communication"}},
							"content":     map[string]any{"type": "string"},
							"replaces_id": map[string]any{"type": "string"},
						},
						"required": []string{"memory_type", "content"},
					},
				},
			},
			"required": []string{"reply", "mood", "new_memories"},
		}
	}
	if operation == "coach_greeting" {
		return map[string]any{
			"type": "object",
			"properties": map[string]any{
				"greeting": map[string]any{"type": "string"},
				"mood":     map[string]any{"type": "string", "enum": []string{"wave", "night", "cheer", "rest", "ready", "proud"}},
				"tag":      map[string]any{"type": "string"},
			},
			"required": []string{"greeting", "mood", "tag"},
		}
	}
	if operation == "summarize_workout_facts" {
		return map[string]any{
			"type": "object",
			"properties": map[string]any{
				"headline":        map[string]any{"type": "string"},
				"factual_message": map[string]any{"type": "string"},
				"coach_comment":   map[string]any{"type": "string"},
				"grounded_facts": map[string]any{
					"type":  "array",
					"items": map[string]any{"type": "string"},
				},
			},
			"required": []string{"headline", "factual_message", "grounded_facts"},
		}
	}
	return map[string]any{
		"type": "object",
		"properties": map[string]any{
			"plan_id":            map[string]any{"type": "string"},
			"title":              map[string]any{"type": "string"},
			"session_type":       map[string]any{"type": "string", "enum": []string{"recovery_full_body", "full_body", "upper_body", "lower_body", "mixed", "cardio_support"}},
			"goal_summary":       map[string]any{"type": "string"},
			"coach_message":      map[string]any{"type": "string"},
			"estimated_minutes":  map[string]any{"type": "integer"},
			"intensity_guidance": map[string]any{"type": "string"},
			"exercises": map[string]any{
				"type": "array",
				"items": map[string]any{
					"type": "object",
					"properties": map[string]any{
						"item_id":                 map[string]any{"type": "string"},
						"order_index":             map[string]any{"type": "integer"},
						"block_type":              map[string]any{"type": "string", "enum": []string{"warmup", "strength", "core", "cardio", "cooldown"}},
						"exercise_slug":           map[string]any{"type": "string"},
						"sets":                    map[string]any{"type": "integer"},
						"reps_min":                map[string]any{"type": "integer"},
						"reps_max":                map[string]any{"type": "integer"},
						"target_duration_seconds": map[string]any{"type": "integer"},
						"target_rir":              map[string]any{"type": "integer"},
						"rest_seconds":            map[string]any{"type": "integer"},
						"suggested_load_kg":       map[string]any{"type": "number"},
						"load_basis":              map[string]any{"type": "string", "enum": []string{"explore", "previous_session", "user_input", "conservative_adjustment"}},
						"cue":                     map[string]any{"type": "string"},
						"alternative_slugs": map[string]any{
							"type":  "array",
							"items": map[string]any{"type": "string"},
						},
					},
					"required": []string{"item_id", "order_index", "block_type", "exercise_slug", "sets", "target_rir", "rest_seconds", "load_basis", "cue", "alternative_slugs"},
				},
			},
		},
		"required": []string{"plan_id", "title", "session_type", "goal_summary", "coach_message", "estimated_minutes", "intensity_guidance", "exercises"},
	}
}
