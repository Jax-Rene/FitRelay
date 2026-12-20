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

type geminiInteractionRequest struct {
	Model             string                `json:"model"`
	SystemInstruction string                `json:"system_instruction,omitempty"`
	Input             string                `json:"input"`
	Store             bool                  `json:"store"`
	ResponseFormat    *geminiResponseFormat `json:"response_format,omitempty"`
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
	apiKey := strings.TrimSpace(env("LLM_API_KEY", env("GEMINI_API_KEY", env("GOOGLE_API_KEY", ""))))
	if apiKey == "" {
		return nil
	}
	baseURL := strings.TrimRight(env("LLM_BASE_URL", env("GEMINI_BASE_URL", "https://generativelanguage.googleapis.com")), "/")
	apiVersion := strings.Trim(env("GEMINI_API_VERSION", "v1"), "/")
	if apiVersion == "" {
		apiVersion = "v1"
	}
	model := strings.TrimSpace(env("LLM_MODEL", env("GEMINI_MODEL", "gemini-4-hydrogen")))
	if model == "" {
		model = "gemini-4-hydrogen"
	}
	timeout, err := time.ParseDuration(env("LLM_TIMEOUT", env("GEMINI_TIMEOUT", "20s")))
	if err != nil || timeout <= 0 {
		timeout = 20 * time.Second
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
	inputJSON, err := json.Marshal(input)
	if err != nil {
		return fmt.Errorf("marshal %s input: %w", operation, err)
	}
	prompt := fmt.Sprintf("任务：%s。请根据以下输入返回符合约定的 JSON：\n%s", operation, inputJSON)
	payload, err := json.Marshal(geminiInteractionRequest{
		Model:             c.model,
		SystemInstruction: deepSeekSystemPrompt,
		Input:             prompt,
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

	response, err := c.client.Do(req)
	if err != nil {
		return fmt.Errorf("call Gemini: %w", err)
	}
	defer response.Body.Close()

	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("read Gemini response: %w", err)
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return fmt.Errorf("Gemini returned HTTP %d", response.StatusCode)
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

func geminiSchemaForOperation(operation string) map[string]any {
	if operation == "summarize_workout_facts" {
		return map[string]any{
			"type": "object",
			"properties": map[string]any{
				"headline":        map[string]any{"type": "string"},
				"factual_message": map[string]any{"type": "string"},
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
