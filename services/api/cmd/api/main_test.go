package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	_ "modernc.org/sqlite"
)

const testInviteCode = "TEST-INVITE-001"

func newTestDB(t *testing.T) *sql.DB {
	t.Helper()
	db, err := sql.Open("sqlite", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := migrate(db); err != nil {
		t.Fatal(err)
	}
	return db
}

func seedInviteForTest(t *testing.T, db *sql.DB, code string) {
	t.Helper()
	now := time.Now().UnixMilli()
	h := tokenHash(code)
	if _, err := db.Exec(
		`INSERT OR IGNORE INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms)
		 VALUES(?,?,?,10000,0,?,?)`,
		"inv_"+h[:12], h, "test", now, now,
	); err != nil {
		t.Fatal(err)
	}
}

func testServer(t *testing.T) (*server, http.Handler) {
	t.Helper()
	db := newTestDB(t)
	seedInviteForTest(t, db, testInviteCode)
	s := &server{db: db}
	return s, s.routes()
}

func installForTest(t *testing.T, handler http.Handler) string {
	t.Helper()
	return installWithCode(t, handler, testInviteCode)
}

func deepSeekStub(t *testing.T, content string, inspect func(chatCompletionRequest, *http.Request)) (*httptest.Server, *deepSeekClient) {
	t.Helper()
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var request chatCompletionRequest
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Errorf("decode upstream request: %v", err)
		}
		if inspect != nil {
			inspect(request, r)
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"choices": []any{map[string]any{
				"finish_reason": "stop",
				"message":       map[string]any{"content": content},
			}},
		})
	}))
	client := &deepSeekClient{
		apiKey:  "test-key",
		baseURL: upstream.URL,
		model:   "deepseek-v4-flash",
		client:  &http.Client{Timeout: time.Second},
	}
	return upstream, client
}

func TestHealthInstallationAndPlan(t *testing.T) {
	_, handler := testServer(t)
	health := httptest.NewRecorder()
	handler.ServeHTTP(health, httptest.NewRequest(http.MethodGet, "/healthz", nil))
	if health.Code != http.StatusOK {
		t.Fatalf("health status=%d", health.Code)
	}

	installBody := bytes.NewBufferString(`{"invite_code":"` + testInviteCode + `","platform":"android","app_version":"0.1.0"}`)
	install := httptest.NewRecorder()
	handler.ServeHTTP(install, httptest.NewRequest(http.MethodPost, "/v1/installations", installBody))
	if install.Code != http.StatusCreated {
		t.Fatalf("install status=%d body=%s", install.Code, install.Body.String())
	}
	var credentials map[string]string
	if err := json.Unmarshal(install.Body.Bytes(), &credentials); err != nil {
		t.Fatal(err)
	}
	if len(credentials["access_token"]) < 32 {
		t.Fatal("missing access token")
	}

	planRequest := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(`{"request_id":"req_test","checkin":{"available_minutes":30,"energy_level":3,"pain":[]}}`))
	planRequest.Header.Set("Authorization", "Bearer "+credentials["access_token"])
	plan := httptest.NewRecorder()
	handler.ServeHTTP(plan, planRequest)
	if plan.Code != http.StatusOK {
		t.Fatalf("plan status=%d body=%s", plan.Code, plan.Body.String())
	}
	if !bytes.Contains(plan.Body.Bytes(), []byte(`"deterministic_fallback"`)) {
		t.Fatal("expected deterministic fallback")
	}
}

func TestProtectedEndpointsRejectMissingToken(t *testing.T) {
	_, handler := testServer(t)
	request := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(`{}`))
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusUnauthorized {
		t.Fatalf("status=%d body=%s", response.Code, response.Body.String())
	}
}

func TestDeterministicPlanUsesCanonicalDemoMetrics(t *testing.T) {
	plan := deterministicPlan(70)
	if got := plan["estimated_minutes"]; got != 68 {
		t.Fatalf("estimated_minutes=%v want=68", got)
	}
	exercises, ok := plan["exercises"].([]map[string]any)
	if !ok {
		t.Fatalf("unexpected exercises type %T", plan["exercises"])
	}
	if len(exercises) != 5 {
		t.Fatalf("exercise count=%d want=5", len(exercises))
	}
	strengthSets := 0
	for _, exercise := range exercises {
		if exercise["block_type"] == "strength" {
			strengthSets += exercise["sets"].(int)
		}
	}
	if strengthSets != 11 {
		t.Fatalf("strength sets=%d want=11", strengthSets)
	}
	last := exercises[len(exercises)-1]
	if last["exercise_slug"] != "incline_treadmill_walk" || last["target_duration_seconds"] != 900 {
		t.Fatalf("unexpected cardio item: %#v", last)
	}
}

func TestAdjustmentAndSummary(t *testing.T) {
	_, handler := testServer(t)
	install := httptest.NewRecorder()
	handler.ServeHTTP(install, httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"`+testInviteCode+`","platform":"android","app_version":"0.1.0"}`)))
	var credentials map[string]string
	if err := json.Unmarshal(install.Body.Bytes(), &credentials); err != nil {
		t.Fatal(err)
	}
	auth := "Bearer " + credentials["access_token"]

	adjustRequest := httptest.NewRequest(http.MethodPost, "/v1/coach/adjustments", bytes.NewBufferString(`{"request_id":"req_adjust","current_plan":{},"adjustment":{"type":"shorten","remaining_minutes":15}}`))
	adjustRequest.Header.Set("Authorization", auth)
	adjust := httptest.NewRecorder()
	handler.ServeHTTP(adjust, adjustRequest)
	if adjust.Code != http.StatusOK || !bytes.Contains(adjust.Body.Bytes(), []byte(`"estimated_minutes":15`)) {
		t.Fatalf("adjust status=%d body=%s", adjust.Code, adjust.Body.String())
	}

	summaryRequest := httptest.NewRequest(http.MethodPost, "/v1/coach/summaries", bytes.NewBufferString(`{"request_id":"req_summary","session":{"actual_duration_seconds":2400,"completed_sets":9,"skipped_items":0,"cardio_minutes":0,"muscle_coverage":{}},"comparable_history":[]}`))
	summaryRequest.Header.Set("Authorization", auth)
	summary := httptest.NewRecorder()
	handler.ServeHTTP(summary, summaryRequest)
	if summary.Code != http.StatusOK || !bytes.Contains(summary.Body.Bytes(), []byte(`本次实际完成 9 个有效组`)) {
		t.Fatalf("summary status=%d body=%s", summary.Code, summary.Body.String())
	}
}

func TestDeepSeekPlanIsValidatedAndReturned(t *testing.T) {
	aiContent := `{"plan_id":"ignored","title":"30 分钟全身训练","session_type":"full_body","goal_summary":"覆盖主要肌群。","coach_message":"动作稳定优先。","estimated_minutes":30,"intensity_guidance":"每组保留 3 次余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"leg_press","sets":3,"reps_min":10,"reps_max":12,"target_rir":3,"rest_seconds":90,"load_basis":"explore","cue":"腰臀贴紧靠背。","alternative_slugs":[]}]}`
	upstream, ai := deepSeekStub(t, aiContent, func(request chatCompletionRequest, httpRequest *http.Request) {
		if httpRequest.Header.Get("Authorization") != "Bearer test-key" {
			t.Error("missing DeepSeek authorization")
		}
		if request.ResponseFormat["type"] != "json_object" || request.Thinking["type"] != "disabled" {
			t.Fatalf("unexpected structured-output settings: %#v", request)
		}
		if !strings.Contains(request.Messages[0].Content, "block_type 只能是 warmup、strength、core、cardio、cooldown") {
			t.Fatal("system prompt did not constrain block_type values")
		}
		if !strings.Contains(request.Messages[1].Content, "今天想稳一点") {
			t.Fatal("raw check-in text was not sent to DeepSeek")
		}
	})
	defer upstream.Close()

	s, handler := testServer(t)
	s.ai = ai
	token := installForTest(t, handler)
	body := `{"request_id":"req_ai_plan","locale":"zh-CN","timezone":"Asia/Shanghai","profile":{"primary_goal":"maintain_muscle"},"checkin":{"raw_text":"今天想稳一点","available_minutes":30,"energy_level":3,"pain":[],"wanted_focus":["full_body"],"avoided_focus":[]},"muscle_states":[],"exercise_capabilities":[],"available_exercise_slugs":["leg_press"]}`
	request := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(body))
	request.Header.Set("Authorization", "Bearer "+token)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(`"source":"ai"`)) {
		t.Fatalf("plan status=%d body=%s", response.Code, response.Body.String())
	}
	var provider, model, status string
	if err := s.db.QueryRow(`SELECT provider, model, status FROM ai_runs WHERE request_id=?`, "req_ai_plan").Scan(&provider, &model, &status); err != nil {
		t.Fatal(err)
	}
	if provider != "deepseek" || model != "deepseek-v4-flash" || status != "succeeded" {
		t.Fatalf("unexpected AI run metadata: provider=%s model=%s status=%s", provider, model, status)
	}
}

func TestTimedCorePlanning(t *testing.T) {
	const body = `{"request_id":"req_core","checkin":{"raw_text":"我想练普拉提深层肌肉","training_style":"mat_pilates","available_minutes":5,"wanted_focus":["core"]},
		"available_exercise_slugs":["ex_pelvic_tilt","ex_dead_bug"],"frequent_exercise_slugs":["leg_press"],
		"preferred_sets_per_exercise":4,"preferred_reps_per_set":12,"exercise_capabilities":[{"exercise_slug":"ex_dead_bug","last_load_kg":10}]}`
	const plan = `{"title":"垫上普拉提","session_type":"mixed","goal_summary":"深层核心控制","coach_message":"配合呼吸，缓慢移动。","estimated_minutes":5,"intensity_guidance":"以控制为主。","exercises":[
		{"block_type":"core","exercise_slug":"ex_pelvic_tilt","sets":2,"target_duration_seconds":60,"rest_seconds":30,"load_basis":"explore","cue":"呼气时轻轻卷动骨盆。"},
		{"order_index":1,"block_type":"core","exercise_slug":"ex_dead_bug","sets":2,"target_duration_seconds":60,"rest_seconds":30,"load_basis":"explore","cue":"呼气伸腿，保持骨盆稳定。"}]}`
	for _, tc := range []struct {
		name, input, reply string
		status             int
		want               string
	}{
		{"mat", body, plan, 200, `"source":"ai"`},
		{"core", strings.Replace(body, "mat_pilates", "deep_core", 1), plan, 200, `"source":"ai"`},
		{"wrong exercise", body, strings.Replace(plan, "ex_dead_bug", "leg_press", 1), 503, "training_style_unavailable"},
		{"wrong block", body, strings.Replace(plan, `"core"`, `"strength"`, 1), 503, "training_style_unavailable"},
		{"added weights", body, strings.Replace(plan, `"sets":2`, `"sets":2,"suggested_load_kg":10`, 1), 503, "training_style_unavailable"},
		{"missing time", body, strings.Replace(plan, `"target_duration_seconds":60,`, "", 1), 503, "training_style_unavailable"},
		{"over budget with rests", body, strings.Replace(plan, "60", "61", 1), 503, "training_style_unavailable"},
		{"timeout", body, plan, 503, "training_style_unavailable"},
		{"offline", body, "", 503, "training_style_unavailable"},
		{"no eligible exercises", strings.Replace(body, `"available_exercise_slugs"`, `"disliked_exercise_slugs":["ex_pelvic_tilt","ex_dead_bug"],"available_exercise_slugs"`, 1), "", 422, "no_matching_exercises"},
		{"unknown style", strings.Replace(body, "mat_pilates", "other", 1), "", 422, "unsupported_training_style"},
		{"safety first", strings.Replace(body, "我想", "胸痛，我想", 1), "", 200, "stop_and_seek_help"},
		{"legacy fallback", strings.Replace(body, `"training_style":"mat_pilates",`, "", 1), "", 200, "deterministic_fallback"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			s, handler := testServer(t)
			if tc.reply != "" {
				upstream, ai := deepSeekStub(t, tc.reply, func(req chatCompletionRequest, _ *http.Request) {
					prompt := req.Messages[1].Content
					if !strings.Contains(prompt, `"training_style"`) || strings.Contains(prompt, "leg_press") ||
						strings.Contains(prompt, "preferred_sets_per_exercise") || strings.Contains(prompt, "preferred_reps_per_set") || strings.Contains(prompt, "last_load_kg") {
						t.Errorf("unexpected timed core input: %s", prompt)
					}
				})
				defer upstream.Close()
				s.ai = ai
			}
			req := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", strings.NewReader(tc.input))
			if tc.name == "timeout" {
				ctx, cancel := context.WithDeadline(req.Context(), time.Now().Add(-time.Second))
				defer cancel()
				req = req.WithContext(ctx)
			}
			req.Header.Set("Authorization", "Bearer "+installForTest(t, handler))
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, req)
			if resp.Code != tc.status || !strings.Contains(resp.Body.String(), tc.want) ||
				(tc.status != 200 && strings.Contains(resp.Body.String(), `"plan"`)) {
				t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
			}
		})
	}
}

