package main

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"image"
	"image/jpeg"
	_ "image/png"
	"io"
	"log"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Only accepted saves enqueue work. Reads, usage counts, renames and sync
// replays of the same movement list must not spend image-generation quota.
type coverGenerator interface {
	generate(context.Context, string) ([]byte, error)
}

type coverJob struct{ owner, pack, signature string }

type courseCoverQueue struct {
	generator coverGenerator
	limiter   installRateLimiter
	mu        sync.Mutex
	jobs      map[coverJob]chan struct{}
	slots     chan struct{}
}

func newCourseCoversFromEnv() *courseCoverQueue {
	provider := strings.ToLower(strings.TrimSpace(env("LLM_PROVIDER", "auto")))
	enabled, err := strconv.ParseBool(strings.TrimSpace(env("COURSE_COVER_ENABLED", "true")))
	if err != nil || !enabled || provider == "none" || provider == "rules" || provider == "local" {
		return nil
	}
	key := strings.TrimSpace(env("GEMINI_API_KEY", env("GOOGLE_API_KEY", "")))
	if key == "" && provider == "gemini" {
		key = strings.TrimSpace(env("LLM_API_KEY", ""))
	}
	if key == "" {
		return nil
	}
	return newCourseCovers(&geminiCoverGenerator{
		key:      key,
		endpoint: strings.TrimRight(env("GEMINI_BASE_URL", "https://generativelanguage.googleapis.com"), "/") + "/v1beta/interactions",
		model:    env("GEMINI_COVER_MODEL", "gemini-3.1-flash-lite-image"),
		client:   &http.Client{Timeout: 55 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }},
	})
}

func newCourseCovers(g coverGenerator) *courseCoverQueue {
	return &courseCoverQueue{generator: g, jobs: make(map[coverJob]chan struct{}), slots: make(chan struct{}, 2)}
}

func coverSignature(exercises []map[string]any) string {
	slugs := make([]string, 0, len(exercises))
	for _, ex := range exercises {
		slug, _ := ex["exercise_slug"].(string)
		slugs = append(slugs, slug)
	}
	data, _ := json.Marshal(slugs)
	return tokenHash(string(data))
}

// Never interpolate user-written titles, exercise names, notes or metadata.
// The image provider sees a small fixed vocabulary of equipment and settings.
func coverSubject(exercises []map[string]any) string {
	subjects := []string{}
	for _, ex := range exercises {
		slug, _ := ex["exercise_slug"].(string)
		var subject string
		switch {
		case ex["block_type"] == "cardio" || strings.Contains(slug, "treadmill") || strings.Contains(slug, "elliptical"):
			subject = "running spikes and a track in motion"
		case strings.Contains(slug, "dumbbell"):
			subject = "heavy black hex dumbbells"
		case strings.Contains(slug, "kettlebell"):
			subject = "a chalked cast iron kettlebell"
		case strings.Contains(slug, "band_"):
			subject = "looped resistance bands"
		case strings.Contains(slug, "cable") || strings.Contains(slug, "pulldown") || strings.Contains(slug, "row"):
			subject = "a cable machine with braided ropes and a chrome pulley"
		case strings.Contains(slug, "bench") || strings.Contains(slug, "chest_press") || strings.Contains(slug, "pec_deck"):
			subject = "a black weight bench and a loaded bench press rack"
		case strings.Contains(slug, "squat") || strings.Contains(slug, "leg_") || strings.Contains(slug, "barbell") || strings.Contains(slug, "deadlift"):
			subject = "a barbell with weight plates on a squat rack"
		case strings.Contains(slug, "pull_up"):
			subject = "a pull-up rig with chalk and hanging rings"
		default:
			subject = "a rolled ribbed exercise mat in a sunlit training studio"
		}
		if len(subjects) == 0 || subjects[0] != subject {
			subjects = append(subjects, subject)
		}
		if len(subjects) == 2 {
			break
		}
	}
	return strings.Join(subjects, " beside ")
}

func (s *server) enqueueCourseCover(owner string, p coursePackPayload) {
	q := s.covers
	if q == nil {
		return
	}
	key := coverJob{owner, p.ID, coverSignature(p.Exercises)}
	q.mu.Lock()
	if q.jobs[key] != nil || len(q.jobs) >= 24 {
		q.mu.Unlock()
		return
	}
	done := make(chan struct{})
	q.jobs[key] = done
	q.mu.Unlock()
	subject := coverSubject(p.Exercises)
	go func() {
		defer func() {
			q.mu.Lock()
			delete(q.jobs, key)
			close(done)
			q.mu.Unlock()
		}()
		ctx, cancel := context.WithTimeout(context.Background(), 90*time.Second)
		defer cancel()
		select {
		case q.slots <- struct{}{}:
			defer func() { <-q.slots }()
		case <-ctx.Done():
			return
		}
		// A queued edit can be obsolete by the time a generation slot opens.
		// Avoid paying for a result we know we would discard.
		var raw string
		err := s.db.QueryRowContext(ctx, `
			SELECT p.exercises_json FROM course_packs p
			WHERE p.owner_key=? AND p.id=? AND NOT EXISTS (
				SELECT 1 FROM course_pack_covers c
				WHERE c.owner_key=p.owner_key AND c.pack_id=p.id AND c.signature=?
			)`, key.owner, key.pack, key.signature).Scan(&raw)
		var current []map[string]any
		if err != nil || json.Unmarshal([]byte(raw), &current) != nil || coverSignature(current) != key.signature {
			return
		}
		if ok, _ := q.limiter.allow(key.owner, envInt("COURSE_COVERS_PER_HOUR", 24)); !ok {
			return
		}
		photo, err := q.generator.generate(ctx, subject)
		if err != nil {
			log.Print("course cover generation unavailable")
			return
		}
		if err = s.commitCover(ctx, key, photo); err != nil {
			log.Print("course cover storage unavailable")
		}
	}()
}

