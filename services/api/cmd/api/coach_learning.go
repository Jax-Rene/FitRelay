package main

import (
	"fmt"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"unicode/utf8"
)

// Keep short-lived adjustments out of future sessions even when the model is
// unavailable. The app uses the same categories for offline conversations.
var (
	recallRequest      = regexp.MustCompile(`记得|记忆|忘了|(?:规律|训练习惯|训练洞察|最近.*练得|训练情况).*(?:\?|？|吗|怎么样|如何|哪些)`)
	memoryOptOut       = regexp.MustCompile(`别记|不要记|不用记|不要保存|别保存|不许记|不想让你记|不要存|别存|不要记录|不记入|忘掉|忘记|密码|手机号|身份证|验证码|访问密钥`)
	temporaryContext   = regexp.MustCompile(`今天|今晚|今早|这会儿|这阵子|最近几天|这次|这一次|明天|昨天|临时|暂时|这周|本周|这几天|刚才|这两天|下次|现在有|刚刚|要是|假如|如果|朋友|同事|家人|室友`)
	memoryQuestion     = regexp.MustCompile(`[？?]|吗\s*$|怎么办|是不是|能不能|要不要|建议我`)
	memorySentences    = regexp.MustCompile(`[。！!；;\n]`)
	memoryClauses      = regexp.MustCompile(`[，,]`)
	rememberPrefix     = regexp.MustCompile(`^(?:请|请你)?(?:帮我记住|帮我记一下|帮我记|记住|记一下|记下来|别忘了)[：:,，\s]*`)
	habitWords         = regexp.MustCompile(`平时|通常|习惯|一般|常常|经常|固定|每[周天次晚早]|一周|一星期|每星期|工作日|周末|长期|以后|今后|改为|改成|一直|从现在起`)
	movementWords      = regexp.MustCompile(`练|健身|运动|锻炼|举铁|跑步|跑|有氧|力量|瑜伽|普拉提|游泳|骑车|器械|哑铃|杠铃|深蹲|硬拉|卧推|引体|拉伸|跳绳|分钟|组间|腿举|划船|推胸|下拉|俯卧撑|平板支撑|单车|腹|背|核心|胸|臀|肩|腿`)
	preferenceWords    = regexp.MustCompile(`喜欢|偏好|偏爱|讨厌|更爱|不爱|不做|不练|不跑|别排|不想练|不想做|优先安排`)
	shortAvoidance     = regexp.MustCompile(`不想|别排`)
	communicationWords = regexp.MustCompile(`语气|鼓励我|提醒我|对我说|回复|回答|说话|讲解|叫我`)
	bodyConstraint     = regexp.MustCompile(`(?:膝盖|膝|腰|右肩|左肩|肩膀|肩|手腕|脚踝|脖子|颈|背|胳膊|肘).*(?:疼|紧|痛|酸|伤|不适|热身|保护|不舒服)`)
	recovered          = regexp.MustCompile(`不疼|不痛|没有不适|没受伤|不再`)
	habitFrequency     = regexp.MustCompile(`(?:每周|一周|一星期|每星期).*?[一二三四五六七两1-7]\s*(?:次|天|回)`)
	bareFrequency      = regexp.MustCompile(`^(?:我)?(?:平时|一般|通常|固定|以后|今后|现在|从现在起|改为|改成|改到|改回)*(?:每周|一周|一星期|每星期)[一二三四五六七两1-7](?:次|天|回)(?:吧|了)?$`)
	routineTarget      = regexp.MustCompile(`跑步|游泳|骑车|单车|力量|有氧|瑜伽|普拉提|拉伸|跳绳|深蹲|硬拉|卧推|引体|腿举|划船|推胸|下拉|俯卧撑|平板支撑|练[腿胸背肩臀腹]|核心`)
	oneOffDuration     = regexp.MustCompile(`(?:今天|这次|今晚).*(?:只剩|只有|只能练|就剩|只够)`)
	habitDuration      = regexp.MustCompile(`[0-9一二三四五六七八九十半两]+\s*(?:分钟|小时)`)
	portionDuration    = regexp.MustCompile(`组间|休息|热身|有氧|跑步|拉伸`)
	coachingLength     = regexp.MustCompile(`简短|简洁|少说|详细|短点|啰嗦`)
	trainingTime       = regexp.MustCompile(`上午|早上|早晨|晨练|中午|午休|下午|傍晚|晚间|晚上|下班后|早练|夜练`)
	trainingPlace      = regexp.MustCompile(`家里|在家|居家|健身房|户外|公司|健身室`)
	preferenceObject   = regexp.MustCompile(`(?:喜欢|偏好|偏爱|讨厌|更爱|不爱)(?:做|练)?([^，。！？、,!?]{2,15})$`)
	memorySignal       = regexp.MustCompile(`我会|只有|平常|固定|没法|受伤|需要|从不|总是|受不了|每星期|希望|更想|不适合|改到|改回|只能|不能|尽量|别给我|不再|想要`)
	negativeLike       = regexp.MustCompile(`讨厌|不喜欢|不爱|不再喜欢|不太喜欢|不希望|避免`)
	frequencyValue     = regexp.MustCompile(`([一二三四五六七两1-7])(?:次|天|回)`)
	digits             = strings.NewReplacer("一", "1", "二", "2", "两", "2", "三", "3", "四", "4", "五", "5", "六", "6", "七", "7")
	correctionPrefix   = regexp.MustCompile(`^(?:我)?(?:以后|今后|现在|从现在起)?(?:改为|改成|改到|改回)`)
)