func TestDeepSeekCommonEnumsAndVolumeAreSafelyNormalized(t *testing.T) {
	aiContent := `{"plan_id":"ignored","title":"30 分钟全身训练","session_type":"workout","goal_summary":"覆盖主要肌群。","coach_message":"动作稳定优先。","estimated_minutes":45,"intensity_guidance":"每组保留 3 次余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"main","exercise_slug":"leg_press","sets":8,"reps_min":0,"reps_max":50,"target_rir":9,"rest_seconds":400,"load_basis":"default","cue":"腰臀贴紧靠背。","alternative_slugs":["unknown_exercise"]}]}`
	upstream, ai := deepSeekStub(t, aiContent, nil)
	defer upstream.Close()

	s, handler := testServer(t)
	s.ai = ai
	token := installForTest(t, handler)
	body := `{"request_id":"req_ai_repaired","locale":"zh-CN","timezone":"Asia/Shanghai","profile":{"primary_goal":"maintain_muscle"},"checkin":{"raw_text":"今天想稳一点","available_minutes":30,"energy_level":3,"pain":[],"wanted_focus":["full_body"],"avoided_focus":[]},"muscle_states":[],"exercise_capabilities":[],"available_exercise_slugs":["leg_press"]}`
	request := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(body))
	request.Header.Set("Authorization", "Bearer "+token)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)

	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(`"source":"repaired_ai"`)) {
		t.Fatalf("plan status=%d body=%s", response.Code, response.Body.String())
	}
	var envelope struct {
		Plan workoutPlan `json:"plan"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &envelope); err != nil {
		t.Fatal(err)
	}
	exercise := envelope.Plan.Exercises[0]
	if envelope.Plan.SessionType != "mixed" ||
		envelope.Plan.EstimatedMinutes != 30 ||
		exercise.BlockType != "strength" ||
		exercise.Sets != 5 ||
		exercise.RepsMin != 8 ||
		exercise.RepsMax != 12 ||
		exercise.TargetRIR != 3 ||
		exercise.RestSeconds != 300 ||
		exercise.LoadBasis != "explore" ||
		len(exercise.AlternativeSlugs) != 0 {
		t.Fatalf("unexpected normalized plan: %#v", envelope.Plan)
	}
}

func TestDeepSeekPlanOutsideCatalogFallsBack(t *testing.T) {
	aiContent := `{"plan_id":"ignored","title":"计划","session_type":"full_body","goal_summary":"覆盖主要肌群。","coach_message":"动作稳定优先。","estimated_minutes":30,"intensity_guidance":"保留余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"unknown_exercise","sets":3,"reps_min":10,"reps_max":12,"target_rir":3,"rest_seconds":90,"load_basis":"explore","cue":"保持稳定。","alternative_slugs":[]}]}`
	upstream, ai := deepSeekStub(t, aiContent, nil)
	defer upstream.Close()

	s, handler := testServer(t)
	s.ai = ai
	token := installForTest(t, handler)
	body := `{"request_id":"req_ai_fallback","checkin":{"available_minutes":30,"energy_level":3,"pain":[]},"available_exercise_slugs":["leg_press"]}`
	request := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(body))
	request.Header.Set("Authorization", "Bearer "+token)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)
	if response.Code != http.StatusOK || !bytes.Contains(response.Body.Bytes(), []byte(`"source":"deterministic_fallback"`)) {
		t.Fatalf("plan status=%d body=%s", response.Code, response.Body.String())
	}
	var status string
	if err := s.db.QueryRow(`SELECT status FROM ai_runs WHERE request_id=?`, "req_ai_fallback").Scan(&status); err != nil {
		t.Fatal(err)
	}
	if status != "fallback" {
		t.Fatalf("AI run status=%s want=fallback", status)
	}
}

func TestPlanExcludesDislikedExercisesFromAIAndFallback(t *testing.T) {
	// AI attempts to return a disliked exercise even though client listed it as available.
	aiContent := `{"plan_id":"ignored","title":"40 分钟力量","session_type":"full_body","goal_summary":"集中练 3 个器械。","coach_message":"动作稳定。","estimated_minutes":40,"intensity_guidance":"保留余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"leg_press","sets":4,"reps_min":10,"reps_max":12,"target_rir":3,"rest_seconds":90,"load_basis":"explore","cue":"保持稳定。","alternative_slugs":[]}]}`
	var capturedSystem, capturedUser string
	upstream, ai := deepSeekStub(t, aiContent, func(request chatCompletionRequest, _ *http.Request) {
		capturedSystem = request.Messages[0].Content
		capturedUser = request.Messages[1].Content
	})
	defer upstream.Close()

	s, handler := testServer(t)
	s.ai = ai
	token := installForTest(t, handler)
	body := `{"request_id":"req_dislike_test","checkin":{"available_minutes":40,"energy_level":3,"pain":[]},"frequent_exercise_slugs":["free_dumbbell_bench_press","leg_press"],"disliked_exercise_slugs":["leg_press","machine_chest_press"],"preferred_sets_per_exercise":4,"available_exercise_slugs":["leg_press","machine_chest_press","lat_pulldown","free_dumbbell_bench_press"]}`
	request := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(body))
	request.Header.Set("Authorization", "Bearer "+token)
	response := httptest.NewRecorder()
	handler.ServeHTTP(response, request)

	if response.Code != http.StatusOK {
		t.Fatalf("status=%d body=%s", response.Code, response.Body.String())
	}
	if !strings.Contains(capturedSystem, "disliked_exercise_slugs") || !strings.Contains(capturedSystem, "4 组") {
		t.Fatal("system prompt missing disliked/4-set rules")
	}
	if !strings.Contains(capturedUser, `"frequent_exercise_slugs":["free_dumbbell_bench_press"]`) {
		t.Fatalf("disliked slug was not stripped from frequent_exercise_slugs in prompt: %s", capturedUser)
	}
	if strings.Contains(capturedUser, `"available_exercise_slugs":["leg_press"`) {
		t.Fatalf("disliked slug was not stripped from available_exercise_slugs in prompt: %s", capturedUser)
	}

	var envelope struct {
		Source string      `json:"source"`
		Plan   workoutPlan `json:"plan"`
	}
	if err := json.Unmarshal(response.Body.Bytes(), &envelope); err != nil {
		t.Fatal(err)
	}
	if envelope.Source != "deterministic_fallback" {
		t.Fatalf("expected fallback when AI returned disliked exercise, got source=%s", envelope.Source)
	}
	for _, ex := range envelope.Plan.Exercises {
		if ex.ExerciseSlug == "leg_press" || ex.ExerciseSlug == "machine_chest_press" {
			t.Fatalf("fallback plan included disliked exercise: %s", ex.ExerciseSlug)
		}
		if ex.BlockType == "strength" && ex.Sets != 4 {
			t.Fatalf("expected 4 sets for strength exercise %s, got %d", ex.ExerciseSlug, ex.Sets)
		}
	}
}

func TestHighRiskStopGuidance(t *testing.T) {
	_, handler := testServer(t)
	token := installForTest(t, handler)

	cases := []struct {
		name string
		body string
	}{
		{
			name: "chest pain keyword",
			body: `{"request_id":"req_stop_1","checkin":{"raw_text":"今天有点胸痛，还有30分钟","available_minutes":30,"energy_level":3,"pain":[]}}`,
		},
		{
			name: "high severity pain",
			body: `{"request_id":"req_stop_2","checkin":{"raw_text":"今天想练背","available_minutes":30,"energy_level":3,"pain":[{"area":"腰","severity":4}]}}`,
		},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(tc.body))
			req.Header.Set("Authorization", "Bearer "+token)
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, req)
			if resp.Code != http.StatusOK || !bytes.Contains(resp.Body.Bytes(), []byte(`"result_type":"stop_and_seek_help"`)) {
				t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
			}
		})
	}
}

func TestInviteCodeValidation(t *testing.T) {
	s, handler := testServer(t)

	badReq := httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"INVALID-CODE","platform":"android","app_version":"0.2.0"}`))
	badResp := httptest.NewRecorder()
	handler.ServeHTTP(badResp, badReq)
	if badResp.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for invalid invite code, got %d body=%s", badResp.Code, badResp.Body.String())
	}

	now := time.Now().UnixMilli()
	if _, err := s.db.Exec(
		`INSERT INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms) VALUES(?,?,?,?,?,?,?)`,
		"inv_once", tokenHash("ONCE-ONLY"), "test", 1, 0, now, now,
	); err != nil {
		t.Fatal(err)
	}
	first := httptest.NewRecorder()
	handler.ServeHTTP(first, httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"ONCE-ONLY","platform":"android","app_version":"0.2.0"}`)))
	if first.Code != http.StatusCreated {
		t.Fatalf("first use expected 201, got %d body=%s", first.Code, first.Body.String())
	}
	second := httptest.NewRecorder()
	handler.ServeHTTP(second, httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"ONCE-ONLY","platform":"android","app_version":"0.2.0"}`)))
	if second.Code != http.StatusBadRequest {
		t.Fatalf("exhausted invite expected 400, got %d body=%s", second.Code, second.Body.String())
	}
}

func TestRateLimiting(t *testing.T) {
	t.Setenv("RATE_LIMIT_PER_MIN", "2")
	_, handler := testServer(t)
	token := installForTest(t, handler)

	for i := 1; i <= 3; i++ {
		req := httptest.NewRequest(http.MethodPost, "/v1/coach/summaries", bytes.NewBufferString(`{"request_id":"req_rl","session":{"actual_duration_seconds":600,"completed_sets":3,"skipped_items":0,"cardio_minutes":0,"muscle_coverage":{}},"comparable_history":[]}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if i <= 2 && resp.Code != http.StatusOK {
			t.Fatalf("call %d expected 200, got %d", i, resp.Code)
		}
		if i == 3 && resp.Code != http.StatusTooManyRequests {
			t.Fatalf("call %d expected 429, got %d body=%s", i, resp.Code, resp.Body.String())
		}
	}
}

func TestAdjustmentPreservesCurrentPlan(t *testing.T) {
	_, handler := testServer(t)
	token := installForTest(t, handler)
	body := `{
		"request_id":"req_adj_keep",
		"current_plan":{
			"title":"我的上肢训练",
			"exercises":[
				{"item_id":"item_1","exercise_slug":"machine_chest_press","sets":3,"rest_seconds":90},
				{"item_id":"item_2","exercise_slug":"lat_pulldown","sets":3,"rest_seconds":90},
				{"item_id":"item_3","exercise_slug":"leg_press","sets":3,"rest_seconds":90},
				{"item_id":"item_4","exercise_slug":"machine_leg_curl","sets":2,"rest_seconds":75}
			]
		},
		"completed_item_ids":["item_1"],
		"adjustment":{"type":"shorten","remaining_minutes":15}
	}`
	req := httptest.NewRequest(http.MethodPost, "/v1/coach/adjustments", bytes.NewBufferString(body))
	req.Header.Set("Authorization", "Bearer "+token)
	resp := httptest.NewRecorder()
	handler.ServeHTTP(resp, req)
	if resp.Code != http.StatusOK {
		t.Fatalf("adjust status=%d body=%s", resp.Code, resp.Body.String())
	}
	var envelope struct {
		Plan struct {
			Exercises []map[string]any `json:"exercises"`
		} `json:"plan"`
	}
	if err := json.Unmarshal(resp.Body.Bytes(), &envelope); err != nil {
		t.Fatal(err)
	}
	if len(envelope.Plan.Exercises) != 3 {
		t.Fatalf("expected 1 completed + 2 remaining = 3 exercises, got %d", len(envelope.Plan.Exercises))
	}
	if envelope.Plan.Exercises[0]["item_id"] != "item_1" || envelope.Plan.Exercises[0]["sets"].(float64) != 3 {
		t.Fatalf("completed item was modified: %#v", envelope.Plan.Exercises[0])
	}
	if envelope.Plan.Exercises[1]["sets"].(float64) != 2 {
		t.Fatalf("remaining item sets should be capped to 2, got %#v", envelope.Plan.Exercises[1])
	}
}

func geminiStub(t *testing.T, status, content string, inspect func(geminiInteractionRequest, *http.Request)) (*httptest.Server, *geminiClient) {
	t.Helper()
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var request geminiInteractionRequest
		if err := json.NewDecoder(r.Body).Decode(&request); err != nil {
			t.Errorf("decode Gemini upstream request: %v", err)
		}
		if inspect != nil {
			inspect(request, r)
		}
		writeJSON(w, http.StatusOK, map[string]any{
			"id":     "int_test_123",
			"status": status,
			"steps": []any{
				map[string]any{
					"type": "model_output",
					"content": []any{
						map[string]any{"type": "text", "text": content},
					},
				},
			},
		})
	}))
	client := &geminiClient{
		apiKey:     "test-gemini-key",
		baseURL:    upstream.URL,
		apiVersion: "v1",
		model:      "gemini-4-hydrogen",
		client:     &http.Client{Timeout: time.Second},
	}
	return upstream, client
}

func TestGeminiPlanIsValidatedAndReturned(t *testing.T) {
	aiContent := `{"plan_id":"ignored","title":"30 分钟 Gemini 全身训练","session_type":"full_body","goal_summary":"覆盖主要肌群。","coach_message":"动作稳定优先。","estimated_minutes":30,"intensity_guidance":"每组保留 3 次余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"leg_press","sets":3,"reps_min":10,"reps_max":12,"target_rir":3,"rest_seconds":90,"load_basis":"explore","cue":"腰臀贴紧靠背。","alternative_slugs":[]}]}`
	upstream, ai := geminiStub(t, "completed", aiContent, func(req geminiInteractionRequest, httpReq *http.Request) {
		if httpReq.URL.Path != "/v1/interactions" {
			t.Errorf("unexpected Gemini path: %s", httpReq.URL.Path)
		}
		if httpReq.Header.Get("x-goog-api-key") != "test-gemini-key" {
			t.Error("missing x-goog-api-key header")
		}
		if req.Store {
			t.Error("store must be false for user workout requests")
		}
		if req.Model != "gemini-4-hydrogen" {
			t.Errorf("model=%q want=gemini-4-hydrogen", req.Model)
		}
		if req.ResponseFormat == nil || req.ResponseFormat.MimeType != "application/json" || req.ResponseFormat.Schema == nil {
			t.Errorf("unexpected response_format: %#v", req.ResponseFormat)
		}
		if !strings.Contains(req.SystemInstruction, "随练 AI") {
			t.Error("missing system_instruction")
		}
		if rawInput, _ := req.Input.(string); !strings.Contains(rawInput, "今天用 Gemini 练") {
			t.Error("raw check-in text missing from Gemini input")
		}
	})
	defer upstream.Close()

	s, handler := testServer(t)
	s.ai = ai
	token := installForTest(t, handler)
	body := `{"request_id":"req_gemini_plan","locale":"zh-CN","timezone":"Asia/Shanghai","profile":{"primary_goal":"maintain_muscle"},"checkin":{"raw_text":"今天用 Gemini 练","available_minutes":30,"energy_level":3,"pain":[],"wanted_focus":["full_body"],"avoided_focus":[]},"muscle_states":[],"exercise_capabilities":[],"available_exercise_slugs":["leg_press"]}`
	req := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(body))
	req.Header.Set("Authorization", "Bearer "+token)
	resp := httptest.NewRecorder()
	handler.ServeHTTP(resp, req)
	if resp.Code != http.StatusOK || !bytes.Contains(resp.Body.Bytes(), []byte(`"source":"ai"`)) {
		t.Fatalf("plan status=%d body=%s", resp.Code, resp.Body.String())
	}
	var provider, model, status string
	if err := s.db.QueryRow(`SELECT provider, model, status FROM ai_runs WHERE request_id=?`, "req_gemini_plan").Scan(&provider, &model, &status); err != nil {
		t.Fatal(err)
	}
	if provider != "gemini" || model != "gemini-4-hydrogen" || status != "succeeded" {
		t.Fatalf("unexpected AI run metadata: provider=%s model=%s status=%s", provider, model, status)
	}
}

