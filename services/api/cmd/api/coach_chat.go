package main

import (
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"
)

type coachMemoryPayload struct {
	ID          string  `json:"id"`
	MemoryType  string  `json:"memory_type"`
	Content     string  `json:"content"`
	Source      string  `json:"source"`
	Confidence  float64 `json:"confidence"`
	Status      string  `json:"status"`
	CreatedAtMs int64   `json:"created_at_ms"`
	UpdatedAtMs int64   `json:"updated_at_ms"`
}

type coachChatMessagePayload struct {
	ID                string               `json:"id"`
	Role              string               `json:"role"`
	Content           string               `json:"content"`
	Mood              string               `json:"mood,omitempty"`
	ExtractedMemories []coachMemoryPayload `json:"extracted_memories,omitempty"`
	CreatedAtMs       int64                `json:"created_at_ms"`
}

type aiMemoryCandidate struct {
	MemoryType string `json:"memory_type"`
	Content    string `json:"content"`
	ReplacesID string `json:"replaces_id,omitempty"`
}

type aiChatReply struct {
	Reply       string              `json:"reply"`
	Mood        string              `json:"mood"`
	NewMemories []aiMemoryCandidate `json:"new_memories"`
}

type coachChatRequest struct {
	RequestID       string               `json:"request_id"`
	Message         string               `json:"message"`
	ClientMessageID string               `json:"client_message_id,omitempty"`
	Context         map[string]any       `json:"context,omitempty"`
	ClientMemories  []coachMemoryPayload `json:"client_memories,omitempty"`
}

func normalizeCoachMood(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "wave", "night", "cheer", "rest", "ready", "proud":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		return "wave"
	}
}

func normalizeMemoryType(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "preference", "constraint", "habit", "context", "communication":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		return "preference"
	}
}

func normalizeMemoryKey(content string) string {
	s := strings.ToLower(strings.TrimSpace(content))
	replacer := strings.NewReplacer(
		" ", "", "\t", "", "\n", "",
		"，", "", "。", "", "！", "", "？", "", "、", "", "；", "", "：", "",
		",", "", ".", "", "!", "", "?", "", ";", "", ":", "",
	)
	return replacer.Replace(s)
}

