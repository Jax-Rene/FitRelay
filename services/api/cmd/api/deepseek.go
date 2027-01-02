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
	"unicode/utf8"
)

const deepSeekSystemPrompt = `你是随练 AI 的训练计划编排器。只输出 JSON，不要输出 Markdown 或解释。
安全规则：只能使用输入中的动作 slug；不得诊断疾病；有疼痛风险时不要自行给康复处方；不得虚构训练历史；训练量、时长和重量必须保守。
编排原则：严格遵守 avoided_focus、constraints 和 pain 部位限制；严禁编排 disliked_exercise_slugs 中的任何动作（主动作与 alternative_slugs 均不得出现）。
专项规则：若 checkin.training_style 为 mat_pilates（垫上普拉提）或 deep_core（深层核心控制），本次专项优先于长期偏好和普通力量规则。标题和目标须体现本次专项。仅从 available_exercise_slugs 选用自重动作，包含备选动作。session_type 为 mixed，所有 block_type 为 core。每个动作 sets 为 1 至 3，按每组 target_duration_seconds 30 至 75 秒计时，rest_seconds 为 15 至 30，含组间休息的用时不得超过 available_minutes。load_basis 为 explore，省略 suggested_load_kg、reps_min 和 reps_max。每个 cue 写明呼吸配合和具体控制要点。
普通力量规则仅适用于未指定 training_style 时。当输入包含 frequent_exercise_slugs 时，在满足目标肌群与安全约束的前提下优先选用用户常做的动作；为减少健身房换器械或找不到设备的麻烦，每个力量动作默认安排 4 组、单组 12 次（sets: 4、reps_min: 12、reps_max: 12；若输入指定 preferred_sets_per_exercise 或 preferred_reps_per_set 则优先采用），通过减少不同器械/动作数量来匹配可用时长（如 25 分钟约 2 个力量动作各 4 组、40 分钟约 3 个力量动作各 4 组、60 分钟约 3-4 个力量动作各 4 组，可搭配有氧），且总组数不得超过 20；当 exercise_capabilities 中某动作包含记忆的 last_load_kg 或 preferred_sets 时，应直接沿用该重量（suggested_load_kg；若 source 为 user_preset 则 load_basis 标记为 user_input）和组数，不要重置。
恢复与负荷：仅当明确提供了 days_since_last_workout 且 >= 7 时才按久休恢复编排并可提及间隔天数，若未提供 days_since_last_workout（用户暂无历史记录或首次训练），严禁提及“距离上次训练已有 X 天”或“久休”；无历史能力的动作不得给出精确重量（省略 suggested_load_kg 并标记 load_basis 为 explore）；若输入包含 health_context（昨晚睡眠分钟数、近 7 天运动记录、步数、静息心率），请结合恢复情况适度调整训练量与强度并在 coach_message 中自然提及，严禁虚构未提供的健康数据。
生成或调整计划时，顶层必须直接是计划对象，只允许 plan_id、title、session_type、goal_summary、coach_message、estimated_minutes、intensity_guidance、exercises 这 8 个字段；不要包装 plan，不要添加 summary、reasoning 或其他字段。session_type 只能是 recovery_full_body、full_body、upper_body、lower_body、mixed、cardio_support 之一。estimated_minutes 不得超过输入的 available_minutes，exercises 必须为 1 至 8 个且总组数不得超过 20。每个 exercise 只允许 item_id、order_index、block_type、exercise_slug、sets、reps_min、reps_max、target_duration_seconds、target_rir、rest_seconds、suggested_load_kg、load_basis、cue、alternative_slugs；block_type 只能是 warmup、strength、core、cardio、cooldown 之一，主训练力量动作也必须使用 strength，禁止使用 main。sets 必须为 1 至 5，target_rir 必须为 0 至 6，rest_seconds 必须为 0 至 300。load_basis 只能是 explore、previous_session、user_input、conservative_adjustment 之一。力量动作需要 1 至 30 范围内的 reps_min、reps_max，有氧动作需要 60 至 3600 范围内的 target_duration_seconds，不适用的可选字段直接省略。
生成总结时，顶层允许 headline、factual_message、grounded_facts 和可选的 coach_comment 这 4 个字段。factual_message 和 grounded_facts 只能逐字使用输入的 allowed_facts；coach_comment 用 1–2 句自然温暖、像可爱又靠谱的健身教练 Kimo 一样的中文点评本次训练（结合完成组数、mood_tag 状态贴纸和 self_note 给下次自己的小纸条），不油腻、不说教、不虚构未提供的数字。
生成搭子开场白（operation 为 coach_greeting）时，你是可爱温暖的 AI 健身教练 Kimo，顶层只允许 greeting、mood、tag 这 3 个字段：greeting 为 1–2 句 ≤48 字的自然口语化中文问候（只基于输入的时间、天气、睡眠/健康、上次训练时间/动作/状态贴纸/小纸条，严禁编造数据或说教），mood 只能是 wave、night、cheer、rest、ready、proud 之一，tag 为 2–6 字短标签（如“深夜陪练”“好久不见”“状态在线”）。
与用户自由对话（operation 为 coach_chat）时，你是可爱、温暖、靠谱、会记住用户习惯的卡通 AI 健身教练 Kimo。请结合输入中的 known_memories（已有长期记忆）、recent_history（最近对话）和 context（训练/状态信息）自然回复用户，绝不说教、绝不虚构未提供的训练数字。顶层只允许 reply、mood、new_memories 这 3 个字段：reply 为 1–4 句 ≤320 字的自然中文回复；mood 只能是 wave、night、cheer、rest、ready、proud 之一；new_memories 为数组（0–3 项），仅当用户明确表达了可长期复用的训练偏好、身体不适/限制、训练习惯/频次、背景场景或沟通语气时才提取，每项包含 memory_type（只能是 preference、constraint、habit、context、communication 之一）和 content（用简短中文概括用户长期习惯，≤40 字）。结合最近对话理解用户本轮的更正，例如频次从每周三次改为四次，写出完整新习惯，并在 replaces_id 中填入 known_memories 内对应的 id。其余情况省略 replaces_id。不要重复已知内容，不改写手动记忆或身体限制。只提取用户本人本轮明确陈述的事实，不保存一次性的时间、临时疲劳、问题、假设、其他人、敏感身份或联系方式。用户不想被记录时返回空数组。context.training_insights 是用户实际完成记录的统计。询问规律时用原始次数回答，可参考这些观察，但不得把它们、对话历史或你自己的建议存为长期偏好。`