func TestGeminiAdjustmentAndSummary(t *testing.T) {
	adjustContent := `{"plan_id":"ignored","title":"缩短版训练","session_type":"mixed","goal_summary":"精简剩余训练。","coach_message":"保留核心动作。","estimated_minutes":15,"intensity_guidance":"保持余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"leg_press","sets":2,"reps_min":10,"reps_max":12,"target_rir":3,"rest_seconds":90,"load_basis":"explore","cue":"稳定控制。","alternative_slugs":[]}]}`
	adjUpstream, adjAI := geminiStub(t, "completed", adjustContent, nil)
	defer adjUpstream.Close()

	s, handler := testServer(t)
	s.ai = adjAI
	token := installForTest(t, handler)
	adjBody := `{"request_id":"req_gem_adj","current_plan":{"exercises":[{"exercise_slug":"leg_press"}]},"adjustment":{"type":"shorten","remaining_minutes":15}}`
	adjReq := httptest.NewRequest(http.MethodPost, "/v1/coach/adjustments", bytes.NewBufferString(adjBody))
	adjReq.Header.Set("Authorization", "Bearer "+token)
	adjResp := httptest.NewRecorder()
	handler.ServeHTTP(adjResp, adjReq)
	if adjResp.Code != http.StatusOK || !bytes.Contains(adjResp.Body.Bytes(), []byte(`"source":"ai"`)) {
		t.Fatalf("adjust status=%d body=%s", adjResp.Code, adjResp.Body.String())
	}

	sumContent := `{"headline":"稳步完成恢复训练。","factual_message":"本次实际完成 6 个有效组。","grounded_facts":["本次实际完成 6 个有效组。"]}`
	sumUpstream, sumAI := geminiStub(t, "completed", sumContent, nil)
	defer sumUpstream.Close()
	s.ai = sumAI
	sumBody := `{"request_id":"req_gem_sum","session":{"actual_duration_seconds":1800,"completed_sets":6,"skipped_items":0,"cardio_minutes":0,"muscle_coverage":{}},"comparable_history":[]}`
	sumReq := httptest.NewRequest(http.MethodPost, "/v1/coach/summaries", bytes.NewBufferString(sumBody))
	sumReq.Header.Set("Authorization", "Bearer "+token)
	sumResp := httptest.NewRecorder()
	handler.ServeHTTP(sumResp, sumReq)
	if sumResp.Code != http.StatusOK || !bytes.Contains(sumResp.Body.Bytes(), []byte(`"source":"ai"`)) {
		t.Fatalf("summary status=%d body=%s", sumResp.Code, sumResp.Body.String())
	}
}

func TestGeminiIncompleteOrUnknownExerciseFallsBack(t *testing.T) {
	t.Run("incomplete status", func(t *testing.T) {
		upstream, ai := geminiStub(t, "incomplete", `{}`, nil)
		defer upstream.Close()
		s, handler := testServer(t)
		s.ai = ai
		token := installForTest(t, handler)
		req := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(`{"request_id":"req_gem_inc","checkin":{"available_minutes":30,"energy_level":3,"pain":[]},"available_exercise_slugs":["leg_press"]}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK || !bytes.Contains(resp.Body.Bytes(), []byte(`"source":"deterministic_fallback"`)) {
			t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
		}
		var provider, status string
		if err := s.db.QueryRow(`SELECT provider, status FROM ai_runs WHERE request_id=?`, "req_gem_inc").Scan(&provider, &status); err != nil {
			t.Fatal(err)
		}
		if provider != "gemini" || status != "fallback" {
			t.Fatalf("unexpected run metadata: provider=%s status=%s", provider, status)
		}
	})

	t.Run("unknown exercise", func(t *testing.T) {
		bad := `{"plan_id":"x","title":"计划","session_type":"full_body","goal_summary":"g","coach_message":"c","estimated_minutes":25,"intensity_guidance":"i","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"not_in_catalog","sets":3,"reps_min":10,"reps_max":12,"target_rir":3,"rest_seconds":90,"load_basis":"explore","cue":"c","alternative_slugs":[]}]}`
		upstream, ai := geminiStub(t, "completed", bad, nil)
		defer upstream.Close()
		s, handler := testServer(t)
		s.ai = ai
		token := installForTest(t, handler)
		req := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(`{"request_id":"req_gem_unk","checkin":{"available_minutes":30,"energy_level":3,"pain":[]},"available_exercise_slugs":["leg_press"]}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK || !bytes.Contains(resp.Body.Bytes(), []byte(`"source":"deterministic_fallback"`)) {
			t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
		}
	})
}

func TestAIClientSelectionFromEnv(t *testing.T) {
	clearEnv := func(t *testing.T) {
		t.Helper()
		for _, k := range []string{"LLM_PROVIDER", "LLM_API_KEY", "LLM_MODEL", "LLM_BASE_URL", "GEMINI_API_KEY", "GOOGLE_API_KEY", "GEMINI_MODEL", "GEMINI_API_VERSION", "DEEPSEEK_API_KEY", "DEEPSEEK_MODEL"} {
			t.Setenv(k, "")
		}
	}

	t.Run("auto selects gemini when GEMINI_API_KEY present", func(t *testing.T) {
		clearEnv(t)
		t.Setenv("GEMINI_API_KEY", "gkey")
		t.Setenv("GEMINI_API_VERSION", "v1beta")
		client := newAIClientFromEnv()
		if client == nil || client.providerName() != "gemini" || client.modelName() != "gemini-4-hydrogen" {
			t.Fatalf("unexpected client: %#v", client)
		}
		gc := client.(*geminiClient)
		if gc.apiVersion != "v1beta" {
			t.Fatalf("apiVersion=%q want=v1beta", gc.apiVersion)
		}
	})

	t.Run("explicit deepseek", func(t *testing.T) {
		clearEnv(t)
		t.Setenv("LLM_PROVIDER", "deepseek")
		t.Setenv("DEEPSEEK_API_KEY", "dkey")
		client := newAIClientFromEnv()
		if client == nil || client.providerName() != "deepseek" {
			t.Fatalf("unexpected client: %#v", client)
		}
	})

	t.Run("explicit rules disables AI even with key", func(t *testing.T) {
		clearEnv(t)
		t.Setenv("LLM_PROVIDER", "rules")
		t.Setenv("GEMINI_API_KEY", "gkey")
		if client := newAIClientFromEnv(); client != nil {
			t.Fatalf("expected nil client for rules mode, got %#v", client)
		}
	})
}

func TestInviteCodeHashSeeding(t *testing.T) {
	t.Setenv("ALLOW_DEMO_INVITE", "")
	t.Setenv("DEFAULT_INVITE_CODE", "")
	t.Setenv("INVITE_CODES", "")
	customHash := tokenHash("CUSTOM-KEY-XYZ")
	t.Setenv("INVITE_CODE_HASHES", customHash)
	db := newTestDB(t)
	s := &server{db: db}
	handler := s.routes()

	// Verify custom hash from env allows installation with stable inv_h_ ID.
	okReq := httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"CUSTOM-KEY-XYZ","platform":"android","app_version":"0.3.0"}`))
	okResp := httptest.NewRecorder()
	handler.ServeHTTP(okResp, okReq)
	if okResp.Code != http.StatusCreated {
		t.Fatalf("expected 201 for hashed env key, got %d body=%s", okResp.Code, okResp.Body.String())
	}
	var seededID string
	if err := s.db.QueryRow(`SELECT id FROM invite_codes WHERE code_hash=?`, customHash).Scan(&seededID); err != nil {
		t.Fatal(err)
	}
	if seededID != "inv_h_"+customHash[:12] {
		t.Fatalf("seeded id=%q want=%q", seededID, "inv_h_"+customHash[:12])
	}

	// Verify legacy personal key hash is NOT seeded by default on a brand-new DB.
	var count int
	if err := s.db.QueryRow(`SELECT COUNT(*) FROM invite_codes WHERE code_hash=?`, "535fbbe70562ece8938093a0a498d45ca865f94255a35b1b77581f11742908f7").Scan(&count); err != nil {
		t.Fatal(err)
	}
	if count != 0 {
		t.Fatalf("expected personal key hash not seeded by default on brand-new DB, got count=%d", count)
	}

	// Verify wrong API key returns 400 with clear message.
	badReq := httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"WRONG-KEY","platform":"android","app_version":"0.3.0"}`))
	badResp := httptest.NewRecorder()
	handler.ServeHTTP(badResp, badReq)
	if badResp.Code != http.StatusBadRequest || !bytes.Contains(badResp.Body.Bytes(), []byte("API Key")) {
		t.Fatalf("expected 400 API Key error, got %d body=%s", badResp.Code, badResp.Body.String())
	}
}

func TestTranscribeEndpointUnconfigured(t *testing.T) {
	_, handler := testServer(t)
	token := installForTest(t, handler)
	b64 := base64.StdEncoding.EncodeToString([]byte("fake-audio"))
	req := httptest.NewRequest(http.MethodPost, "/v1/coach/transcribe", bytes.NewBufferString(`{"request_id":"req_tr_1","audio_base64":"`+b64+`","mime_type":"audio/mp4"}`))
	req.Header.Set("Authorization", "Bearer "+token)
	resp := httptest.NewRecorder()
	handler.ServeHTTP(resp, req)
	if resp.Code != http.StatusServiceUnavailable || !bytes.Contains(resp.Body.Bytes(), []byte(`"voice_not_configured"`)) {
		t.Fatalf("expected 503 voice_not_configured, got %d body=%s", resp.Code, resp.Body.String())
	}
}

func TestTranscribeEndpointValidation(t *testing.T) {
	_, handler := testServer(t)
	token := installForTest(t, handler)
	cases := []struct {
		name string
		body string
	}{
		{"empty audio", `{"request_id":"req_tr_empty","audio_base64":"","mime_type":"audio/mp4"}`},
		{"invalid base64", `{"request_id":"req_tr_bad","audio_base64":"!!!not-base64!!!","mime_type":"audio/mp4"}`},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/v1/coach/transcribe", bytes.NewBufferString(tc.body))
			req.Header.Set("Authorization", "Bearer "+token)
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, req)
			if resp.Code != http.StatusUnprocessableEntity {
				t.Fatalf("expected 422, got %d body=%s", resp.Code, resp.Body.String())
			}
		})
	}
}

func TestTranscribeEndpointGeminiSuccessAndFallback(t *testing.T) {
	b64 := base64.StdEncoding.EncodeToString([]byte("fake-m4a-bytes"))

	t.Run("primary gemini-transcribe-1 on v1beta", func(t *testing.T) {
		var seenPath, seenModel, seenMime, seenMode string
		var seenLanguages []string
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			seenPath = r.URL.Path
			var req struct {
				Model            string            `json:"model"`
				Store            bool              `json:"store"`
				Input            []geminiInputItem `json:"input"`
				GenerationConfig struct {
					TranscriptionConfig struct {
						Mode          string   `json:"mode"`
						LanguageCodes []string `json:"language_codes"`
					} `json:"transcription_config"`
				} `json:"generation_config"`
			}
			if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
				t.Errorf("decode request: %v", err)
			}
			seenModel = req.Model
			if len(req.Input) > 0 {
				seenMime = req.Input[0].MimeType
			}
			seenMode = req.GenerationConfig.TranscriptionConfig.Mode
			seenLanguages = req.GenerationConfig.TranscriptionConfig.LanguageCodes
			if req.Store {
				t.Error("store must be false for audio transcription")
			}
			writeJSON(w, http.StatusOK, map[string]any{
				"id":     "int_tr_1",
				"status": "completed",
				"steps": []any{
					map[string]any{
						"type": "model_output",
						"content": []any{
							map[string]any{"type": "text", "text": "今天40分钟练上肢"},
						},
					},
				},
			})
		}))
		defer upstream.Close()

		s, handler := testServer(t)
		s.transcriber = &geminiTranscriber{
			apiKey:          "test-key",
			baseURL:         upstream.URL,
			primaryVersion:  "v1beta",
			primaryModel:    "gemini-transcribe-1",
			fallbackVersion: "v1",
			fallbackModel:   "gemini-4-hydrogen",
			client:          &http.Client{Timeout: time.Second},
		}
		token := installForTest(t, handler)
		req := httptest.NewRequest(http.MethodPost, "/v1/coach/transcribe", bytes.NewBufferString(`{"request_id":"req_tr_ok","audio_base64":"`+b64+`","mime_type":"audio/mp4"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK || !bytes.Contains(resp.Body.Bytes(), []byte("今天40分钟练上肢")) {
			t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
		}
		if seenPath != "/v1beta/interactions" || seenModel != "gemini-transcribe-1" {
			t.Fatalf("unexpected upstream call path=%s model=%s", seenPath, seenModel)
		}
		if seenMime != "audio/m4a" {
			t.Fatalf("expected audio/mp4 to be normalized to audio/m4a, got %q", seenMime)
		}
		if seenMode != "smart" || len(seenLanguages) != 1 || seenLanguages[0] != "zh-CN" {
			t.Fatalf("unexpected transcription_config mode=%q languages=%v", seenMode, seenLanguages)
		}
	})

	t.Run("fallback to gemini-4-hydrogen on v1 when v1beta returns 404", func(t *testing.T) {
		var paths []string
		upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			paths = append(paths, r.URL.Path)
			if r.URL.Path == "/v1beta/interactions" {
				w.WriteHeader(http.StatusNotFound)
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{
				"id":     "int_tr_fb",
				"status": "completed",
				"steps": []any{
					map[string]any{
						"type": "model_output",
						"content": []any{
							map[string]any{"type": "text", "text": "腰有点酸今天想轻松一点"},
						},
					},
				},
			})
		}))
		defer upstream.Close()

		s, handler := testServer(t)
		s.transcriber = &geminiTranscriber{
			apiKey:          "test-key",
			baseURL:         upstream.URL,
			primaryVersion:  "v1beta",
			primaryModel:    "gemini-transcribe-1",
			fallbackVersion: "v1",
			fallbackModel:   "gemini-4-hydrogen",
			client:          &http.Client{Timeout: time.Second},
		}
		token := installForTest(t, handler)
		req := httptest.NewRequest(http.MethodPost, "/v1/coach/transcribe", bytes.NewBufferString(`{"request_id":"req_tr_fb","audio_base64":"`+b64+`","mime_type":"audio/mp4"}`))
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK || !bytes.Contains(resp.Body.Bytes(), []byte("腰有点酸今天想轻松一点")) {
			t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
		}
		if len(paths) != 2 || paths[0] != "/v1beta/interactions" || paths[1] != "/v1/interactions" {
			t.Fatalf("unexpected fallback paths=%v", paths)
		}
	})
}