func summarizedTraining(ctx map[string]any) string {
	values, _ := ctx["training_insights"].([]any)
	var sentences []string
	for _, raw := range values {
		s, ok := raw.(string)
		if ok && strings.HasPrefix(s, "最近 ") && utf8.RuneCountInString(s) <= 80 {
			sentences = append(sentences, s)
		}
		if len(sentences) == 3 {
			break
		}
	}
	if len(sentences) == 0 {
		return ""
	}
	return "从训练记录看，" + strings.Join(sentences, "")
}

func memoryTopic(content string) string {
	t := normalizeMemoryKey(content)
	scope := "/all"
	if strings.Contains(t, "周末") {
		scope = "/weekend"
	} else if strings.Contains(t, "工作日") {
		scope = "/weekday"
	}
	// A running schedule, for example, is independent of total weekly workouts.
	if target := routineTarget.FindString(t); target != "" {
		scope += "/" + target
	}
	switch {
	case habitFrequency.MatchString(t):
		return "frequency" + scope
	case habitDuration.MatchString(t) && !portionDuration.MatchString(t):
		return "duration" + scope
	case strings.Contains(t, "叫我"):
		return "name"
	case communicationWords.MatchString(t) && coachingLength.MatchString(t):
		return "length"
	case strings.Contains(t, "语气"):
		return "tone"
	case trainingTime.MatchString(t) && movementWords.MatchString(t):
		return "time" + scope
	case trainingPlace.MatchString(t) && movementWords.MatchString(t):
		return "place" + scope
	}
	if match := preferenceObject.FindStringSubmatch(t); match != nil {
		return "like" + scope + "/" + match[1]
	}
	return ""
}

func durableClauses(message string) []string {
	if memoryOptOut.MatchString(message) {
		return nil
	}
	var clauses []string
	for _, sentence := range memorySentences.Split(message, -1) {
		if memoryQuestion.MatchString(sentence) {
			continue
		}
		for _, raw := range memoryClauses.Split(sentence, -1) {
			c := strings.TrimSpace(raw)
			if utf8.RuneCountInString(c) < 3 || temporaryContext.MatchString(c) {
				continue
			}
			if (shortAvoidance.MatchString(c) || temporaryContext.MatchString(sentence)) &&
				!habitWords.MatchString(c) && !rememberPrefix.MatchString(c) {
				continue
			}
			clauses = append(clauses, c)
		}
	}
	return clauses
}