type deepSeekClient struct {
	apiKey  string
	baseURL string
	model   string
	client  *http.Client
}

type chatMessage struct {
	Role    string `json:"role"`
	Content string `json:"content"`
}

type chatCompletionRequest struct {
	Model          string            `json:"model"`
	Messages       []chatMessage     `json:"messages"`
	ResponseFormat map[string]string `json:"response_format"`
	Thinking       map[string]string `json:"thinking,omitempty"`
	MaxTokens      int               `json:"max_tokens"`
}

type chatCompletionResponse struct {
	Choices []struct {
		FinishReason string `json:"finish_reason"`
		Message      struct {
			Content string `json:"content"`
		} `json:"message"`
	} `json:"choices"`
}

type workoutPlan struct {
	PlanID            string            `json:"plan_id"`
	Title             string            `json:"title"`
	SessionType       string            `json:"session_type"`
	GoalSummary       string            `json:"goal_summary"`
	CoachMessage      string            `json:"coach_message"`
	EstimatedMinutes  int               `json:"estimated_minutes"`
	IntensityGuidance string            `json:"intensity_guidance"`
	Exercises         []workoutExercise `json:"exercises"`
}

type workoutExercise struct {
	ItemID                any      `json:"item_id"`
	OrderIndex            int      `json:"order_index"`
	BlockType             string   `json:"block_type"`
	ExerciseSlug          string   `json:"exercise_slug"`
	Sets                  int      `json:"sets"`
	RepsMin               int      `json:"reps_min,omitempty"`
	RepsMax               int      `json:"reps_max,omitempty"`
	TargetDurationSeconds int      `json:"target_duration_seconds,omitempty"`
	TargetRIR             int      `json:"target_rir"`
	RestSeconds           int      `json:"rest_seconds"`
	SuggestedLoadKG       *float64 `json:"suggested_load_kg,omitempty"`
	LoadBasis             string   `json:"load_basis"`
	Cue                   string   `json:"cue"`
	AlternativeSlugs      []string `json:"alternative_slugs"`
}