func TestLiveTranscribeWebSocketBridge(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	seenSetupModel := ""
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()
		var setup map[string]any
		if err := conn.ReadJSON(&setup); err != nil {
			t.Errorf("read setup: %v", err)
			return
		}
		if s, ok := setup["setup"].(map[string]any); ok {
			seenSetupModel, _ = s["model"].(string)
		}
		_ = conn.WriteJSON(map[string]any{"setupComplete": map[string]any{}})

		var audioMsg map[string]any
		if err := conn.ReadJSON(&audioMsg); err != nil {
			t.Errorf("read audio: %v", err)
			return
		}
		_ = conn.WriteJSON(map[string]any{
			"serverContent": map[string]any{
				"interimInputTranscription": map[string]any{"text": "今天想练"},
			},
		})
		var endMsg map[string]any
		if err := conn.ReadJSON(&endMsg); err != nil {
			t.Errorf("read end: %v", err)
			return
		}
		_ = conn.WriteJSON(map[string]any{
			"serverContent": map[string]any{
				"inputTranscription": map[string]any{"text": "今天想练上肢40分钟。"},
				"turnComplete":       true,
			},
		})
	}))
	defer upstream.Close()

	wsUpstreamURL := "ws" + strings.TrimPrefix(upstream.URL, "http")
	t.Setenv("GEMINI_API_KEY", "test-gemini-live-key")
	t.Setenv("GEMINI_WS_URL", wsUpstreamURL)

	_, handler := testServer(t)
	apiServer := httptest.NewServer(handler)
	defer apiServer.Close()

	token := installForTest(t, handler)
	clientURL := "ws" + strings.TrimPrefix(apiServer.URL, "http") + "/v1/coach/transcribe/live"
	conn, _, err := websocket.DefaultDialer.Dial(clientURL, http.Header{"Authorization": []string{"Bearer " + token}})
	if err != nil {
		t.Fatalf("dial live ws: %v", err)
	}
	defer conn.Close()

	var ready map[string]any
	if err := conn.ReadJSON(&ready); err != nil || ready["type"] != "ready" {
		t.Fatalf("expected ready, got %v err=%v", ready, err)
	}
	if err := conn.WriteJSON(map[string]any{"type": "audio", "data": base64.StdEncoding.EncodeToString([]byte("pcm"))}); err != nil {
		t.Fatal(err)
	}
	var interim map[string]any
	if err := conn.ReadJSON(&interim); err != nil || interim["type"] != "interim" || interim["text"] != "今天想练" {
		t.Fatalf("expected interim, got %v err=%v", interim, err)
	}
	if err := conn.WriteJSON(map[string]any{"type": "end"}); err != nil {
		t.Fatal(err)
	}
	var finalMsg, doneMsg map[string]any
	if err := conn.ReadJSON(&finalMsg); err != nil || finalMsg["type"] != "final" || finalMsg["text"] != "今天想练上肢40分钟。" {
		t.Fatalf("expected final, got %v err=%v", finalMsg, err)
	}
	if err := conn.ReadJSON(&doneMsg); err != nil || doneMsg["type"] != "done" {
		t.Fatalf("expected done, got %v err=%v", doneMsg, err)
	}
	if seenSetupModel != "models/gemini-transcribe-live-1" {
		t.Fatalf("expected models/gemini-transcribe-live-1, got %q", seenSetupModel)
	}
}

type captureAIClient struct {
	lastInput     any
	replyGreeting *aiGreeting
}

func (c *captureAIClient) providerName() string { return "capture" }
func (c *captureAIClient) modelName() string    { return "capture-1" }
func (c *captureAIClient) completeJSON(_ context.Context, _ string, input any, output any) error {
	c.lastInput = input
	if c.replyGreeting != nil {
		if out, ok := output.(*aiGreeting); ok {
			*out = *c.replyGreeting
			return nil
		}
	}
	return errors.New("force fallback after capture")
}

func TestHealthContextRequiresExplicitAIConsent(t *testing.T) {
	s, handler := testServer(t)
	capture := &captureAIClient{}
	s.ai = capture
	token := installForTest(t, handler)
	for _, endpoint := range []string{"plans", "greeting"} {
		for _, consent := range []string{"", "0", "1"} {
			t.Run(endpoint+"/consent="+consent, func(t *testing.T) {
				body := `{"request_id":"req_hc_1","local_hour":9,"checkin":{"available_minutes":40},
					"health_context":{"sleep_minutes":330,"steps_today":6400,"note":"private",
					"latest_workout":{"title":"private","duration_minutes":12}},
					"available_exercise_slugs":["leg_press"]}`
				req := httptest.NewRequest(http.MethodPost, "/v1/coach/"+endpoint, strings.NewReader(body))
				req.Header.Set("Authorization", "Bearer "+token)
				if consent != "" {
					req.Header.Set("X-FitRelay-Health-AI", consent)
				}
				capture.lastInput = nil
				resp := httptest.NewRecorder()
				handler.ServeHTTP(resp, req)
				if resp.Code != http.StatusOK {
					t.Fatalf("expected 200, got %d: %s", resp.Code, resp.Body.String())
				}
				var health map[string]any
				switch p := capture.lastInput.(type) {
				case planRequest:
					health = p.HealthContext
				case greetingRequest:
					health = p.HealthContext
				default:
					t.Fatal("expected AI call")
				}
				if consent != "1" {
					if health != nil {
						t.Fatal("health data reached the AI provider without consent")
					}
				} else {
					encoded, _ := json.Marshal(health)
					if health["sleep_minutes"] != float64(330) || health["steps_today"] != float64(6400) ||
						!bytes.Contains(encoded, []byte("duration_minutes")) || bytes.Contains(encoded, []byte("private")) {
						t.Fatalf("unexpected health fields: %s", encoded)
					}
				}
				if endpoint == "greeting" {
					var got struct {
						Greeting string `json:"greeting"`
						Mood     string `json:"mood"`
						Tag      string `json:"tag"`
						Source   string `json:"source"`
					}
					if err := json.Unmarshal(resp.Body.Bytes(), &got); err != nil {
						t.Fatalf("decode greeting response: %v body=%s", err, resp.Body.String())
					}
					if got.Source != "deterministic_fallback" {
						t.Fatalf("expected deterministic_fallback, got %+v", got)
					}
					if consent != "1" {
						if got.Mood != "cheer" || got.Tag != "元气开练" || strings.Contains(got.Greeting, "睡") {
							t.Fatalf("unconsented health_context leaked into deterministic greeting: %+v", got)
						}
					} else if got.Mood != "rest" || got.Tag != "轻一点练" || !strings.Contains(got.Greeting, "5.5 小时") {
						t.Fatalf("consented low-sleep health_context missing from deterministic greeting: %+v", got)
					}
				}
			})
		}
	}

	// Empty AI tag fallback must also obey health consent filtering.
	capture.replyGreeting = &aiGreeting{Greeting: "今天稳稳开练。", Mood: "ready", Tag: ""}
	defer func() { capture.replyGreeting = nil }()
	for _, consent := range []string{"", "0", "1"} {
		t.Run("greeting_empty_tag/consent="+consent, func(t *testing.T) {
			body := `{"request_id":"req_hc_tag","local_hour":9,
				"health_context":{"sleep_minutes":330,"steps_today":6400,"note":"private"}}`
			req := httptest.NewRequest(http.MethodPost, "/v1/coach/greeting", strings.NewReader(body))
			req.Header.Set("Authorization", "Bearer "+token)
			if consent != "" {
				req.Header.Set("X-FitRelay-Health-AI", consent)
			}
			capture.lastInput = nil
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, req)
			if resp.Code != http.StatusOK {
				t.Fatalf("expected 200, got %d: %s", resp.Code, resp.Body.String())
			}
			var got struct {
				Greeting string `json:"greeting"`
				Mood     string `json:"mood"`
				Tag      string `json:"tag"`
				Source   string `json:"source"`
			}
			if err := json.Unmarshal(resp.Body.Bytes(), &got); err != nil {
				t.Fatalf("decode greeting response: %v body=%s", err, resp.Body.String())
			}
			if got.Source != "ai" || got.Greeting != "今天稳稳开练。" || got.Mood != "ready" {
				t.Fatalf("unexpected ai greeting response: %+v", got)
			}
			wantTag := "元气开练"
			if consent == "1" {
				wantTag = "轻一点练"
			}
			if got.Tag != wantTag {
				t.Fatalf("tag=%q want=%q body=%s", got.Tag, wantTag, resp.Body.String())
			}
		})
	}
}

func TestAppVersionAndDownload(t *testing.T) {
	tmp := t.TempDir()
	manifestPath := filepath.Join(tmp, "release-manifest.json")
	apkPath := filepath.Join(tmp, "FitRelay-latest.apk")
	manifestJSON := `{"version_code":42,"version_name":"1.0.0","commit":"abc1234","release_notes":"支持自动检查更新","apk_size_bytes":0,"apk_sha256":"deadbeef","download_url":"https://fitrelay-api.test/v1/app/download","fallback_url":"https://github.com/example/app.apk"}`
	if err := os.WriteFile(manifestPath, []byte(manifestJSON), 0o644); err != nil {
		t.Fatal(err)
	}
	t.Setenv("APP_RELEASE_MANIFEST_PATH", manifestPath)
	t.Setenv("APP_APK_PATH", apkPath)

	_, handler := testServer(t)

	// When local APK does not exist, version swaps download_url to fallback_url and download redirects 302.
	verResp := httptest.NewRecorder()
	handler.ServeHTTP(verResp, httptest.NewRequest(http.MethodGet, "/v1/app/version", nil))
	if verResp.Code != http.StatusOK {
		t.Fatalf("version status=%d body=%s", verResp.Code, verResp.Body.String())
	}
	var got appReleaseManifest
	if err := json.Unmarshal(verResp.Body.Bytes(), &got); err != nil {
		t.Fatal(err)
	}
	if got.VersionCode != 42 || got.DownloadURL != "https://github.com/example/app.apk" {
		t.Fatalf("unexpected fallback manifest: %+v", got)
	}
	dlMissing := httptest.NewRecorder()
	handler.ServeHTTP(dlMissing, httptest.NewRequest(http.MethodGet, "/v1/app/download", nil))
	if dlMissing.Code != http.StatusFound || dlMissing.Header().Get("Location") != "https://github.com/example/app.apk" {
		t.Fatalf("expected 302 fallback redirect, got %d loc=%q", dlMissing.Code, dlMissing.Header().Get("Location"))
	}

	// When local APK exists, version keeps primary download_url and fills size, download streams APK bytes.
	apkBytes := []byte("fake-apk-binary-content")
	if err := os.WriteFile(apkPath, apkBytes, 0o644); err != nil {
		t.Fatal(err)
	}
	verResp2 := httptest.NewRecorder()
	handler.ServeHTTP(verResp2, httptest.NewRequest(http.MethodGet, "/v1/app/version", nil))
	var got2 appReleaseManifest
	if err := json.Unmarshal(verResp2.Body.Bytes(), &got2); err != nil {
		t.Fatal(err)
	}
	if got2.DownloadURL != "https://fitrelay-api.test/v1/app/download" || got2.APKSizeBytes != int64(len(apkBytes)) {
		t.Fatalf("unexpected local manifest: %+v", got2)
	}
	dlResp := httptest.NewRecorder()
	handler.ServeHTTP(dlResp, httptest.NewRequest(http.MethodGet, "/v1/app/download", nil))
	if dlResp.Code != http.StatusOK || dlResp.Header().Get("Content-Type") != "application/vnd.android.package-archive" || dlResp.Body.String() != string(apkBytes) {
		t.Fatalf("unexpected download response code=%d ct=%q len=%d", dlResp.Code, dlResp.Header().Get("Content-Type"), dlResp.Body.Len())
	}
}