// Re-check ownership and movement identity in the same transaction as the
// write. A slow generation must never revive a deleted or superseded pack.
func (s *server) commitCover(ctx context.Context, key coverJob, photo []byte) error {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var raw string
	err = tx.QueryRowContext(ctx, `SELECT exercises_json FROM course_packs WHERE owner_key=? AND id=?`, key.owner, key.pack).Scan(&raw)
	if errors.Is(err, sql.ErrNoRows) {
		return nil
	}
	if err != nil {
		return err
	}
	var items []map[string]any
	if err = json.Unmarshal([]byte(raw), &items); err != nil {
		return err
	}
	if coverSignature(items) != key.signature {
		return nil
	}
	_, err = tx.ExecContext(ctx, `INSERT INTO course_pack_covers(owner_key,pack_id,signature,photo) VALUES(?,?,?,?)
  ON CONFLICT(owner_key,pack_id) DO UPDATE SET signature=excluded.signature,photo=excluded.photo`, key.owner, key.pack, key.signature, photo)
	if err != nil {
		return err
	}
	return tx.Commit()
}

func (s *server) coursePackCover(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "private, no-store")
	owner, id := ownerKeyFromContext(r), strings.TrimSpace(r.PathValue("id"))
	p, err := s.getCoursePack(r, owner, id)
	if errors.Is(err, sql.ErrNoRows) {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	if err != nil {
		writeError(w, 500, "storage_error", "无法读取课程包。", "", true)
		return
	}
	key := coverJob{owner, id, coverSignature(p.Exercises)}
	if q := s.covers; q != nil {
		q.mu.Lock()
		done := q.jobs[key]
		q.mu.Unlock()
		if done != nil {
			select {
			case <-done:
			case <-r.Context().Done():
				return
			case <-time.After(16 * time.Second):
				w.Header().Set("Retry-After", "2")
				w.WriteHeader(http.StatusAccepted)
				return
			}
		}
	}
	var photo []byte
	err = s.db.QueryRowContext(r.Context(), `SELECT photo FROM course_pack_covers WHERE owner_key=? AND pack_id=? AND signature=?`, owner, id, key.signature).Scan(&photo)
	if errors.Is(err, sql.ErrNoRows) {
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if err != nil {
		writeError(w, 500, "storage_error", "无法读取课程封面。", "", true)
		return
	}
	w.Header().Set("Content-Type", "image/jpeg")
	w.Header().Set("X-Cover-Source", key.signature)
	_, _ = w.Write(photo)
}

type geminiCoverGenerator struct {
	key, endpoint, model string
	client               *http.Client
}

func (g *geminiCoverGenerator) generate(ctx context.Context, subject string) ([]byte, error) {
	payload, err := json.Marshal(map[string]any{
		"model": g.model, "store": false,
		"input":           "Create one square premium monochrome editorial sports photograph of " + subject + ". Dramatic side lighting, tactile detail, rich dark shadows and a single tiny signal orange accent. Tight center composition with a clear silhouette. No people, writing, watermarks, logos, letters or numbers.",
		"response_format": map[string]string{"type": "image", "mime_type": "image/jpeg", "aspect_ratio": "1:1"},
	})
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, g.endpoint, bytes.NewReader(payload))
	if err != nil {
		return nil, err
	}
	req.Header.Set("x-goog-api-key", g.key)
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Api-Revision", "2026-05-20")
	resp, err := g.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("image provider status %d", resp.StatusCode)
	}
	var reply struct {
		Status string
		Steps  []struct {
			Type    string
			Content []struct{ Type, Data string }
		}
	}
	if err = json.NewDecoder(io.LimitReader(resp.Body, 8<<20)).Decode(&reply); err != nil {
		return nil, err
	}
	if reply.Status != "completed" {
		return nil, errors.New("incomplete cover")
	}
	for _, step := range reply.Steps {
		if step.Type != "model_output" {
			continue
		}
		for _, part := range step.Content {
			if part.Type != "image" || part.Data == "" {
				continue
			}
			data, err := base64.StdEncoding.DecodeString(part.Data)
			if err != nil {
				return nil, err
			}
			return normalizeCourseCover(data)
		}
	}
	return nil, errors.New("missing image")
}

// Re-encode a bounded thumbnail without provider metadata. The original
// image never goes in a pack JSON response or the phone's preferences.
func normalizeCourseCover(data []byte) ([]byte, error) {
	info, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || (format != "jpeg" && format != "png") || info.Width < 64 || info.Height < 64 || info.Width > 1600 || info.Height > 1600 {
		return nil, errors.New("invalid cover")
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, err
	}
	var buf bytes.Buffer
	if err = jpeg.Encode(&buf, img, &jpeg.Options{Quality: 80}); err != nil {
		return nil, err
	}
	if buf.Len() > 1<<20 {
		return nil, errors.New("cover too large")
	}
	return buf.Bytes(), nil
}