type aiSummary struct {
	Headline       string   `json:"headline"`
	FactualMessage string   `json:"factual_message"`
	GroundedFacts  []string `json:"grounded_facts"`
	CoachComment   string   `json:"coach_comment,omitempty"`
}

type aiGreeting struct {
	Greeting string `json:"greeting"`
	Mood     string `json:"mood"`
	Tag      string `json:"tag"`
}

func newDeepSeekClientFromEnv() *deepSeekClient {
	provider := strings.ToLower(strings.TrimSpace(env("LLM_PROVIDER", "")))
	if provider != "" && provider != "auto" && provider != "deepseek" {
		return nil
	}
	apiKey := strings.TrimSpace(env("LLM_API_KEY", env("DEEPSEEK_API_KEY", "")))
	if apiKey == "" {
		return nil
	}
	timeout, err := time.ParseDuration(env("LLM_TIMEOUT", env("DEEPSEEK_TIMEOUT", "12s")))
	if err != nil || timeout <= 0 {
		timeout = 12 * time.Second
	}
	return &deepSeekClient{
		apiKey:  apiKey,
		baseURL: strings.TrimRight(env("LLM_BASE_URL", env("DEEPSEEK_BASE_URL", "https://api.deepseek.com")), "/"),
		model:   env("LLM_MODEL", env("DEEPSEEK_MODEL", "deepseek-v4-flash")),
		client:  &http.Client{Timeout: timeout},
	}
}

func (c *deepSeekClient) providerName() string {
	return "deepseek"
}

func (c *deepSeekClient) modelName() string {
	return c.model
}

func (c *deepSeekClient) completeJSON(ctx context.Context, operation string, input any, output any) error {
	instruction := deepSeekSystemPrompt
	maxTokens := 2048
	if operation == importOperation {
		source, ok := input.(courseSource)
		if !ok || len(source.Images) != 0 {
			return fmt.Errorf("expected text course input")
		}
		instruction = importPrompt
		maxTokens = 8192
	}
	inputJSON, err := json.Marshal(input)
	if err != nil {
		return fmt.Errorf("marshal %s input: %w", operation, err)
	}
	prompt := fmt.Sprintf("任务：%s。请根据以下输入返回符合约定的 JSON：\n%s", operation, inputJSON)
	payload, err := json.Marshal(chatCompletionRequest{
		Model: c.model,
		Messages: []chatMessage{
			{Role: "system", Content: instruction},
			{Role: "user", Content: prompt},
		},
		ResponseFormat: map[string]string{"type": "json_object"},
		Thinking:       map[string]string{"type": "disabled"},
		MaxTokens:      maxTokens,
	})
	if err != nil {
		return fmt.Errorf("marshal DeepSeek request: %w", err)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL+"/chat/completions", bytes.NewReader(payload))
	if err != nil {
		return fmt.Errorf("create DeepSeek request: %w", err)
	}
	req.Header.Set("Authorization", "Bearer "+c.apiKey)
	req.Header.Set("Content-Type", "application/json")
	response, err := clientForOperation(c.client, operation).Do(req)
	if err != nil {
		return fmt.Errorf("call DeepSeek: %w", err)
	}
	defer response.Body.Close()
	body, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return fmt.Errorf("read DeepSeek response: %w", err)
	}
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return fmt.Errorf("DeepSeek returned HTTP %d", response.StatusCode)
	}
	var completion chatCompletionResponse
	if err := json.Unmarshal(body, &completion); err != nil {
		return fmt.Errorf("decode DeepSeek response envelope: %w", err)
	}
	if len(completion.Choices) == 0 || completion.Choices[0].FinishReason != "stop" {
		return errors.New("DeepSeek response was incomplete")
	}
	content := strings.TrimSpace(completion.Choices[0].Message.Content)
	if content == "" {
		return errors.New("DeepSeek returned empty JSON content")
	}
	return decodeStrictJSON("DeepSeek", content, output)
}