func TestAIPlanRuneValidationExtraFieldsAndGeminiEnvIsolation(t *testing.T) {
	t.Run("decodeStrictJSON tolerates markdown fences and extra fields", func(t *testing.T) {
		raw := "```json\n{\"plan_id\":\"p1\",\"load_basis\":\"explore\",\"title\":\"测试计划\",\"session_type\":\"full_body\",\"goal_summary\":\"目标\",\"coach_message\":\"教练提示\",\"estimated_minutes\":40,\"intensity_guidance\":\"稳健\",\"exercises\":[{\"item_id\":\"i1\",\"order_index\":0,\"block_type\":\"strength\",\"exercise_slug\":\"leg_press\",\"sets\":3,\"reps_min\":10,\"reps_max\":12,\"target_rir\":3,\"rest_seconds\":90,\"load_basis\":\"explore\",\"cue\":\"稳住\",\"alternative_slugs\":[]}]}\n```"
		var plan workoutPlan
		if err := decodeStrictJSON("Gemini", raw, &plan); err != nil {
			t.Fatalf("decodeStrictJSON failed: %v", err)
		}
		if plan.Title != "测试计划" || len(plan.Exercises) != 1 {
			t.Fatalf("unexpected decoded plan: %+v", plan)
		}
	})

	t.Run("validateAIPlan validates Chinese text by runes and clamps long text", func(t *testing.T) {
		// 30 Chinese chars = 90 bytes (> old 80-byte hard limit, < 60-rune cap)
		longTitle := strings.Repeat("胸背全身力量训练节奏稳定控制", 2) + "强化"
		// 120 Chinese chars = 360 bytes (> old 300-byte hard limit, < 240-rune cap)
		longMsg := strings.Repeat("今天优先保证动作轨迹稳定与呼吸节奏，控制离心速度。", 5)
		plan := workoutPlan{
			Title:             longTitle,
			SessionType:       "full_body",
			GoalSummary:       longMsg,
			CoachMessage:      longMsg,
			EstimatedMinutes:  40,
			IntensityGuidance: longMsg,
			Exercises: []workoutExercise{{
				ItemID:           "i1",
				OrderIndex:       0,
				BlockType:        "strength",
				ExerciseSlug:     "leg_press",
				Sets:             3,
				RepsMin:          10,
				RepsMax:          12,
				TargetRIR:        3,
				RestSeconds:      90,
				LoadBasis:        "explore",
				Cue:              strings.Repeat("膝盖与脚尖保持同向，不要锁死膝关节。", 5),
				AlternativeSlugs: []string{},
			}},
		}
		repaired, err := validateAIPlan(&plan, 40, map[string]bool{"leg_press": true}, nil)
		if err != nil {
			t.Fatalf("expected rich Chinese plan to pass validation, got: %v", err)
		}
		if repaired {
			t.Fatalf("expected no clamping repair within rune limits, got repaired=true")
		}

		// Over 240 runes should be clamped cleanly with repaired=true instead of hard-failing.
		plan.CoachMessage = strings.Repeat("保持呼吸稳定", 50) // 300 runes
		repaired, err = validateAIPlan(&plan, 40, map[string]bool{"leg_press": true}, nil)
		if err != nil {
			t.Fatalf("expected overlong Chinese coach_message to be clamped, got err: %v", err)
		}
		if !repaired || len([]rune(plan.CoachMessage)) != 240 {
			t.Fatalf("expected repaired=true and 240 runes, got repaired=%v runes=%d", repaired, len([]rune(plan.CoachMessage)))
		}
	})

	t.Run("newGeminiClientFromEnv ignores stale deepseek LLM vars", func(t *testing.T) {
		t.Setenv("LLM_PROVIDER", "gemini")
		t.Setenv("GEMINI_API_KEY", "g-real-key")
		t.Setenv("LLM_API_KEY", "ds-stale-key")
		t.Setenv("LLM_BASE_URL", "https://api.deepseek.com")
		t.Setenv("LLM_MODEL", "deepseek-v4-flash")
		t.Setenv("GEMINI_BASE_URL", "")
		t.Setenv("GEMINI_MODEL", "")
		t.Setenv("GEMINI_API_VERSION", "")

		client := newAIClientFromEnv()
		gc, ok := client.(*geminiClient)
		if !ok || gc == nil {
			t.Fatalf("expected *geminiClient, got %#v", client)
		}
		if gc.apiKey != "g-real-key" {
			t.Fatalf("apiKey=%q want=g-real-key", gc.apiKey)
		}
		if gc.baseURL != "https://generativelanguage.googleapis.com" {
			t.Fatalf("baseURL=%q want=https://generativelanguage.googleapis.com", gc.baseURL)
		}
		if gc.model != "gemini-4-hydrogen" {
			t.Fatalf("model=%q want=gemini-4-hydrogen", gc.model)
		}
	})
}

func TestPlanRespectsRememberedExercisePresetsAndDefault12Reps(t *testing.T) {
	t.Run("deterministic fallback applies 12 reps, 4 sets, and user preset", func(t *testing.T) {
		var req planRequest
		req.RequestID = "req_preset_fallback"
		req.Checkin.AvailableMinutes = 40
		req.Checkin.EnergyLevel = 3
		req.PreferredSetsPerExercise = 4
		req.PreferredRepsPerSet = 12
		req.ExerciseCapabilities = []exerciseCapabilityInput{
			{
				ExerciseSlug:  "machine_chest_press",
				LastLoadKG:    45,
				LastReps:      12,
				PreferredSets: 5,
				TypicalEffort: "heavy",
				Source:        "user_preset",
			},
		}

		plan := deterministicPlanForRequest(req)
		exercises, ok := plan["exercises"].([]map[string]any)
		if !ok || len(exercises) == 0 {
			t.Fatalf("unexpected exercises: %#v", plan["exercises"])
		}
		var foundChest bool
		for _, ex := range exercises {
			if ex["block_type"] != "strength" {
				continue
			}
			if ex["reps_min"] != 12 || ex["reps_max"] != 12 {
				t.Fatalf("expected 12 reps for %v, got %v-%v", ex["exercise_slug"], ex["reps_min"], ex["reps_max"])
			}
			if ex["exercise_slug"] == "machine_chest_press" {
				foundChest = true
				if ex["sets"] != 5 || ex["suggested_load_kg"] != float64(45) || ex["load_basis"] != "user_input" {
					t.Fatalf("expected preset 5 sets / 45kg / user_input for chest press, got %#v", ex)
				}
			} else if ex["sets"] != 4 {
				t.Fatalf("expected default 4 sets for %v, got %v", ex["exercise_slug"], ex["sets"])
			}
		}
		if !foundChest {
			t.Fatal("expected machine_chest_press in deterministic plan")
		}
	})

	t.Run("AI validation preserves exact user_preset load even with heavy effort", func(t *testing.T) {
		aiContent := `{"plan_id":"ignored","title":"40 分钟胸部训练","session_type":"upper_body","goal_summary":"保持常用重量。","coach_message":"动作稳定。","estimated_minutes":40,"intensity_guidance":"保留余力。","exercises":[{"item_id":"item_1","order_index":0,"block_type":"strength","exercise_slug":"machine_chest_press","sets":5,"reps_min":12,"reps_max":12,"target_rir":2,"rest_seconds":90,"suggested_load_kg":45,"load_basis":"user_input","cue":"保持稳定。","alternative_slugs":[]}]}`
		var capturedSystem string
		upstream, ai := deepSeekStub(t, aiContent, func(request chatCompletionRequest, _ *http.Request) {
			capturedSystem = request.Messages[0].Content
		})
		defer upstream.Close()

		s, handler := testServer(t)
		s.ai = ai
		token := installForTest(t, handler)
		body := `{"request_id":"req_ai_preset","checkin":{"available_minutes":40,"energy_level":3,"pain":[]},"preferred_sets_per_exercise":4,"preferred_reps_per_set":12,"exercise_capabilities":[{"exercise_slug":"machine_chest_press","last_load_kg":45,"last_reps":12,"preferred_sets":5,"typical_effort":"heavy","source":"user_preset"}],"available_exercise_slugs":["machine_chest_press"]}`
		req := httptest.NewRequest(http.MethodPost, "/v1/coach/plans", bytes.NewBufferString(body))
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK {
			t.Fatalf("status=%d body=%s", resp.Code, resp.Body.String())
		}
		if !strings.Contains(capturedSystem, "单组 12 次") || !strings.Contains(capturedSystem, "preferred_sets") {
			t.Fatal("system prompt missing 12-rep default or preferred_sets instructions")
		}
		var envelope struct {
			Source string      `json:"source"`
			Plan   workoutPlan `json:"plan"`
		}
		if err := json.Unmarshal(resp.Body.Bytes(), &envelope); err != nil {
			t.Fatal(err)
		}
		if envelope.Source != "ai" {
			t.Fatalf("expected source=ai without clamping user_preset, got %s", envelope.Source)
		}
		ex := envelope.Plan.Exercises[0]
		if ex.Sets != 5 || ex.RepsMin != 12 || ex.RepsMax != 12 || ex.SuggestedLoadKG == nil || *ex.SuggestedLoadKG != 45 || ex.LoadBasis != "user_input" {
			t.Fatalf("unexpected exercise: %#v", ex)
		}
	})
}

func installWithCode(t *testing.T, handler http.Handler, code string) string {
	t.Helper()
	body, _ := json.Marshal(map[string]string{
		"invite_code": code,
		"platform":    "android",
		"app_version": "0.3.0",
	})
	resp := httptest.NewRecorder()
	handler.ServeHTTP(resp, httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewReader(body)))
	if resp.Code != http.StatusCreated {
		t.Fatalf("install code=%s status=%d body=%s", code, resp.Code, resp.Body.String())
	}
	var out map[string]string
	if err := json.Unmarshal(resp.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	return out["access_token"]
}

func TestCoursePacksCRUDAndOwnerSharingAcrossInstallations(t *testing.T) {
	s, handler := testServer(t)
	now := time.Now().UnixMilli()
	if _, err := s.db.Exec(
		`INSERT INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms) VALUES(?,?,?,?,?,?,?)`,
		"inv_other", tokenHash("OTHER-KEY-002"), "other", 10, 0, now, now,
	); err != nil {
		t.Fatal(err)
	}

	tokenA1 := installWithCode(t, handler, testInviteCode)
	tokenA2 := installWithCode(t, handler, testInviteCode) // Same API key, new device/reinstall
	tokenB := installWithCode(t, handler, "OTHER-KEY-002") // Different API key

	// Validation: empty name rejected
	badReq := httptest.NewRequest(http.MethodPut, "/v1/course-packs/p_bad", bytes.NewBufferString(`{"name":"  ","exercises":[{"exercise_slug":"leg_press","sets":4}]}`))
	badReq.Header.Set("Authorization", "Bearer "+tokenA1)
	badResp := httptest.NewRecorder()
	handler.ServeHTTP(badResp, badReq)
	if badResp.Code != http.StatusUnprocessableEntity {
		t.Fatalf("expected 422 for empty name, got %d body=%s", badResp.Code, badResp.Body.String())
	}

	// Create on device A1
	createBody := `{"name":"周三推胸","exercises":[{"item_id":"item_1","exercise_slug":"machine_chest_press","name":"器械推胸","sets":4,"reps_min":12,"reps_max":12,"suggested_load_kg":40}],"created_at_ms":1000,"updated_at_ms":1000}`
	putReq := httptest.NewRequest(http.MethodPut, "/v1/course-packs/p_push", bytes.NewBufferString(createBody))
	putReq.Header.Set("Authorization", "Bearer "+tokenA1)
	putResp := httptest.NewRecorder()
	handler.ServeHTTP(putResp, putReq)
	if putResp.Code != http.StatusOK {
		t.Fatalf("PUT status=%d body=%s", putResp.Code, putResp.Body.String())
	}

	// Visible on device A2 (same invite_code_id)
	listA2Req := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	listA2Req.Header.Set("Authorization", "Bearer "+tokenA2)
	listA2Resp := httptest.NewRecorder()
	handler.ServeHTTP(listA2Resp, listA2Req)
	if listA2Resp.Code != http.StatusOK || !bytes.Contains(listA2Resp.Body.Bytes(), []byte("周三推胸")) {
		t.Fatalf("expected pack shared on device A2, status=%d body=%s", listA2Resp.Code, listA2Resp.Body.String())
	}

	// Isolated from user B
	listBReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	listBReq.Header.Set("Authorization", "Bearer "+tokenB)
	listBResp := httptest.NewRecorder()
	handler.ServeHTTP(listBResp, listBReq)
	if listBResp.Code != http.StatusOK || bytes.Contains(listBResp.Body.Bytes(), []byte("周三推胸")) {
		t.Fatalf("expected user B isolated, status=%d body=%s", listBResp.Code, listBResp.Body.String())
	}

	// Rename + record_use via PATCH on A2
	patchReq := httptest.NewRequest(http.MethodPatch, "/v1/course-packs/p_push", bytes.NewBufferString(`{"name":"胸肌强化","record_use":true}`))
	patchReq.Header.Set("Authorization", "Bearer "+tokenA2)
	patchResp := httptest.NewRecorder()
	handler.ServeHTTP(patchResp, patchReq)
	if patchResp.Code != http.StatusOK {
		t.Fatalf("PATCH status=%d body=%s", patchResp.Code, patchResp.Body.String())
	}
	var patchOut struct {
		CoursePack coursePackPayload `json:"course_pack"`
	}
	if err := json.Unmarshal(patchResp.Body.Bytes(), &patchOut); err != nil {
		t.Fatal(err)
	}
	if patchOut.CoursePack.Name != "胸肌强化" || patchOut.CoursePack.UsageCount != 1 || patchOut.CoursePack.LastUsedAtMs == nil {
		t.Fatalf("unexpected patched pack: %#v", patchOut.CoursePack)
	}

	// Delete on A1
	delReq := httptest.NewRequest(http.MethodDelete, "/v1/course-packs/p_push", nil)
	delReq.Header.Set("Authorization", "Bearer "+tokenA1)
	delResp := httptest.NewRecorder()
	handler.ServeHTTP(delResp, delReq)
	if delResp.Code != http.StatusOK {
		t.Fatalf("DELETE status=%d body=%s", delResp.Code, delResp.Body.String())
	}

	// Confirm empty on A2
	listAfterReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	listAfterReq.Header.Set("Authorization", "Bearer "+tokenA2)
	listAfterResp := httptest.NewRecorder()
	handler.ServeHTTP(listAfterResp, listAfterReq)
	var afterOut struct {
		CoursePacks []coursePackPayload `json:"course_packs"`
	}
	if err := json.Unmarshal(listAfterResp.Body.Bytes(), &afterOut); err != nil {
		t.Fatal(err)
	}
	if len(afterOut.CoursePacks) != 0 {
		t.Fatalf("expected 0 course packs after delete, got %d", len(afterOut.CoursePacks))
	}
}

