package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type learningTurn struct {
	Assistant coachChatMessagePayload `json:"assistant_message"`
	New       []coachMemoryPayload    `json:"new_memories"`
	All       []coachMemoryPayload    `json:"memories"`
	Source    string                  `json:"source"`
}

func chatTurnForTest(t *testing.T, h http.Handler, token, message string, context map[string]any) learningTurn {
	t.Helper()
	body, err := json.Marshal(coachChatRequest{Message: message, Context: context})
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/coach/chat", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("chat %d: %s", rec.Code, rec.Body)
	}
	var turn learningTurn
	if err := json.Unmarshal(rec.Body.Bytes(), &turn); err != nil {
		t.Fatal(err)
	}
	if len(turn.Assistant.ExtractedMemories) != len(turn.New) {
		t.Fatalf("receipt mismatch: %+v", turn)
	}
	return turn
}

func TestCoachUpdatesFrequencyAndRecallsRecordInsights(t *testing.T) {
	_, h := testServer(t)
	token := installForTest(t, h)
	a := chatTurnForTest(t, h, token, "我平时每周练三次，我更喜欢器械推胸", nil)
	if len(a.New) != 2 || a.New[0].Content != "每周练三次" {
		t.Fatalf("first turn: %+v", a)
	}
	b := chatTurnForTest(t, h, token, "以后改成每周练四次", nil)
	if len(b.New) != 1 || len(b.All) != 2 || b.New[0].ID != a.New[0].ID ||
		b.New[0].CreatedAtMs != a.New[0].CreatedAtMs || b.New[0].UpdatedAtMs <= a.New[0].UpdatedAtMs ||
		b.New[0].Content != "每周练四次" {
		t.Fatalf("update %+v", b)
	}
	repeat := chatTurnForTest(t, h, token, "我每周练四次。", nil)
	if len(repeat.New) != 0 || len(repeat.All) != 2 {
		t.Fatal(repeat)
	}
	recall := chatTurnForTest(t, h, token, "你记得我哪些习惯？", map[string]any{
		"training_insights": []string{"最近 8 次训练中，7 次在晚上结束。"},
	})
	if !strings.Contains(recall.Assistant.Content, "每周练四次") || strings.Contains(recall.Assistant.Content, "三次") ||
		!strings.Contains(recall.Assistant.Content, "7 次在晚上") || len(recall.New) > 0 || len(recall.All) != 2 {
		t.Fatal(recall)
	}
	// Similar words with opposite meanings are not substring duplicates.
	first := chatTurnForTest(t, h, token, "我喜欢跑步", nil)
	changed := chatTurnForTest(t, h, token, "我不喜欢跑步", nil)
	if len(first.New) != 1 || len(changed.New) != 1 || first.New[0].ID != changed.New[0].ID {
		t.Fatal(first, changed)
	}
}

func TestCoachAIReceivesScopedEvidenceAndUpdatesSameMemory(t *testing.T) {
	s, h := testServer(t)
	token := installForTest(t, h)
	first := chatTurnForTest(t, h, token, "我每周练三次，右肩热身需要久一点", nil)
	if len(first.New) != 2 {
		t.Fatal(first)
	}
	id := first.New[0].ID
	raw := fmt.Sprintf(`{"reply":"好，改为每周四次。","mood":"ready","new_memories":[{"memory_type":"habit","content":"每周训练 4 次","replaces_id":%q}]}`, id)
	model, client := deepSeekStub(t, raw, func(req chatCompletionRequest, _ *http.Request) {
		content := req.Messages[len(req.Messages)-1].Content
		if !strings.Contains(content, id) || strings.Contains(content, first.New[1].ID) ||
			!strings.Contains(content, "训练中，7 次") || !strings.Contains(content, "每周练三次") {
			t.Errorf("unexpected model context: %s", content)
		}
	})
	defer model.Close()
	s.ai = client
	b := chatTurnForTest(t, h, token, "以后改成每周练四次", map[string]any{
		"training_insights": []string{"最近 8 次训练中，7 次在晚上结束。"},
	})
	if b.Source != "ai" || len(b.All) != 2 || len(b.New) != 1 || b.New[0].ID != id || b.New[0].Content != "每周训练 4 次" {
		t.Fatalf("update via provider: %+v", b)
	}
}

func TestCoachDoesNotLearnQuestionsOtherPeopleOrOneOffs(t *testing.T) {
	s, h := testServer(t)
	token := installForTest(t, h)
	model, client := deepSeekStub(t, `{"reply":"收到。","mood":"wave","new_memories":[{"memory_type":"habit","content":"每次训练 20 分钟"}]}`, nil)
	defer model.Close()
	for _, message := range []string{"今天我只能练20分钟", "朋友每次练20分钟", "每次练20分钟合适吗？", "如果我每次训练20分钟", "不要记住我每次练20分钟", "记住我的密码是1234", "你好呀", "你好，今天我只有20分钟", "我今天累了，不想练腿"} {
		t.Run(message, func(t *testing.T) {
			if got := extractDeterministicMemories(message); len(got) > 0 {
				t.Fatalf("fallback persisted %+v", got)
			}
			s.ai = client
			got := chatTurnForTest(t, h, token, message, nil)
			if len(got.New) != 0 {
				t.Fatalf("model persisted %+v", got.New)
			}
		})
	}
}