func extractDeterministicMemories(message string) []aiMemoryCandidate {
	var out []aiMemoryCandidate
	for _, raw := range durableClauses(message) {
		explicit := rememberPrefix.MatchString(raw)
		c := strings.TrimSpace(rememberPrefix.ReplaceAllString(raw, ""))
		if utf8.RuneCountInString(c) < 3 {
			continue
		}
		lasting := habitWords.MatchString(c)
		kind := ""
		switch {
		case bodyConstraint.MatchString(c) && !recovered.MatchString(c):
			kind = "constraint"
		case communicationWords.MatchString(c) && (lasting || explicit || preferenceWords.MatchString(c)):
			kind = "communication"
		case preferenceWords.MatchString(c) && (movementWords.MatchString(c) || explicit):
			kind = "preference"
		case lasting && (movementWords.MatchString(c) || bareFrequency.MatchString(normalizeMemoryKey(c))):
			kind = "habit"
			if trainingPlace.MatchString(c) {
				kind = "context"
			}
		case explicit:
			kind = "preference"
		default:
			continue
		}
		c = strings.TrimPrefix(strings.TrimSpace(correctionPrefix.ReplaceAllString(c, "")), "我")
		if strings.HasPrefix(c, "平时每周") {
			c = strings.TrimPrefix(c, "平时")
		}
		if utf8.RuneCountInString(c) < 3 {
			continue
		}
		c, _ = clampRunes(c, 40)
		next := aiMemoryCandidate{MemoryType: kind, Content: c}
		if kind != "constraint" && memoryTopic(c) != "" {
			replaced := false
			for i, m := range out {
				if m.MemoryType != "constraint" && memoryTopic(m.Content) == memoryTopic(c) {
					out[i] = next
					replaced = true
					break
				}
			}
			if replaced {
				continue
			}
		}
		out = append(out, next)
		if len(out) == 3 {
			break
		}
	}
	return out
}

func canReviseChatMemory(m coachMemoryPayload) bool {
	return m.Source == "chat" && m.Status == "confirmed" && m.MemoryType != "constraint"
}

// A model can only refer to the signed-in owner's existing chat memories.
// An explicit correction cannot target a manually edited entry, a limitation
// or a different topic. Without an ID, match only single-valued facts.
func previousChatMemory(c aiMemoryCandidate, existing []coachMemoryPayload) (coachMemoryPayload, bool) {
	var match coachMemoryPayload
	if c.MemoryType == "constraint" {
		return match, c.ReplacesID == ""
	}
	topic := memoryTopic(c.Content)
	for _, m := range existing {
		if m.MemoryType == "constraint" {
			continue
		}
		same := topic != "" && topic == memoryTopic(m.Content)
		if same && !canReviseChatMemory(m) {
			return match, false
		}
		if c.ReplacesID != "" {
			if m.ID != c.ReplacesID {
				continue
			}
			if !canReviseChatMemory(m) || !same {
				return match, false
			}
			match = m
		} else if same && match.ID == "" {
			match = m
		}
	}
	return match, c.ReplacesID == "" || match.ID != ""
}

// Validate the proposed fact against this turn, not the coach's past
// suggestions or contextual training statistics.
func supportedByMessage(c aiMemoryCandidate, clauses []string) bool {
	proposed := normalizeMemoryKey(c.Content)
	topic := memoryTopic(proposed)
	for _, raw := range clauses {
		text := normalizeMemoryKey(raw)
		if !habitWords.MatchString(raw) && !preferenceWords.MatchString(raw) &&
			!rememberPrefix.MatchString(raw) && !bodyConstraint.MatchString(raw) &&
			!communicationWords.MatchString(raw) && !memorySignal.MatchString(raw) {
			continue
		}
		// Constraints affect planning. Keep the user's own words, without
		// letting the model infer an injury from a warm-up preference.
		if c.MemoryType == "constraint" {
			if strings.Contains(text, proposed) && !recovered.MatchString(raw) &&
				(bodyConstraint.MatchString(raw) || rememberPrefix.MatchString(raw) || strings.Contains(raw, "不能")) {
				return true
			}
			continue
		}
		if topic != "" && memoryTopic(text) != topic {
			continue
		}
		if strings.HasPrefix(topic, "time/") && trainingTime.FindString(text) != trainingTime.FindString(proposed) ||
			strings.HasPrefix(topic, "place/") && trainingPlace.FindString(text) != trainingPlace.FindString(proposed) {
			continue
		}
		if strings.HasPrefix(topic, "frequency/") {
			if digits.Replace(frequencyValue.FindString(text)) != digits.Replace(frequencyValue.FindString(proposed)) {
				continue
			}
		}
		if strings.HasPrefix(topic, "duration/") && habitDuration.FindString(text) != habitDuration.FindString(proposed) {
			continue
		}
		if strings.HasPrefix(topic, "like/") && negativeLike.MatchString(raw) != negativeLike.MatchString(proposed) {
			continue
		}
		if topic != "" {
			return true
		}
		// Permit paraphrases with a shared training term, including facts
		// such as equipment availability which have no single-valued key.
		runes := []rune(proposed)
		for i := 1; i < len(runes); i++ {
			pair := string(runes[i-1 : i+1])
			if pair != "训练" && pair != "喜欢" && pair != "每次" && pair != "健身" && strings.Contains(text, pair) {
				return true
			}
		}
	}
	return false
}