func TestExercisePresetsCRUDAndOwnerSharingAcrossInstallations(t *testing.T) {
	s, handler := testServer(t)
	now := time.Now().UnixMilli()
	if _, err := s.db.Exec(
		`INSERT INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms) VALUES(?,?,?,?,?,?,?)`,
		"inv_other_p", tokenHash("OTHER-KEY-PRESET"), "other", 10, 0, now, now,
	); err != nil {
		t.Fatal(err)
	}

	tokenA1 := installWithCode(t, handler, testInviteCode)
	tokenA2 := installWithCode(t, handler, testInviteCode)
	tokenB := installWithCode(t, handler, "OTHER-KEY-PRESET")

	// Partial merge: save load first, then sets
	put1 := httptest.NewRequest(http.MethodPut, "/v1/exercise-presets/machine_chest_press", bytes.NewBufferString(`{"load_kg":40}`))
	put1.Header.Set("Authorization", "Bearer "+tokenA1)
	r1 := httptest.NewRecorder()
	handler.ServeHTTP(r1, put1)
	if r1.Code != http.StatusOK {
		t.Fatalf("PUT load status=%d body=%s", r1.Code, r1.Body.String())
	}

	put2 := httptest.NewRequest(http.MethodPut, "/v1/exercise-presets/machine_chest_press", bytes.NewBufferString(`{"sets":5}`))
	put2.Header.Set("Authorization", "Bearer "+tokenA1)
	r2 := httptest.NewRecorder()
	handler.ServeHTTP(r2, put2)
	if r2.Code != http.StatusOK {
		t.Fatalf("PUT sets status=%d body=%s", r2.Code, r2.Body.String())
	}

	// Merge rest_seconds while keeping load and sets, clamping to [0, 600]
	restCases := []struct {
		body    string
		want    int
		checkA2 bool
	}{
		{body: `{"rest_seconds":-1}`, want: 0},
		{body: `{"rest_seconds":5}`, want: 5},
		{body: `{"rest_seconds":0}`, want: 0, checkA2: true},
		{body: `{"rest_seconds":600}`, want: 600},
		{body: `{"rest_seconds":360}`, want: 360},
		{body: `{"rest_seconds":999}`, want: 600},
	}
	for _, tc := range restCases {
		putRestCase := httptest.NewRequest(http.MethodPut, "/v1/exercise-presets/machine_chest_press", bytes.NewBufferString(tc.body))
		putRestCase.Header.Set("Authorization", "Bearer "+tokenA1)
		rRestCase := httptest.NewRecorder()
		handler.ServeHTTP(rRestCase, putRestCase)
		if rRestCase.Code != http.StatusOK {
			t.Fatalf("PUT %s status=%d body=%s", tc.body, rRestCase.Code, rRestCase.Body.String())
		}
		var putOut struct {
			Preset *exercisePresetPayload `json:"exercise_preset"`
		}
		if err := json.Unmarshal(rRestCase.Body.Bytes(), &putOut); err != nil {
			t.Fatalf("PUT %s unmarshal error: %v body=%s", tc.body, err, rRestCase.Body.String())
		}
		if putOut.Preset == nil || putOut.Preset.LoadKG == nil || *putOut.Preset.LoadKG != 40 ||
			putOut.Preset.Sets == nil || *putOut.Preset.Sets != 5 ||
			putOut.Preset.RestSeconds == nil || *putOut.Preset.RestSeconds != tc.want {
			t.Fatalf("PUT %s expected load=40 sets=5 rest_seconds=%d, got %#v body=%s", tc.body, tc.want, putOut.Preset, rRestCase.Body.String())
		}
		if tc.checkA2 {
			getZeroA2 := httptest.NewRequest(http.MethodGet, "/v1/exercise-presets", nil)
			getZeroA2.Header.Set("Authorization", "Bearer "+tokenA2)
			respZeroA2 := httptest.NewRecorder()
			handler.ServeHTTP(respZeroA2, getZeroA2)
			if respZeroA2.Code != http.StatusOK {
				t.Fatalf("GET on A2 after %s status=%d body=%s", tc.body, respZeroA2.Code, respZeroA2.Body.String())
			}
			var outZeroA2 struct {
				Presets map[string]exercisePresetPayload `json:"exercise_presets"`
			}
			if err := json.Unmarshal(respZeroA2.Body.Bytes(), &outZeroA2); err != nil {
				t.Fatal(err)
			}
			pZero := outZeroA2.Presets["machine_chest_press"]
			if pZero.LoadKG == nil || *pZero.LoadKG != 40 || pZero.Sets == nil || *pZero.Sets != 5 ||
				pZero.RestSeconds == nil || *pZero.RestSeconds != 0 {
				t.Fatalf("expected explicit rest_seconds=0 readable on A2, got %#v body=%s", pZero, respZeroA2.Body.String())
			}
		}
	}

	putRest := httptest.NewRequest(http.MethodPut, "/v1/exercise-presets/machine_chest_press", bytes.NewBufferString(`{"rest_seconds":120}`))
	putRest.Header.Set("Authorization", "Bearer "+tokenA1)
	rRest := httptest.NewRecorder()
	handler.ServeHTTP(rRest, putRest)
	if rRest.Code != http.StatusOK {
		t.Fatalf("PUT rest_seconds status=%d body=%s", rRest.Code, rRest.Body.String())
	}

	// Updating load_kg alone preserves rest_seconds=120
	putLoadAgain := httptest.NewRequest(http.MethodPut, "/v1/exercise-presets/machine_chest_press", bytes.NewBufferString(`{"load_kg":45}`))
	putLoadAgain.Header.Set("Authorization", "Bearer "+tokenA1)
	rLoadAgain := httptest.NewRecorder()
	handler.ServeHTTP(rLoadAgain, putLoadAgain)
	if rLoadAgain.Code != http.StatusOK || !bytes.Contains(rLoadAgain.Body.Bytes(), []byte(`"rest_seconds":120`)) {
		t.Fatalf("expected partial load update to preserve rest_seconds=120, got status=%d body=%s", rLoadAgain.Code, rLoadAgain.Body.String())
	}

	// Read on A2 (merged load=45, sets=5, rest_seconds=120)
	getA2 := httptest.NewRequest(http.MethodGet, "/v1/exercise-presets", nil)
	getA2.Header.Set("Authorization", "Bearer "+tokenA2)
	respA2 := httptest.NewRecorder()
	handler.ServeHTTP(respA2, getA2)
	var outA2 struct {
		Presets map[string]exercisePresetPayload `json:"exercise_presets"`
	}
	if err := json.Unmarshal(respA2.Body.Bytes(), &outA2); err != nil {
		t.Fatal(err)
	}
	p := outA2.Presets["machine_chest_press"]
	if p.LoadKG == nil || *p.LoadKG != 45 || p.Sets == nil || *p.Sets != 5 || p.RestSeconds == nil || *p.RestSeconds != 120 {
		t.Fatalf("unexpected merged preset on A2: %#v", p)
	}

	// Clearing rest_seconds keeps load and sets
	putClearRest := httptest.NewRequest(http.MethodPut, "/v1/exercise-presets/machine_chest_press", bytes.NewBufferString(`{"clear_rest_seconds":true}`))
	putClearRest.Header.Set("Authorization", "Bearer "+tokenA1)
	rClearRest := httptest.NewRecorder()
	handler.ServeHTTP(rClearRest, putClearRest)
	if rClearRest.Code != http.StatusOK || bytes.Contains(rClearRest.Body.Bytes(), []byte(`"rest_seconds"`)) {
		t.Fatalf("expected rest_seconds cleared, got status=%d body=%s", rClearRest.Code, rClearRest.Body.String())
	}

	// Fallback plan honors preferred_rest_seconds
	var fbReq planRequest
	fbReq.Checkin.AvailableMinutes = 60
	fbReq.ExerciseCapabilities = []exerciseCapabilityInput{
		{ExerciseSlug: "machine_chest_press", PreferredRestSeconds: 135},
	}
	fbPlan := deterministicPlanForRequest(fbReq)
	fbExercises, _ := fbPlan["exercises"].([]map[string]any)
	foundChestRest := false
	for _, ex := range fbExercises {
		if ex["exercise_slug"] == "machine_chest_press" && ex["rest_seconds"] == 135 {
			foundChestRest = true
		}
	}
	if !foundChestRest {
		t.Fatalf("expected deterministicPlanForRequest to apply preferred_rest_seconds=135 for machine_chest_press, got %#v", fbExercises)
	}

	// Isolated from user B
	getB := httptest.NewRequest(http.MethodGet, "/v1/exercise-presets", nil)
	getB.Header.Set("Authorization", "Bearer "+tokenB)
	respB := httptest.NewRecorder()
	handler.ServeHTTP(respB, getB)
	if bytes.Contains(respB.Body.Bytes(), []byte("machine_chest_press")) {
		t.Fatalf("expected user B isolated, got %s", respB.Body.String())
	}

	// Delete on A1
	delReq := httptest.NewRequest(http.MethodDelete, "/v1/exercise-presets/machine_chest_press", nil)
	delReq.Header.Set("Authorization", "Bearer "+tokenA1)
	delResp := httptest.NewRecorder()
	handler.ServeHTTP(delResp, delReq)
	if delResp.Code != http.StatusOK {
		t.Fatalf("DELETE preset status=%d body=%s", delResp.Code, delResp.Body.String())
	}

	getA2After := httptest.NewRequest(http.MethodGet, "/v1/exercise-presets", nil)
	getA2After.Header.Set("Authorization", "Bearer "+tokenA2)
	respA2After := httptest.NewRecorder()
	handler.ServeHTTP(respA2After, getA2After)
	if bytes.Contains(respA2After.Body.Bytes(), []byte("machine_chest_press")) {
		t.Fatalf("expected preset deleted on A2, got %s", respA2After.Body.String())
	}
}

func TestCoachGreetingAndSummaryCommentary(t *testing.T) {
	_, handler := testServer(t)
	token := installWithCode(t, handler, testInviteCode)

	// Late-night fallback greeting
	nightReq := httptest.NewRequest(http.MethodPost, "/v1/coach/greeting", bytes.NewBufferString(`{
		"request_id":"greet_night",
		"local_hour":23
	}`))
	nightReq.Header.Set("Authorization", "Bearer "+token)
	nightResp := httptest.NewRecorder()
	handler.ServeHTTP(nightResp, nightReq)
	if nightResp.Code != http.StatusOK {
		t.Fatalf("greeting status=%d body=%s", nightResp.Code, nightResp.Body.String())
	}
	if !bytes.Contains(nightResp.Body.Bytes(), []byte(`"mood":"night"`)) {
		t.Fatalf("expected night mood greeting, got %s", nightResp.Body.String())
	}

	// Self-note recall greeting
	noteReq := httptest.NewRequest(http.MethodPost, "/v1/coach/greeting", bytes.NewBufferString(`{
		"request_id":"greet_note",
		"local_hour":19,
		"last_workout":{"self_note":"右肩有点紧，下次多热身"}
	}`))
	noteReq.Header.Set("Authorization", "Bearer "+token)
	noteResp := httptest.NewRecorder()
	handler.ServeHTTP(noteResp, noteReq)
	if noteResp.Code != http.StatusOK || !bytes.Contains(noteResp.Body.Bytes(), []byte("右肩有点紧")) {
		t.Fatalf("expected self_note recall greeting, got status=%d body=%s", noteResp.Code, noteResp.Body.String())
	}

	// Low-sleep greeting without consent header ignores health_context even in rules-only mode.
	unconsentedSleepReq := httptest.NewRequest(http.MethodPost, "/v1/coach/greeting", bytes.NewBufferString(`{
		"request_id":"greet_sleep_unconsented",
		"local_hour":18,
		"health_context":{"sleep_minutes":310}
	}`))
	unconsentedSleepReq.Header.Set("Authorization", "Bearer "+token)
	unconsentedSleepResp := httptest.NewRecorder()
	handler.ServeHTTP(unconsentedSleepResp, unconsentedSleepReq)
	if unconsentedSleepResp.Code != http.StatusOK ||
		!bytes.Contains(unconsentedSleepResp.Body.Bytes(), []byte(`"mood":"wave"`)) ||
		!bytes.Contains(unconsentedSleepResp.Body.Bytes(), []byte(`"tag":"今晚陪练"`)) ||
		bytes.Contains(unconsentedSleepResp.Body.Bytes(), []byte("睡")) {
		t.Fatalf("expected unconsented low-sleep greeting to ignore health_context, got status=%d body=%s", unconsentedSleepResp.Code, unconsentedSleepResp.Body.String())
	}

	// Low-sleep greeting with explicit consent header uses filtered sleep_minutes.
	sleepReq := httptest.NewRequest(http.MethodPost, "/v1/coach/greeting", bytes.NewBufferString(`{
		"request_id":"greet_sleep",
		"local_hour":18,
		"health_context":{"sleep_minutes":310}
	}`))
	sleepReq.Header.Set("Authorization", "Bearer "+token)
	sleepReq.Header.Set(healthAIConsentHeader, "1")
	sleepResp := httptest.NewRecorder()
	handler.ServeHTTP(sleepResp, sleepReq)
	if sleepResp.Code != http.StatusOK || !bytes.Contains(sleepResp.Body.Bytes(), []byte(`"mood":"rest"`)) {
		t.Fatalf("expected low-sleep rest mood greeting, got status=%d body=%s", sleepResp.Code, sleepResp.Body.String())
	}

	// Summary returns coach_comment reacting to mood_tag & self_note
	sumReq := httptest.NewRequest(http.MethodPost, "/v1/coach/summaries", bytes.NewBufferString(`{
		"request_id":"sum_comment_1",
		"session":{
			"actual_duration_seconds":1800,
			"completed_sets":12,
			"mood_tag":"great",
			"self_note":"今天状态真好，下次尝试加 2.5 kg"
		}
	}`))
	sumReq.Header.Set("Authorization", "Bearer "+token)
	sumResp := httptest.NewRecorder()
	handler.ServeHTTP(sumResp, sumReq)
	if sumResp.Code != http.StatusOK {
		t.Fatalf("summary status=%d body=%s", sumResp.Code, sumResp.Body.String())
	}
	if !bytes.Contains(sumResp.Body.Bytes(), []byte(`"coach_comment"`)) ||
		!bytes.Contains(sumResp.Body.Bytes(), []byte("小纸条")) {
		t.Fatalf("expected warm coach_comment acknowledging self_note, got %s", sumResp.Body.String())
	}
}