func (s *server) loadOwnerMemories(r *http.Request, ownerKey string, limit int) ([]coachMemoryPayload, error) {
	if limit <= 0 {
		limit = 60
	}
	rows, err := s.db.QueryContext(
		r.Context(),
		`SELECT id, memory_type, content, source, confidence, status, created_at_ms, updated_at_ms
		 FROM coach_memories
		 WHERE owner_key=?
		 ORDER BY updated_at_ms DESC, created_at_ms DESC
		 LIMIT ?`,
		ownerKey, limit,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	memories := make([]coachMemoryPayload, 0)
	for rows.Next() {
		var m coachMemoryPayload
		if err := rows.Scan(
			&m.ID,
			&m.MemoryType,
			&m.Content,
			&m.Source,
			&m.Confidence,
			&m.Status,
			&m.CreatedAtMs,
			&m.UpdatedAtMs,
		); err != nil {
			return nil, err
		}
		memories = append(memories, m)
	}
	return memories, rows.Err()
}

func (s *server) loadOwnerChatMessages(r *http.Request, ownerKey string, limit int) ([]coachChatMessagePayload, error) {
	if limit <= 0 {
		limit = 60
	}
	if limit > 200 {
		limit = 200
	}
	rows, err := s.db.QueryContext(
		r.Context(),
		`SELECT id, role, content, mood, extracted_memories_json, created_at_ms
		 FROM (
		   SELECT id, role, content, mood, extracted_memories_json, created_at_ms
		   FROM coach_chat_messages
		   WHERE owner_key=?
		   ORDER BY created_at_ms DESC, id DESC
		   LIMIT ?
		 )
		 ORDER BY created_at_ms ASC, id ASC`,
		ownerKey, limit,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	messages := make([]coachChatMessagePayload, 0)
	for rows.Next() {
		var msg coachChatMessagePayload
		var extractedJSON string
		if err := rows.Scan(
			&msg.ID,
			&msg.Role,
			&msg.Content,
			&msg.Mood,
			&extractedJSON,
			&msg.CreatedAtMs,
		); err != nil {
			return nil, err
		}
		if strings.TrimSpace(extractedJSON) != "" && extractedJSON != "[]" {
			var extracted []coachMemoryPayload
			if err := json.Unmarshal([]byte(extractedJSON), &extracted); err == nil && len(extracted) > 0 {
				msg.ExtractedMemories = extracted
			}
		}
		messages = append(messages, msg)
	}
	return messages, rows.Err()
}

func (s *server) upsertOwnerMemory(r *http.Request, ownerKey string, m coachMemoryPayload) (coachMemoryPayload, error) {
	now := time.Now().UnixMilli()
	id := strings.TrimSpace(m.ID)
	if id == "" {
		id = "mem_" + randomToken(10)
	}
	content, _ := clampRunes(strings.TrimSpace(m.Content), 120)
	memType := normalizeMemoryType(m.MemoryType)
	source := strings.TrimSpace(m.Source)
	if source == "" {
		source = "chat"
	}
	confidence := m.Confidence
	if confidence <= 0 || confidence > 1 {
		confidence = 0.9
	}
	status := strings.TrimSpace(m.Status)
	if status == "" {
		status = "confirmed"
	}
	createdAt := m.CreatedAtMs
	if createdAt <= 0 {
		createdAt = now
	}
	updatedAt := m.UpdatedAtMs
	if updatedAt <= 0 {
		updatedAt = now
	}
	_, err := s.db.ExecContext(
		r.Context(),
		`INSERT INTO coach_memories(owner_key, id, memory_type, content, source, confidence, status, created_at_ms, updated_at_ms)
		 VALUES(?,?,?,?,?,?,?,?,?)
		 ON CONFLICT(owner_key, id) DO UPDATE SET
		   memory_type=excluded.memory_type,
		   content=excluded.content,
		   source=excluded.source,
		   confidence=excluded.confidence,
		   status=excluded.status,
		   updated_at_ms=excluded.updated_at_ms`,
		ownerKey, id, memType, content, source, confidence, status, createdAt, updatedAt,
	)
	if err != nil {
		return coachMemoryPayload{}, err
	}
	return coachMemoryPayload{
		ID:          id,
		MemoryType:  memType,
		Content:     content,
		Source:      source,
		Confidence:  confidence,
		Status:      status,
		CreatedAtMs: createdAt,
		UpdatedAtMs: updatedAt,
	}, nil
}

func (s *server) insertChatMessage(r *http.Request, ownerKey string, msg coachChatMessagePayload) error {
	extractedJSON := "[]"
	if len(msg.ExtractedMemories) > 0 {
		if b, err := json.Marshal(msg.ExtractedMemories); err == nil {
			extractedJSON = string(b)
		}
	}
	_, err := s.db.ExecContext(
		r.Context(),
		`INSERT INTO coach_chat_messages(owner_key, id, role, content, mood, extracted_memories_json, created_at_ms)
		 VALUES(?,?,?,?,?,?,?)
		 ON CONFLICT(owner_key, id) DO UPDATE SET
		   content=excluded.content,
		   mood=excluded.mood,
		   extracted_memories_json=excluded.extracted_memories_json`,
		ownerKey, msg.ID, msg.Role, msg.Content, msg.Mood, extractedJSON, msg.CreatedAtMs,
	)
	return err
}

func (s *server) getCoachChat(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	limit := 60
	if raw := strings.TrimSpace(r.URL.Query().Get("limit")); raw != "" {
		if parsed, err := strconv.Atoi(raw); err == nil && parsed > 0 {
			limit = parsed
		}
	}
	messages, err := s.loadOwnerChatMessages(r, ownerKey, limit)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取 Kimo 对话记录。", "", true)
		return
	}
	memories, err := s.loadOwnerMemories(r, ownerKey, 100)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取 Kimo 记忆。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"messages": messages,
		"memories": memories,
	})
}