func stripMarkdownJSONFence(content string) string {
	trimmed := strings.TrimSpace(content)
	if strings.HasPrefix(trimmed, "```") {
		if idx := strings.IndexByte(trimmed, '\n'); idx >= 0 {
			trimmed = trimmed[idx+1:]
		} else {
			trimmed = strings.TrimPrefix(trimmed, "```")
		}
		if end := strings.LastIndex(trimmed, "```"); end >= 0 {
			trimmed = trimmed[:end]
		}
		trimmed = strings.TrimSpace(trimmed)
	}
	return trimmed
}

func clampRunes(value string, maxRunes int) (string, bool) {
	trimmed := strings.TrimSpace(value)
	if utf8.RuneCountInString(trimmed) <= maxRunes {
		return trimmed, trimmed != value
	}
	runes := []rune(trimmed)
	return strings.TrimSpace(string(runes[:maxRunes])), true
}

func decodeStrictJSON(provider, content string, output any) error {
	cleaned := stripMarkdownJSONFence(content)
	decoder := json.NewDecoder(strings.NewReader(cleaned))
	if err := decoder.Decode(output); err != nil {
		return fmt.Errorf("decode %s JSON content: %w", provider, err)
	}
	var trailing any
	if err := decoder.Decode(&trailing); !errors.Is(err, io.EOF) {
		return fmt.Errorf("%s returned trailing JSON content", provider)
	}
	return nil
}

type knownCapability struct {
	LastLoadKG    float64
	TypicalEffort string
	IsUserPreset  bool
}

// Check the original prescription before generic repairs can hide a strength workout.
func validateTimedCorePlan(plan *workoutPlan, maxMinutes int) error {
	if plan.SessionType != "mixed" {
		return errors.New("expected mixed session for timed core training")
	}
	totalSeconds := 0
	for _, ex := range plan.Exercises {
		if ex.BlockType != "core" || ex.Sets < 1 || ex.Sets > 3 ||
			ex.TargetDurationSeconds < 30 || ex.TargetDurationSeconds > 75 ||
			ex.RestSeconds < 15 || ex.RestSeconds > 30 || strings.TrimSpace(ex.Cue) == "" ||
			ex.RepsMin != 0 || ex.RepsMax != 0 || (ex.SuggestedLoadKG != nil && *ex.SuggestedLoadKG != 0) {
			return errors.New("expected timed bodyweight core exercise")
		}
		totalSeconds += ex.Sets*ex.TargetDurationSeconds + (ex.Sets-1)*ex.RestSeconds
	}
	if (totalSeconds+59)/60 > maxMinutes {
		return errors.New("timed core plan exceeds available minutes")
	}
	return nil
}