func (s *server) applyChatMemories(r *http.Request, ownerKey, message string, existing []coachMemoryPayload, candidates []aiMemoryCandidate, seen map[string]bool, now int64) []coachMemoryPayload {
	changes := make([]coachMemoryPayload, 0, 3)
	clauses := durableClauses(message)
	if len(clauses) == 0 || recallRequest.MatchString(message) && !strings.Contains(message, "别忘了") {
		return changes
	}
	// When the provider misses an explicit habit, retain the same reliable
	// extraction used by the offline coach. Never import unsupported guesses.
	trusted := make([]aiMemoryCandidate, 0, len(candidates))
	for _, candidate := range candidates {
		if supportedByMessage(candidate, clauses) {
			trusted = append(trusted, candidate)
		}
	}
	// A model may return just one of two clearly stated facts. Only fill in
	// distinct, well-defined topics, never restate a paraphrase as another fact.
	fallback := extractDeterministicMemories(message)
	if len(trusted) == 0 {
		trusted = fallback
	} else {
		for _, c := range fallback {
			if topic := memoryTopic(c.Content); topic != "" && c.MemoryType != "constraint" {
				covered := slices.ContainsFunc(trusted, func(t aiMemoryCandidate) bool {
					return memoryTopic(t.Content) == topic || supportedByMessage(t, []string{c.Content})
				})
				if !covered {
					trusted = append(trusted, c)
				}
			}
		}
	}
	written := map[string]bool{}
	for _, c := range trusted {
		content, _ := clampRunes(strings.TrimSpace(c.Content), 48)
		key := normalizeMemoryKey(content)
		if key == "" || seen[key] || temporaryContext.MatchString(content) || memoryOptOut.MatchString(content) {
			continue
		}
		c.Content = content
		c.MemoryType = normalizeMemoryType(c.MemoryType)
		previous, allowed := previousChatMemory(c, existing)
		if !allowed {
			continue
		}
		topic := memoryTopic(content)
		if c.MemoryType == "constraint" {
			topic = ""
		}
		if topic != "" && written[topic] {
			continue
		}
		m := coachMemoryPayload{
			ID: fmt.Sprintf("mem_kimo_%d_%s", now, randomToken(4)), MemoryType: c.MemoryType, Content: content,
			Source: "chat", Confidence: .9, Status: "confirmed", CreatedAtMs: now, UpdatedAtMs: now,
		}
		if previous.ID == "" {
			if isSubstringDuplicate(key, seen) {
				continue
			}
			saved, err := s.upsertOwnerMemory(r, ownerKey, m)
			if err != nil {
				continue
			}
			m = saved
		} else {
			m.ID = previous.ID
			m.CreatedAtMs = previous.CreatedAtMs
			m.UpdatedAtMs = max(now, previous.UpdatedAtMs+1)
			// An edit or deletion during model inference must win.
			result, err := s.db.ExecContext(r.Context(), `UPDATE coach_memories
                SET memory_type=?, content=?, confidence=?, updated_at_ms=?
                WHERE owner_key=? AND id=? AND source='chat' AND status='confirmed'
                AND memory_type=? AND content=? AND updated_at_ms=?`,
				m.MemoryType, m.Content, m.Confidence, m.UpdatedAtMs, ownerKey, m.ID,
				previous.MemoryType, previous.Content, previous.UpdatedAtMs)
			if err != nil {
				continue
			}
			n, err := result.RowsAffected()
			if err != nil || n != 1 {
				continue
			}
		}
		seen[key] = true
		written[topic] = true
		changes = append(changes, m)
		if len(changes) == 3 {
			break
		}
	}
	return changes
}