func (s *server) clearCoachChat(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	if _, err := s.db.ExecContext(
		r.Context(),
		`DELETE FROM coach_chat_messages WHERE owner_key=?`,
		ownerKey,
	); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法清空对话记录。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"cleared": true})
}

func (s *server) listCoachMemories(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	memories, err := s.loadOwnerMemories(r, ownerKey, 100)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取 Kimo 记忆。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"memories": memories})
}

func (s *server) upsertCoachMemory(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" || len(id) > 80 {
		writeError(w, http.StatusBadRequest, "invalid_memory", "记忆 ID 无效。", "", false)
		return
	}
	var req coachMemoryPayload
	if !decodeJSON(w, r, &req) {
		return
	}
	content := strings.TrimSpace(req.Content)
	n := utf8.RuneCountInString(content)
	if n == 0 || n > 120 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_memory", "记忆内容需在 1 到 120 个字之间。", "", false)
		return
	}
	req.ID = id
	saved, err := s.upsertOwnerMemory(r, ownerKey, req)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法保存记忆。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"memory": saved})
}

func (s *server) deleteCoachMemory(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" || len(id) > 80 {
		writeError(w, http.StatusBadRequest, "invalid_memory", "记忆 ID 无效。", "", false)
		return
	}
	if _, err := s.db.ExecContext(
		r.Context(),
		`DELETE FROM coach_memories WHERE owner_key=? AND id=?`,
		ownerKey, id,
	); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法删除记忆。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"deleted": true, "id": id})
}