func TestCoachChatPersistenceAndMemoryExtraction(t *testing.T) {
	s, handler := testServer(t)
	tokenA := installWithCode(t, handler, testInviteCode)
	tokenA2 := installWithCode(t, handler, testInviteCode)
	_, _ = s.db.Exec(`INSERT INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms) VALUES(?,?,?,100,0,1,1)`, "inv_other_kimo", tokenHash("OTHER-KIMO-CODE"), "other")
	tokenB := installWithCode(t, handler, "OTHER-KIMO-CODE")

	// Turn 1: user shares a shoulder constraint and disliked exercise.
	req1 := httptest.NewRequest(http.MethodPost, "/v1/coach/chat", bytes.NewBufferString(`{
		"request_id":"chat_1",
		"client_message_id":"msg_u_1",
		"message":"右肩热身需要久一点，我不喜欢杠铃硬拉"
	}`))
	req1.Header.Set("Authorization", "Bearer "+tokenA)
	resp1 := httptest.NewRecorder()
	handler.ServeHTTP(resp1, req1)
	if resp1.Code != http.StatusOK {
		t.Fatalf("chat1 status=%d body=%s", resp1.Code, resp1.Body.String())
	}
	var turn1 struct {
		UserMessage      coachChatMessagePayload `json:"user_message"`
		AssistantMessage coachChatMessagePayload `json:"assistant_message"`
		NewMemories      []coachMemoryPayload    `json:"new_memories"`
		Memories         []coachMemoryPayload    `json:"memories"`
		Source           string                  `json:"source"`
	}
	if err := json.Unmarshal(resp1.Body.Bytes(), &turn1); err != nil {
		t.Fatal(err)
	}
	if turn1.UserMessage.ID != "msg_u_1" || turn1.AssistantMessage.Content == "" {
		t.Fatalf("unexpected turn1 payload: %+v", turn1)
	}
	if len(turn1.NewMemories) < 2 {
		t.Fatalf("expected >=2 extracted memories, got %+v", turn1.NewMemories)
	}

	// Second device sharing invite code sees chat history & memories.
	getReq := httptest.NewRequest(http.MethodGet, "/v1/coach/chat?limit=20", nil)
	getReq.Header.Set("Authorization", "Bearer "+tokenA2)
	getResp := httptest.NewRecorder()
	handler.ServeHTTP(getResp, getReq)
	if getResp.Code != http.StatusOK {
		t.Fatalf("get chat status=%d body=%s", getResp.Code, getResp.Body.String())
	}
	var hist struct {
		Messages []coachChatMessagePayload `json:"messages"`
		Memories []coachMemoryPayload      `json:"memories"`
	}
	if err := json.Unmarshal(getResp.Body.Bytes(), &hist); err != nil {
		t.Fatal(err)
	}
	if len(hist.Messages) != 2 || len(hist.Memories) < 2 {
		t.Fatalf("expected 2 messages and >=2 memories on A2, got msgs=%d mems=%d", len(hist.Messages), len(hist.Memories))
	}

	// Turn 2: asking what Kimo remembers recalls persisted memories without duplicating.
	req2 := httptest.NewRequest(http.MethodPost, "/v1/coach/chat", bytes.NewBufferString(`{
		"request_id":"chat_2",
		"message":"你记得我的哪些事？"
	}`))
	req2.Header.Set("Authorization", "Bearer "+tokenA2)
	resp2 := httptest.NewRecorder()
	handler.ServeHTTP(resp2, req2)
	if resp2.Code != http.StatusOK {
		t.Fatalf("chat2 status=%d body=%s", resp2.Code, resp2.Body.String())
	}
	var turn2 struct {
		AssistantMessage coachChatMessagePayload `json:"assistant_message"`
		NewMemories      []coachMemoryPayload    `json:"new_memories"`
	}
	if err := json.Unmarshal(resp2.Body.Bytes(), &turn2); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(turn2.AssistantMessage.Content, "右肩") || !strings.Contains(turn2.AssistantMessage.Content, "硬拉") {
		t.Fatalf("expected recall reply, got %q", turn2.AssistantMessage.Content)
	}
	if len(turn2.NewMemories) != 0 {
		t.Fatalf("expected no duplicate memories, got %+v", turn2.NewMemories)
	}

	// Other invite code is isolated.
	getB := httptest.NewRequest(http.MethodGet, "/v1/coach/chat", nil)
	getB.Header.Set("Authorization", "Bearer "+tokenB)
	respB := httptest.NewRecorder()
	handler.ServeHTTP(respB, getB)
	if respB.Code != http.StatusOK || bytes.Contains(respB.Body.Bytes(), []byte("右肩")) {
		t.Fatalf("expected owner isolation for tokenB, got %s", respB.Body.String())
	}

	// Clear chat keeps long-term memories intact.
	delChat := httptest.NewRequest(http.MethodDelete, "/v1/coach/chat", nil)
	delChat.Header.Set("Authorization", "Bearer "+tokenA)
	delResp := httptest.NewRecorder()
	handler.ServeHTTP(delResp, delChat)
	if delResp.Code != http.StatusOK {
		t.Fatalf("clear chat status=%d body=%s", delResp.Code, delResp.Body.String())
	}
	getAfter := httptest.NewRequest(http.MethodGet, "/v1/coach/chat", nil)
	getAfter.Header.Set("Authorization", "Bearer "+tokenA)
	afterResp := httptest.NewRecorder()
	handler.ServeHTTP(afterResp, getAfter)
	var after struct {
		Messages []coachChatMessagePayload `json:"messages"`
		Memories []coachMemoryPayload      `json:"memories"`
	}
	if err := json.Unmarshal(afterResp.Body.Bytes(), &after); err != nil {
		t.Fatal(err)
	}
	if len(after.Messages) != 0 || len(after.Memories) < 2 {
		t.Fatalf("expected messages cleared & memories retained, got msgs=%d mems=%d", len(after.Messages), len(after.Memories))
	}

	// Memory PUT & DELETE CRUD.
	putMem := httptest.NewRequest(http.MethodPut, "/v1/coach/memories/mem_manual_1", bytes.NewBufferString(`{
		"memory_type":"habit",
		"content":"每周三和周六晚上练",
		"source":"user",
		"confidence":1,
		"status":"confirmed"
	}`))
	putMem.Header.Set("Authorization", "Bearer "+tokenA)
	putResp := httptest.NewRecorder()
	handler.ServeHTTP(putResp, putMem)
	if putResp.Code != http.StatusOK {
		t.Fatalf("put memory status=%d body=%s", putResp.Code, putResp.Body.String())
	}
	delMem := httptest.NewRequest(http.MethodDelete, "/v1/coach/memories/mem_manual_1", nil)
	delMem.Header.Set("Authorization", "Bearer "+tokenA)
	delMemResp := httptest.NewRecorder()
	handler.ServeHTTP(delMemResp, delMem)
	if delMemResp.Code != http.StatusOK {
		t.Fatalf("delete memory status=%d body=%s", delMemResp.Code, delMemResp.Body.String())
	}
	listMem := httptest.NewRequest(http.MethodGet, "/v1/coach/memories", nil)
	listMem.Header.Set("Authorization", "Bearer "+tokenA)
	listMemResp := httptest.NewRecorder()
	handler.ServeHTTP(listMemResp, listMem)
	if listMemResp.Code != http.StatusOK || bytes.Contains(listMemResp.Body.Bytes(), []byte("mem_manual_1")) {
		t.Fatalf("expected mem_manual_1 deleted, got %s", listMemResp.Body.String())
	}
}

func TestCoachChatWithAIAndDeduplication(t *testing.T) {
	stub, client := deepSeekStub(t, `{
		"reply": "收到啦！Kimo 已经记住你更喜欢晚间训练，也避免重复记旧的。",
		"mood": "cheer",
		"new_memories": [
			{"memory_type": "habit", "content": "喜欢晚上八点后训练"},
			{"memory_type": "constraint", "content": "右肩热身需要久一点"}
		]
	}`, nil)
	defer stub.Close()

	s, handler := testServer(t)
	s.ai = client
	token := installWithCode(t, handler, testInviteCode)

	// Seed an existing memory via client_memories.
	req := httptest.NewRequest(http.MethodPost, "/v1/coach/chat", bytes.NewBufferString(`{
		"request_id":"chat_ai_1",
		"message":"我一般晚上八点后才去健身房",
		"client_memories":[{"id":"mem_seed_1","memory_type":"constraint","content":"右肩热身需要久一点","source":"onboarding","confidence":0.95,"status":"confirmed"}]
	}`))
	req.Header.Set("Authorization", "Bearer "+token)
	resp := httptest.NewRecorder()
	handler.ServeHTTP(resp, req)
	if resp.Code != http.StatusOK {
		t.Fatalf("ai chat status=%d body=%s", resp.Code, resp.Body.String())
	}
	var out struct {
		Source      string               `json:"source"`
		NewMemories []coachMemoryPayload `json:"new_memories"`
		Memories    []coachMemoryPayload `json:"memories"`
	}
	if err := json.Unmarshal(resp.Body.Bytes(), &out); err != nil {
		t.Fatal(err)
	}
	if out.Source != "ai" {
		t.Fatalf("expected source=ai, got %s", out.Source)
	}
	if len(out.NewMemories) != 1 || out.NewMemories[0].Content != "喜欢晚上八点后训练" {
		t.Fatalf("expected deduplicated new memory, got %+v", out.NewMemories)
	}
	if len(out.Memories) != 2 {
		t.Fatalf("expected 2 total memories (1 seeded + 1 new), got %+v", out.Memories)
	}
}