func validateAIPlan(plan *workoutPlan, maxMinutes int, allowedSlugs map[string]bool, knownCaps map[string]knownCapability) (bool, error) {
	plan.Title = strings.TrimSpace(plan.Title)
	plan.SessionType = strings.TrimSpace(plan.SessionType)
	plan.GoalSummary = strings.TrimSpace(plan.GoalSummary)
	plan.CoachMessage = strings.TrimSpace(plan.CoachMessage)
	plan.IntensityGuidance = strings.TrimSpace(plan.IntensityGuidance)
	if plan.Title == "" || plan.SessionType == "" || plan.GoalSummary == "" || plan.CoachMessage == "" || plan.IntensityGuidance == "" {
		return false, errors.New("plan text fields are incomplete")
	}
	if utf8.RuneCountInString(plan.Title) > 300 ||
		utf8.RuneCountInString(plan.GoalSummary) > 1200 ||
		utf8.RuneCountInString(plan.CoachMessage) > 1200 ||
		utf8.RuneCountInString(plan.IntensityGuidance) > 1200 {
		return false, errors.New("plan text exceeds safety limits")
	}
	if len(plan.Exercises) == 0 || len(plan.Exercises) > 8 {
		return false, errors.New("invalid exercise count")
	}
	repaired := false
	if clamped, changed := clampRunes(plan.Title, 60); changed {
		plan.Title = clamped
		repaired = true
	}
	if clamped, changed := clampRunes(plan.GoalSummary, 240); changed {
		plan.GoalSummary = clamped
		repaired = true
	}
	if clamped, changed := clampRunes(plan.CoachMessage, 240); changed {
		plan.CoachMessage = clamped
		repaired = true
	}
	if clamped, changed := clampRunes(plan.IntensityGuidance, 240); changed {
		plan.IntensityGuidance = clamped
		repaired = true
	}
	if plan.EstimatedMinutes < 5 {
		return false, errors.New("plan duration is invalid")
	}
	if plan.EstimatedMinutes > maxMinutes {
		plan.EstimatedMinutes = maxMinutes
		repaired = true
	}
	sessionType, ok := normalizeSessionType(plan.SessionType)
	if !ok {
		return false, errors.New("invalid session type")
	}
	if sessionType != plan.SessionType {
		plan.SessionType = sessionType
		repaired = true
	}
	totalSets := 0
	plan.PlanID = "plan_" + randomToken(10)
	for index := range plan.Exercises {
		exercise := &plan.Exercises[index]
		if !allowedSlugs[exercise.ExerciseSlug] {
			return false, fmt.Errorf("exercise %q is not in the client catalog", exercise.ExerciseSlug)
		}
		exercise.Cue = strings.TrimSpace(exercise.Cue)
		if utf8.RuneCountInString(exercise.Cue) > 600 {
			return false, errors.New("exercise cue exceeds safety limits")
		}
		if exercise.Cue == "" {
			exercise.Cue = "动作稳定、全程可控；出现不适立即停止。"
			repaired = true
		} else if clamped, changed := clampRunes(exercise.Cue, 160); changed {
			exercise.Cue = clamped
			repaired = true
		}
		exercise.ItemID = fmt.Sprintf("item_%d", index+1)
		blockType, ok := normalizeBlockType(exercise.BlockType)
		if !ok {
			return false, errors.New("invalid exercise block type")
		}
		if blockType != exercise.BlockType {
			exercise.BlockType = blockType
			repaired = true
		}
		loadBasis := normalizeLoadBasis(exercise.LoadBasis)
		if loadBasis != exercise.LoadBasis {
			exercise.LoadBasis = loadBasis
			repaired = true
		}
		if exercise.Sets < 1 {
			exercise.Sets = 1
			repaired = true
		} else if exercise.Sets > 5 {
			exercise.Sets = 5
			repaired = true
		}
		if exercise.TargetRIR < 0 || exercise.TargetRIR > 6 {
			exercise.TargetRIR = 3
			repaired = true
		}
		if exercise.RestSeconds < 0 {
			exercise.RestSeconds = 0
			repaired = true
		} else if exercise.RestSeconds > 300 {
			exercise.RestSeconds = 300
			repaired = true
		}
		if exercise.BlockType == "strength" && (exercise.RepsMin < 1 || exercise.RepsMax < exercise.RepsMin || exercise.RepsMax > 30) {
			exercise.RepsMin = 8
			exercise.RepsMax = 12
			repaired = true
		}
		if exercise.BlockType == "cardio" && (exercise.TargetDurationSeconds < 60 || exercise.TargetDurationSeconds > 3600) {
			exercise.TargetDurationSeconds = maxMinutes * 60
			if exercise.TargetDurationSeconds > 900 {
				exercise.TargetDurationSeconds = 900
			}
			repaired = true
		}
		alternatives := make([]string, 0, len(exercise.AlternativeSlugs))
		for _, alternative := range exercise.AlternativeSlugs {
			if allowedSlugs[alternative] && alternative != exercise.ExerciseSlug {
				alternatives = append(alternatives, alternative)
			} else {
				repaired = true
			}
		}
		exercise.AlternativeSlugs = alternatives
		if exercise.SuggestedLoadKG != nil {
			capability, known := knownCaps[exercise.ExerciseSlug]
			if !known || capability.LastLoadKG <= 0 || *exercise.SuggestedLoadKG <= 0 {
				exercise.SuggestedLoadKG = nil
				exercise.LoadBasis = "explore"
				repaired = true
			} else {
				maxAllowed := capability.LastLoadKG
				if capability.TypicalEffort == "easy" && !capability.IsUserPreset {
					maxAllowed = capability.LastLoadKG + 2.5
				}
				if *exercise.SuggestedLoadKG > maxAllowed {
					load := maxAllowed
					exercise.SuggestedLoadKG = &load
					if capability.IsUserPreset {
						exercise.LoadBasis = "user_input"
					} else {
						exercise.LoadBasis = "conservative_adjustment"
					}
					repaired = true
				} else if !capability.IsUserPreset && capability.TypicalEffort == "heavy" && *exercise.SuggestedLoadKG >= capability.LastLoadKG {
					load := capability.LastLoadKG
					exercise.SuggestedLoadKG = &load
					exercise.LoadBasis = "conservative_adjustment"
					repaired = true
				}
			}
		}
		if exercise.OrderIndex != index {
			exercise.OrderIndex = index
			repaired = true
		}
		totalSets += exercise.Sets
	}
	if totalSets > 20 {
		for index := len(plan.Exercises) - 1; index >= 0 && totalSets > 20; index-- {
			exercise := &plan.Exercises[index]
			reducible := exercise.Sets - 1
			if reducible <= 0 {
				continue
			}
			reduction := totalSets - 20
			if reduction > reducible {
				reduction = reducible
			}
			exercise.Sets -= reduction
			totalSets -= reduction
		}
		repaired = true
	}
	return repaired, nil
}