func (s *server) postCoachChat(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	var req coachChatRequest
	if !decodeJSON(w, r, &req) {
		return
	}
	message := strings.TrimSpace(req.Message)
	n := utf8.RuneCountInString(message)
	if n == 0 || n > 1000 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_message", "请输入 1 到 1000 个字的消息。", req.RequestID, false)
		return
	}

	existingMemories, err := s.loadOwnerMemories(r, ownerKey, 100)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取 Kimo 记忆。", req.RequestID, true)
		return
	}

	seenKeys := make(map[string]bool, len(existingMemories))
	seenIDs := make(map[string]bool, len(existingMemories))
	for _, m := range existingMemories {
		seenKeys[normalizeMemoryKey(m.Content)] = true
		seenIDs[m.ID] = true
	}

	// Bootstrap any local client memories not yet present on the server.
	for _, cm := range req.ClientMemories {
		content := strings.TrimSpace(cm.Content)
		if content == "" || utf8.RuneCountInString(content) > 120 {
			continue
		}
		key := normalizeMemoryKey(content)
		if key == "" || seenKeys[key] || (cm.ID != "" && seenIDs[cm.ID]) {
			continue
		}
		if saved, err := s.upsertOwnerMemory(r, ownerKey, cm); err == nil {
			existingMemories = append(existingMemories, saved)
			seenKeys[key] = true
			seenIDs[saved.ID] = true
		}
	}

	recentHistory, err := s.loadOwnerChatMessages(r, ownerKey, 16)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取历史对话。", req.RequestID, true)
		return
	}

	historyInput := make([]map[string]string, 0, len(recentHistory))
	for _, h := range recentHistory {
		historyInput = append(historyInput, map[string]string{
			"role":    h.Role,
			"content": h.Content,
		})
	}
	memoryInput := make([]map[string]string, 0, len(existingMemories))
	for i, m := range existingMemories {
		if i >= 30 {
			break
		}
		if m.Status != "" && m.Status != "confirmed" {
			continue
		}
		entry := map[string]string{"memory_type": m.MemoryType, "content": m.Content}
		if canReviseChatMemory(m) {
			entry["id"] = m.ID
		}
		memoryInput = append(memoryInput, entry)
	}

	var aiResp aiChatReply
	source := "deterministic_fallback"
	usedAI := false
	if s.ai != nil {
		started := time.Now()
		aiInput := map[string]any{
			"operation":      "coach_chat",
			"user_message":   message,
			"known_memories": memoryInput,
			"recent_history": historyInput,
			"context":        req.Context,
		}
		if err := s.ai.completeJSON(r.Context(), "coach_chat", aiInput, &aiResp); err != nil {
			log.Printf("kimo chat ai failed request_id=%s reason=%v", req.RequestID, err)
			if req.RequestID != "" {
				s.recordAIRun(r, req.RequestID, "coach_chat", "fallback", time.Since(started))
			}
		} else {
			reply, _ := clampRunes(strings.TrimSpace(aiResp.Reply), 400)
			if reply != "" {
				aiResp.Reply = reply
				aiResp.Mood = normalizeCoachMood(aiResp.Mood)
				usedAI = true
				source = "ai"
				if req.RequestID != "" {
					s.recordAIRun(r, req.RequestID, "coach_chat", "succeeded", time.Since(started))
				}
			}
		}
	}

	if !usedAI {
		aiResp = deterministicKimoChatReply(message, existingMemories, recentHistory, req.Context)
	}

	now := time.Now().UnixMilli()
	savedNewMemories := s.applyChatMemories(r, ownerKey, message, existingMemories, aiResp.NewMemories, seenKeys, now)
	if !usedAI && len(aiResp.NewMemories) > 0 {
		// Describe only the entries actually saved, including partial updates.
		var contents []string
		updated := false
		for _, m := range savedNewMemories {
			contents = append(contents, m.Content)
			updated = updated || m.UpdatedAtMs > m.CreatedAtMs
		}
		summary := strings.Join(contents, "、")
		switch {
		case len(contents) == 0:
			aiResp.Reply = "收到。已保存的记忆保持不变，你可以在「教练记忆」里查看或修改。"
		case updated:
			aiResp.Reply = fmt.Sprintf("好，以后按「%s」来。之前的记录已经更新了。", summary)
		default:
			aiResp.Reply = fmt.Sprintf("记下了，「%s」。安排训练时我会参考。", summary)
		}
	}

	userMsgID := strings.TrimSpace(req.ClientMessageID)
	if userMsgID == "" || len(userMsgID) > 80 {
		userMsgID = fmt.Sprintf("msg_u_%d_%s", now, randomToken(4))
	}
	userMsg := coachChatMessagePayload{
		ID:          userMsgID,
		Role:        "user",
		Content:     message,
		CreatedAtMs: now,
	}
	assistantMsg := coachChatMessagePayload{
		ID:                fmt.Sprintf("msg_a_%d_%s", now+1, randomToken(4)),
		Role:              "assistant",
		Content:           aiResp.Reply,
		Mood:              normalizeCoachMood(aiResp.Mood),
		ExtractedMemories: savedNewMemories,
		CreatedAtMs:       now + 1,
	}

	if err := s.insertChatMessage(r, ownerKey, userMsg); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法保存用户消息。", req.RequestID, true)
		return
	}
	if err := s.insertChatMessage(r, ownerKey, assistantMsg); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法保存 Kimo 回复。", req.RequestID, true)
		return
	}

	allMemories, err := s.loadOwnerMemories(r, ownerKey, 100)
	if err != nil {
		allMemories = append(savedNewMemories, existingMemories...)
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"request_id":        req.RequestID,
		"user_message":      userMsg,
		"assistant_message": assistantMsg,
		"new_memories":      savedNewMemories,
		"memories":          allMemories,
		"source":            source,
	})
}

func isSubstringDuplicate(key string, seen map[string]bool) bool {
	if utf8.RuneCountInString(key) < 4 {
		return false
	}
	for existing := range seen {
		if utf8.RuneCountInString(existing) < 4 {
			continue
		}
		if existing == key || strings.Contains(existing, key) || strings.Contains(key, existing) {
			return true
		}
	}
	return false
}