func TestDemoInviteDisabledByDefaultAndRequiresExactEnvOptIn(t *testing.T) {
	t.Run("brand-new DB seeds no invites and rejects demo key", func(t *testing.T) {
		t.Setenv("ALLOW_DEMO_INVITE", "")
		t.Setenv("DEFAULT_INVITE_CODE", "")
		t.Setenv("INVITE_CODES", "")
		t.Setenv("INVITE_CODE_HASHES", "")

		db := newTestDB(t)
		var count int
		if err := db.QueryRow(`SELECT COUNT(*) FROM invite_codes`).Scan(&count); err != nil {
			t.Fatal(err)
		}
		if count != 0 {
			t.Fatalf("expected 0 seeded invite codes on brand-new DB, got %d", count)
		}

		handler := (&server{db: db}).routes()
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"EARLY-ACCESS-001","platform":"android","app_version":"0.3.0"}`)))
		if resp.Code != http.StatusBadRequest {
			t.Fatalf("expected 400 for demo key by default, got %d body=%s", resp.Code, resp.Body.String())
		}
	})

	for _, badOptIn := range []string{"1", "TRUE", "yes", "false", "true "} {
		t.Run("non-exact opt-in rejected: "+badOptIn, func(t *testing.T) {
			t.Setenv("ALLOW_DEMO_INVITE", badOptIn)
			t.Setenv("DEFAULT_INVITE_CODE", "EARLY-ACCESS-001")
			t.Setenv("INVITE_CODES", "EARLY-ACCESS-001")
			t.Setenv("INVITE_CODE_HASHES", tokenHash("EARLY-ACCESS-001"))

			db := newTestDB(t)
			var count int
			if err := db.QueryRow(`SELECT COUNT(*) FROM invite_codes WHERE code_hash=?`, tokenHash("EARLY-ACCESS-001")).Scan(&count); err != nil {
				t.Fatal(err)
			}
			if count != 0 {
				t.Fatalf("expected demo invite not seeded for ALLOW_DEMO_INVITE=%q, got count=%d", badOptIn, count)
			}
		})
	}

	t.Run("exact ALLOW_DEMO_INVITE=true enables demo invite with stable ID", func(t *testing.T) {
		t.Setenv("APP_ENV", "development")
		t.Setenv("ALLOW_DEMO_INVITE", "true")
		t.Setenv("DEFAULT_INVITE_CODE", "")
		t.Setenv("INVITE_CODES", "")
		t.Setenv("INVITE_CODE_HASHES", "")

		db := newTestDB(t)
		var id string
		if err := db.QueryRow(`SELECT id FROM invite_codes WHERE code_hash=?`, tokenHash("EARLY-ACCESS-001")).Scan(&id); err != nil {
			t.Fatal(err)
		}
		wantID := "inv_" + tokenHash("EARLY-ACCESS-001")[:12]
		if id != wantID {
			t.Fatalf("demo invite id=%q want=%q", id, wantID)
		}

		handler := (&server{db: db}).routes()
		token := installWithCode(t, handler, "EARLY-ACCESS-001")
		req := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
		req.Header.Set("Authorization", "Bearer "+token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK {
			t.Fatalf("expected 200 with explicit demo opt-in, got %d body=%s", resp.Code, resp.Body.String())
		}
	})
}

func TestExistingDBDisablesDemoNonDestructivelyAndPreservesLegitimateRows(t *testing.T) {
	// Simulate an existing DB that previously had demo invite, personal key hash,
	// and a configured non-demo invite with active installations and owned data.
	t.Setenv("APP_ENV", "development")
	t.Setenv("ALLOW_DEMO_INVITE", "true")
	t.Setenv("DEFAULT_INVITE_CODE", "PROD-CONFIGURED-KEY")
	t.Setenv("INVITE_CODES", "")
	t.Setenv("INVITE_CODE_HASHES", "")

	db := newTestDB(t)
	s := &server{db: db}
	handler := s.routes()

	// Seed pre-existing personal hash row and an active installation under it.
	now := time.Now().UnixMilli()
	personalHash := "535fbbe70562ece8938093a0a498d45ca865f94255a35b1b77581f11742908f7"
	personalInviteID := "inv_h_" + personalHash[:12]
	personalToken := "existing-personal-access-token-1234567890"
	if _, err := db.Exec(
		`INSERT INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms)
		 VALUES(?,?,?,10000,1,?,?)`,
		personalInviteID, personalHash, "key", now, now,
	); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(
		`INSERT INTO installations(id, token_hash, invite_code_id, status, app_platform, app_version, created_at_ms, last_seen_at_ms)
		 VALUES(?,?,?,?,?,?,?,?)`,
		"ins_personal_legacy", tokenHash(personalToken), personalInviteID, "active", "android", "0.3.0", now, now,
	); err != nil {
		t.Fatal(err)
	}

	demoToken := installWithCode(t, handler, "EARLY-ACCESS-001")
	configuredToken := installWithCode(t, handler, "PROD-CONFIGURED-KEY")

	// Save one course pack for each owner.
	for _, item := range []struct {
		token string
		id    string
		name  string
	}{
		{demoToken, "pack_demo", "演示课程包"},
		{personalToken, "pack_personal", "个人课程包"},
		{configuredToken, "pack_prod", "正式课程包"},
	} {
		req := httptest.NewRequest(http.MethodPut, "/v1/course-packs/"+item.id, bytes.NewBufferString(`{"name":"`+item.name+`","exercises":[{"exercise_slug":"leg_press","sets":4}]}`))
		req.Header.Set("Authorization", "Bearer "+item.token)
		resp := httptest.NewRecorder()
		handler.ServeHTTP(resp, req)
		if resp.Code != http.StatusOK {
			t.Fatalf("seed pack %s failed: %d body=%s", item.id, resp.Code, resp.Body.String())
		}
	}

	// Restart in production mode (no ALLOW_DEMO_INVITE, no DEFAULT_INVITE_CODE).
	t.Setenv("ALLOW_DEMO_INVITE", "")
	t.Setenv("DEFAULT_INVITE_CODE", "")
	if err := migrate(db); err != nil {
		t.Fatalf("migrate on existing DB failed: %v", err)
	}

	// Non-destructive check: demo invite, installation, and owned data rows remain untouched.
	demoInviteID := "inv_" + tokenHash("EARLY-ACCESS-001")[:12]
	var demoOwnerCount int
	if err := db.QueryRow(`SELECT COUNT(*) FROM course_packs WHERE owner_key=? AND id='pack_demo'`, demoInviteID).Scan(&demoOwnerCount); err != nil {
		t.Fatal(err)
	}
	if demoOwnerCount != 1 {
		t.Fatalf("expected demo course_pack row preserved without deletion/reassignment, got count=%d", demoOwnerCount)
	}

	// Demo invite cannot create new installations and existing demo token is rejected.
	demoInstallResp := httptest.NewRecorder()
	handler.ServeHTTP(demoInstallResp, httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewBufferString(`{"invite_code":"EARLY-ACCESS-001","platform":"android","app_version":"0.3.0"}`)))
	if demoInstallResp.Code != http.StatusBadRequest {
		t.Fatalf("expected existing DB demo install rejected with 400, got %d body=%s", demoInstallResp.Code, demoInstallResp.Body.String())
	}

	demoUseReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	demoUseReq.Header.Set("Authorization", "Bearer "+demoToken)
	demoUseResp := httptest.NewRecorder()
	handler.ServeHTTP(demoUseResp, demoUseReq)
	if demoUseResp.Code != http.StatusUnauthorized {
		t.Fatalf("expected old demo installation token rejected with 401, got %d body=%s", demoUseResp.Code, demoUseResp.Body.String())
	}

	// Existing personal hash installation remains usable and sees its data under stable owner_key.
	personalReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	personalReq.Header.Set("Authorization", "Bearer "+personalToken)
	personalResp := httptest.NewRecorder()
	handler.ServeHTTP(personalResp, personalReq)
	if personalResp.Code != http.StatusOK || !bytes.Contains(personalResp.Body.Bytes(), []byte("个人课程包")) {
		t.Fatalf("expected existing personal installation preserved, got %d body=%s", personalResp.Code, personalResp.Body.String())
	}

	// Previously configured non-demo install remains usable and retains ID stability on new activations.
	prodReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	prodReq.Header.Set("Authorization", "Bearer "+configuredToken)
	prodResp := httptest.NewRecorder()
	handler.ServeHTTP(prodResp, prodReq)
	if prodResp.Code != http.StatusOK || !bytes.Contains(prodResp.Body.Bytes(), []byte("正式课程包")) {
		t.Fatalf("expected configured non-demo install preserved, got %d body=%s", prodResp.Code, prodResp.Body.String())
	}
	configuredToken2 := installWithCode(t, handler, "PROD-CONFIGURED-KEY")
	prodReq2 := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	prodReq2.Header.Set("Authorization", "Bearer "+configuredToken2)
	prodResp2 := httptest.NewRecorder()
	handler.ServeHTTP(prodResp2, prodReq2)
	if prodResp2.Code != http.StatusOK || !bytes.Contains(prodResp2.Body.Bytes(), []byte("正式课程包")) {
		t.Fatalf("expected new install on configured key to share stable owner_key, got %d body=%s", prodResp2.Code, prodResp2.Body.String())
	}

	// Re-enabling exact dev opt-in restores demo access to its preserved data without migration loss.
	t.Setenv("APP_ENV", "development")
	t.Setenv("ALLOW_DEMO_INVITE", "true")
	demoOptInReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	demoOptInReq.Header.Set("Authorization", "Bearer "+demoToken)
	demoOptInResp := httptest.NewRecorder()
	handler.ServeHTTP(demoOptInResp, demoOptInReq)
	if demoOptInResp.Code != http.StatusOK || !bytes.Contains(demoOptInResp.Body.Bytes(), []byte("演示课程包")) {
		t.Fatalf("expected demo token to access preserved pack when ALLOW_DEMO_INVITE=true, got %d body=%s", demoOptInResp.Code, demoOptInResp.Body.String())
	}
}

func TestAuthRequiresStrictBearerHeaderRejectsQueryTokenAndRevocations(t *testing.T) {
	s, handler := testServer(t)
	token := installForTest(t, handler)

	// Query token must be rejected on regular HTTP endpoints.
	queryReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs?token="+token, nil)
	queryResp := httptest.NewRecorder()
	handler.ServeHTTP(queryResp, queryReq)
	if queryResp.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for HTTP query token, got %d body=%s", queryResp.Code, queryResp.Body.String())
	}

	// Query token must also be rejected on live voice WebSocket endpoint.
	apiServer := httptest.NewServer(handler)
	defer apiServer.Close()
	wsQueryURL := "ws" + strings.TrimPrefix(apiServer.URL, "http") + "/v1/coach/transcribe/live?token=" + token
	_, wsResp, wsErr := websocket.DefaultDialer.Dial(wsQueryURL, nil)
	if wsErr == nil || wsResp == nil || wsResp.StatusCode != http.StatusUnauthorized {
		status := 0
		if wsResp != nil {
			status = wsResp.StatusCode
		}
		t.Fatalf("expected 401 rejecting live WS query token, got status=%d err=%v", status, wsErr)
	}

	// Malformed Authorization headers must be rejected.
	malformed := []struct {
		name    string
		headers []string
	}{
		{"raw token without Bearer", []string{token}},
		{"basic scheme", []string{"Basic " + token}},
		{"bearer without token", []string{"Bearer"}},
		{"bearer with spaces only", []string{"Bearer   "}},
		{"bearer with extra segment", []string{"Bearer " + token + " extra"}},
		{"bearer tab separator", []string{"Bearer\t" + token}},
		{"duplicate authorization headers", []string{"Bearer " + token, "Bearer " + token}},
	}
	for _, tc := range malformed {
		t.Run(tc.name, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
			for _, h := range tc.headers {
				req.Header.Add("Authorization", h)
			}
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, req)
			if resp.Code != http.StatusUnauthorized {
				t.Fatalf("expected 401 for %s, got %d body=%s", tc.name, resp.Code, resp.Body.String())
			}
		})
	}

	// Revoked installation must be rejected.
	revokedInstToken := installForTest(t, handler)
	if _, err := s.db.Exec(`UPDATE installations SET status='revoked' WHERE token_hash=?`, tokenHash(revokedInstToken)); err != nil {
		t.Fatal(err)
	}
	revokedInstReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	revokedInstReq.Header.Set("Authorization", "Bearer "+revokedInstToken)
	revokedInstResp := httptest.NewRecorder()
	handler.ServeHTTP(revokedInstResp, revokedInstReq)
	if revokedInstResp.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for revoked installation, got %d body=%s", revokedInstResp.Code, revokedInstResp.Body.String())
	}

	// Orphaned installation without invite_code_id must be rejected.
	orphanToken := "orphan-token-without-invite-1234567890"
	now := time.Now().UnixMilli()
	if _, err := s.db.Exec(
		`INSERT INTO installations(id, token_hash, invite_code_id, status, app_platform, app_version, created_at_ms, last_seen_at_ms)
		 VALUES(?,?,NULL,'active','android','0.3.0',?,?)`,
		"ins_orphan", tokenHash(orphanToken), now, now,
	); err != nil {
		t.Fatal(err)
	}
	orphanReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	orphanReq.Header.Set("Authorization", "Bearer "+orphanToken)
	orphanResp := httptest.NewRecorder()
	handler.ServeHTTP(orphanResp, orphanReq)
	if orphanResp.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 for orphaned installation, got %d body=%s", orphanResp.Code, orphanResp.Body.String())
	}

	// Revoking the invite must immediately reject existing active installations on HTTP and WS.
	if _, err := s.db.Exec(`UPDATE invite_codes SET revoked_at_ms=? WHERE code_hash=?`, now, tokenHash(testInviteCode)); err != nil {
		t.Fatal(err)
	}
	revokedInviteReq := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	revokedInviteReq.Header.Set("Authorization", "Bearer "+token)
	revokedInviteResp := httptest.NewRecorder()
	handler.ServeHTTP(revokedInviteResp, revokedInviteReq)
	if revokedInviteResp.Code != http.StatusUnauthorized {
		t.Fatalf("expected 401 after invite revoked, got %d body=%s", revokedInviteResp.Code, revokedInviteResp.Body.String())
	}
	wsHeaderURL := "ws" + strings.TrimPrefix(apiServer.URL, "http") + "/v1/coach/transcribe/live"
	_, wsRevokedResp, wsRevokedErr := websocket.DefaultDialer.Dial(wsHeaderURL, http.Header{"Authorization": []string{"Bearer " + token}})
	if wsRevokedErr == nil || wsRevokedResp == nil || wsRevokedResp.StatusCode != http.StatusUnauthorized {
		status := 0
		if wsRevokedResp != nil {
			status = wsRevokedResp.StatusCode
		}
		t.Fatalf("expected 401 on live WS after invite revoked, got status=%d err=%v", status, wsRevokedErr)
	}
}

func TestCORSPreflightAllowsHealthAIConsentHeader(t *testing.T) {
	_, handler := testServer(t)
	for _, path := range []string{"/v1/coach/plans", "/v1/coach/greeting"} {
		t.Run(path, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodOptions, path, nil)
			req.Header.Set("Origin", "https://web.fitrelay.test")
			req.Header.Set("Access-Control-Request-Method", http.MethodPost)
			req.Header.Set("Access-Control-Request-Headers", "Authorization, Content-Type, "+healthAIConsentHeader)
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, req)

			if resp.Code != http.StatusNoContent {
				t.Fatalf("preflight status=%d want=%d", resp.Code, http.StatusNoContent)
			}
			allowHeaders := resp.Header().Get("Access-Control-Allow-Headers")
			allowed := make(map[string]bool)
			for _, part := range strings.Split(allowHeaders, ",") {
				allowed[strings.ToLower(strings.TrimSpace(part))] = true
			}
			for _, want := range []string{"authorization", "content-type", strings.ToLower(healthAIConsentHeader)} {
				if !allowed[want] {
					t.Fatalf("Access-Control-Allow-Headers=%q missing %q", allowHeaders, want)
				}
			}
			if !strings.Contains(allowHeaders, healthAIConsentHeader) {
				t.Fatalf("Access-Control-Allow-Headers=%q does not explicitly include %q", allowHeaders, healthAIConsentHeader)
			}
		})
	}
}