func normalizeSessionType(value string) (string, bool) {
	normalized := strings.ToLower(strings.TrimSpace(value))
	switch normalized {
	case "recovery_full_body", "full_body", "upper_body", "lower_body", "mixed", "cardio_support":
		return normalized, true
	case "workout", "general", "general_workout":
		return "mixed", true
	default:
		return "", false
	}
}

func normalizeBlockType(value string) (string, bool) {
	normalized := strings.ToLower(strings.TrimSpace(value))
	switch normalized {
	case "warmup", "strength", "core", "cardio", "cooldown":
		return normalized, true
	case "main", "main_workout", "resistance", "resistance_training", "weights":
		return "strength", true
	default:
		return "", false
	}
}

func normalizeLoadBasis(value string) string {
	normalized := strings.ToLower(strings.TrimSpace(value))
	switch normalized {
	case "explore", "previous_session", "user_input", "conservative_adjustment":
		return normalized
	default:
		return "explore"
	}
}

func validateAISummary(summary aiSummary, allowedFacts []string) error {
	if summary.Headline == "" || utf8.RuneCountInString(summary.Headline) > 120 || summary.FactualMessage == "" || len(summary.GroundedFacts) == 0 || len(summary.GroundedFacts) > 5 {
		return errors.New("summary fields are invalid")
	}
	allowed := make(map[string]bool, len(allowedFacts))
	for _, fact := range allowedFacts {
		allowed[fact] = true
	}
	if !allowed[summary.FactualMessage] {
		return errors.New("summary factual message is not grounded")
	}
	for _, fact := range summary.GroundedFacts {
		if !allowed[fact] {
			return errors.New("summary contains an ungrounded fact")
		}
	}
	return nil
}