func deterministicKimoChatReply(
	message string,
	knownMemories []coachMemoryPayload,
	_ []coachChatMessagePayload,
	ctx map[string]any,
) aiChatReply {
	lower := strings.TrimSpace(message)
	if recallRequest.MatchString(lower) && !strings.Contains(lower, "别忘了") {
		insights := summarizedTraining(ctx)
		if len(knownMemories) == 0 && insights != "" {
			return aiChatReply{Reply: insights, Mood: "proud"}
		}
		if len(knownMemories) == 0 {
			return aiChatReply{
				Reply: "我目前还没有存下你的专属记忆呢～你可以直接告诉我喜欢的动作、不喜欢什么，或者哪儿需要多热身，Kimo 立刻帮你记好！",
				Mood:  "wave",
			}
		}
		items := make([]string, 0, 5)
		for i, m := range knownMemories {
			if i >= 5 {
				break
			}
			items = append(items, m.Content)
		}
		return aiChatReply{
			Reply: fmt.Sprintf("当然记得！你告诉过我，%s。%s", strings.Join(items, "、"), insights),
			Mood:  "proud",
		}
	}

	candidates := extractDeterministicMemories(message)
	if len(candidates) > 0 {
		mood := "cheer"
		if bodyConstraint.MatchString(lower) {
			mood = "rest"
		}
		return aiChatReply{
			Reply:       "收到。",
			Mood:        mood,
			NewMemories: candidates,
		}
	}

	if duration := habitDuration.FindString(lower); duration != "" && oneOffDuration.MatchString(lower) && !memoryQuestion.MatchString(lower) {
		return aiChatReply{
			Reply: fmt.Sprintf("了解，这次时间只有 %s。我会保留你平时的训练习惯。", duration),
			Mood:  "ready",
		}
	}
	switch {
	case strings.Contains(lower, "累") || strings.Contains(lower, "困") || strings.Contains(lower, "不想动"):
		return aiChatReply{
			Reply: "累的时候别硬扛啦～咱们可以减掉 1 组或者做个 20 分钟轻快版，活动开了就赚到；实在困就早点睡，恢复也是训练的一部分。",
			Mood:  "rest",
		}
	case strings.Contains(lower, "热身"):
		return aiChatReply{
			Reply: "简单高效的 3 分钟热身：先做 1 分钟肩/髋绕环，再拿空杆或很轻的重量做 1 组 12 次慢速找感觉，身体暖起来再加重量最稳！",
			Mood:  "ready",
		}
	case strings.Contains(lower, "晚安") || strings.Contains(lower, "睡觉"):
		return aiChatReply{
			Reply: "晚安呀～好好睡一觉让肌肉长一长，明天醒来精神满满再找 Kimo 玩。",
			Mood:  "night",
		}
	case strings.Contains(lower, "你好") || strings.Contains(lower, "嗨") || strings.Contains(lower, "哈喽") || strings.Contains(lower, "kimo") || strings.Contains(lower, "Kimo"):
		return aiChatReply{
			Reply: "嗨！Kimo 在这里～想聊今天怎么练、哪个动作想换，还是想让我帮你记住什么习惯，尽管跟我说。",
			Mood:  "wave",
		}
	default:
		if len(knownMemories) > 0 {
			return aiChatReply{
				Reply: fmt.Sprintf("收到啦！Kimo 在听着呢（我还记得「%s」）。你可以直接告诉我今天状态、时间或者想练哪个部位，我帮你出出主意。", knownMemories[0].Content),
				Mood:  "wave",
			}
		}
		return aiChatReply{
			Reply: "收到啦！Kimo 在听着呢。想聊今天的训练节奏、动作替换，或者告诉我你的偏好让我记住，随时开口就好。",
			Mood:  "wave",
		}
	}
}