func TestCoachOnlyRevisesOwnedChatFactsWithMatchingTopics(t *testing.T) {
	s, _ := testServer(t)
	req := httptest.NewRequest(http.MethodPost, "/", nil)
	old := coachMemoryPayload{ID: "a", MemoryType: "habit", Content: "每周练三次", Source: "chat", Status: "confirmed", CreatedAtMs: 1, UpdatedAtMs: 2}
	candidate := aiMemoryCandidate{MemoryType: "habit", Content: "每周练四次", ReplacesID: "a"}
	for _, test := range []struct{ source, kind, id, content string }{
		{"user", "habit", "a", "每周练三次"}, {"onboarding", "habit", "a", "每周练三次"},
		{"chat", "constraint", "a", "保护膝盖"}, {"chat", "habit", "a", "每次训练 40 分钟"}, {"chat", "habit", "other", "每周练三次"},
	} {
		x := old
		x.ID, x.Source, x.MemoryType, x.Content = test.id, test.source, test.kind, test.content
		if _, ok := previousChatMemory(candidate, []coachMemoryPayload{x}); ok {
			t.Fatalf("invalid replacement: %+v", test)
		}
	}
	for _, owner := range []string{"one", "two"} {
		if _, err := s.upsertOwnerMemory(req, owner, old); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := s.db.Exec(`DELETE FROM coach_memories WHERE owner_key=? AND id=?`, "one", "a"); err != nil {
		t.Fatal(err)
	}
	changes := s.applyChatMemories(req, "one", "以后改成每周练四次", []coachMemoryPayload{old}, []aiMemoryCandidate{candidate}, map[string]bool{}, 100)
	if len(changes) != 0 {
		t.Fatal("deleted memory reappeared")
	}
	other, err := s.loadOwnerMemories(req, "two", 10)
	if err != nil || len(other) != 1 || other[0].Content != old.Content {
		t.Fatal(err, other)
	}
}

func TestCoachScopesWeekendAndWeekdayPreferences(t *testing.T) {
	_, h := testServer(t)
	token := installForTest(t, h)
	a := chatTurnForTest(t, h, token, "工作日每次练30分钟，周末每次练60分钟", nil)
	if len(a.All) != 2 {
		t.Fatal(a)
	}
	b := chatTurnForTest(t, h, token, "周末每次练50分钟", nil)
	if len(b.New) != 1 || b.New[0].ID != a.New[1].ID || len(b.All) != 2 {
		t.Fatal(b)
	}
}

func TestChatMemoriesKeepDistinctSchedulesAndValidateModelValues(t *testing.T) {
	s, h := testServer(t)
	token := installForTest(t, h)
	first := chatTurnForTest(t, h, token, "我每周锻炼三次，我每周跑步两次", nil)
	if len(first.All) != 2 {
		t.Fatal(first)
	}
	change := chatTurnForTest(t, h, token, "改成每周四次", nil)
	if len(change.New) != 1 || change.New[0].ID != first.New[0].ID || len(change.All) != 2 {
		t.Fatal(change)
	}
	for _, tc := range []struct{ message, proposed, kind, want string }{
		{"我每周练三次", "每周训练 5 次", "habit", "每周练三次"},
		{"我一般晚上训练", "习惯早上训练", "habit", "一般晚上训练"},
		{"我通常在家训练", "在健身房训练", "context", "通常在家训练"},
		{"我不喜欢卧推", "喜欢卧推", "preference", "不喜欢卧推"},
		{"右肩热身需要久一点", "右肩有伤", "constraint", "右肩热身需要久一点"},
		{"我今天累了，不想练腿", "不想练腿", "preference", ""},
		{"我今天累了，不想练腿", "不喜欢练腿", "preference", ""},
		{"今天，我不喜欢深蹲", "不喜欢深蹲", "preference", ""},
	} {
		t.Run(tc.message+"/"+tc.proposed, func(t *testing.T) {
			req := httptest.NewRequest(http.MethodPost, "/", nil)
			result := s.applyChatMemories(req, "cases", tc.message, nil, []aiMemoryCandidate{{MemoryType: tc.kind, Content: tc.proposed}}, map[string]bool{}, 1000)
			if tc.want == "" && len(result) > 0 || tc.want != "" && (len(result) != 1 || result[0].Content != tc.want) {
				t.Fatalf("got %+v, want %q", result, tc.want)
			}
		})
	}
}

func TestCoachKeepsExplicitSecondFactOmittedByProvider(t *testing.T) {
	s, _ := testServer(t)
	req := httptest.NewRequest(http.MethodPost, "/", nil)
	result := s.applyChatMemories(req, "two_facts", "我每周练三次，我更喜欢器械推胸", nil,
		[]aiMemoryCandidate{{MemoryType: "habit", Content: "每周训练 3 次"}}, map[string]bool{}, 1000)
	if len(result) != 2 || result[0].Content != "每周训练 3 次" || result[1].Content != "更喜欢器械推胸" {
		t.Fatal(result)
	}
}
