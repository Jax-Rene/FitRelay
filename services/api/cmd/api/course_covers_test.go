package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func coverRequest(t *testing.T, h http.Handler, token, method, id, body string, status int) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, "/v1/course-packs/"+id, strings.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	res := httptest.NewRecorder()
	h.ServeHTTP(res, req)
	if res.Code != status {
		t.Fatalf("%s %s: got %d, want %d", method, id, res.Code, status)
	}
	return res
}

func TestCoverSaveProducesPrivateReusablePhoto(t *testing.T) {
	s, h := testServer(t)
	s.db.SetMaxOpenConns(1)
	token := installForTest(t, h)
	seedInviteForTest(t, s.db, "OTHER-OWNER")
	other := installWithCode(t, h, "OTHER-OWNER")
	var fixture bytes.Buffer
	if err := png.Encode(&fixture, image.NewRGBA(image.Rect(0, 0, 144, 144))); err != nil {
		t.Fatal(err)
	}
	var calls atomic.Int32
	provider := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		raw, err := io.ReadAll(r.Body)
		if err != nil || r.Method != "POST" || r.URL.Path != "/v1beta/interactions" ||
			r.Header.Get("x-goog-api-key") != "fixture" || r.Header.Get("Api-Revision") != "2026-05-20" {
			t.Errorf("incorrect request")
		}
		var in struct {
			Model, Input string
			Store        *bool
			Format       map[string]string `json:"response_format"`
		}
		if json.Unmarshal(raw, &in) != nil || in.Store == nil || *in.Store || in.Model != "fixture-image" ||
			in.Format["type"] != "image" || !strings.Contains(in.Input, "dumbbells") || strings.Contains(string(raw), "PRIVATE") {
			t.Errorf("incorrect or non-private photo prompt")
		}
		_, _ = io.WriteString(w, `{"status":"completed","steps":[{"type":"model_output","content":[{"type":"image","data":"`+base64.StdEncoding.EncodeToString(fixture.Bytes())+`"}]}]}`)
	}))
	defer provider.Close()
	t.Setenv("LLM_PROVIDER", "gemini")
	t.Setenv("GEMINI_API_KEY", "fixture")
	t.Setenv("GEMINI_COVER_MODEL", "fixture-image")
	t.Setenv("GEMINI_BASE_URL", provider.URL)
	t.Setenv("COURSE_COVER_ENABLED", "true")
	s.covers = newCourseCoversFromEnv()
	const pack = `{"name":"PRIVATE","exercises":[{"name":"PRIVATE","exercise_slug":"dumbbell_press","cue":"PRIVATE","sets":3}]}`
	coverRequest(t, h, "", "GET", "course/cover", "", 401)
	coverRequest(t, h, token, "PUT", "course", pack, 200)
	got := coverRequest(t, h, token, "GET", "course/cover", "", 200)
	if got.Header().Get("Content-Type") != "image/jpeg" || got.Header().Get("X-Cover-Source") != tokenHash(`["dumbbell_press"]`) || got.Header().Get("Cache-Control") != "private, no-store" {
		t.Fatal("incorrect image header")
	}
	if _, err := jpeg.Decode(got.Body); err != nil {
		t.Fatal(err)
	}
	coverRequest(t, h, other, "GET", "course/cover", "", 404)
	coverRequest(t, h, token, "PATCH", "course", `{"name":"NEW","record_use":true}`, 200)
	coverRequest(t, h, token, "PUT", "course", strings.Replace(pack, `"sets":3`, `"sets":4`, 1), 200)
	coverRequest(t, h, token, "GET", "course/cover", "", 200)
	if n := calls.Load(); n != 1 {
		t.Fatalf("got %d generations for one movement list", n)
	}
	coverRequest(t, h, token, "DELETE", "course", "", 200)
	coverRequest(t, h, token, "GET", "course/cover", "", 404)
	var count int
	if err := s.db.QueryRow("SELECT COUNT(*) FROM course_pack_covers").Scan(&count); err != nil || count != 0 {
		t.Fatalf("orphan after delete: %d, %v", count, err)
	}
}

type fixtureCover func(context.Context, string) ([]byte, error)

func (f fixtureCover) generate(ctx context.Context, subject string) ([]byte, error) {
	return f(ctx, subject)
}

func TestLateCoverCannotReviveDeletedOrChangedCourse(t *testing.T) {
	for _, action := range []string{"edit", "delete"} {
		t.Run(action, func(t *testing.T) {
			s, h := testServer(t)
			s.db.SetMaxOpenConns(1)
			token := installForTest(t, h)
			started, release := make(chan struct{}, 2), make(chan struct{})
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			var calls atomic.Int32
			s.covers = newCourseCovers(fixtureCover(func(_ context.Context, subject string) ([]byte, error) {
				calls.Add(1)
				if strings.Contains(subject, "dumbbells") {
					started <- struct{}{}
					select {
					case <-release:
					case <-ctx.Done():
						return nil, ctx.Err()
					}
					return []byte("old"), nil
				}
				return []byte("new"), nil
			}))
			const pack = `{"name":"A","exercises":[{"exercise_slug":"ex_dumbbell_press"}]}`
			coverRequest(t, h, token, "PUT", "abc", pack, 200)
			select {
			case <-started:
			case <-ctx.Done():
				t.Fatal("no generation")
			}
			// A replay while the first request is still running must share the job.
			coverRequest(t, h, token, "PUT", "abc", pack, 200)
			s.covers.mu.Lock()
			var prior chan struct{}
			for _, done := range s.covers.jobs {
				prior = done
			}
			s.covers.mu.Unlock()
			if action == "edit" {
				coverRequest(t, h, token, "PUT", "abc", strings.Replace(pack, "dumbbell", "kettlebell", 1), 200)
				coverRequest(t, h, token, "GET", "abc/cover", "", 200)
			} else {
				coverRequest(t, h, token, "DELETE", "abc", "", 200)
			}
			close(release)
			select {
			case <-prior:
			case <-ctx.Done():
				t.Fatal("slow request did not finish")
			}
			if action == "edit" {
				got := coverRequest(t, h, token, "GET", "abc/cover", "", 200)
				if got.Body.String() != "new" || calls.Load() != 2 {
					t.Fatal("stale or duplicate photo")
				}
			} else {
				var n int
				if err := s.db.QueryRow("SELECT COUNT(*) FROM course_pack_covers").Scan(&n); err != nil || n != 0 || calls.Load() != 1 {
					t.Fatal("late photo revived deleted course")
				}
			}
		})
	}
}

func TestMissingCoverDoesNotBlockWorkout(t *testing.T) {
	s, h := testServer(t)
	s.db.SetMaxOpenConns(1)
	token := installForTest(t, h)
	const pack = `{"name":"A","exercises":[{"exercise_slug":"ex_squat"}]}`
	coverRequest(t, h, token, "PUT", "abc", pack, 200)
	coverRequest(t, h, token, "GET", "abc/cover", "", 204)
	t.Setenv("COURSE_COVERS_PER_HOUR", "1")
	var calls atomic.Int32
	s.covers = newCourseCovers(fixtureCover(func(context.Context, string) ([]byte, error) { calls.Add(1); return nil, io.ErrUnexpectedEOF }))
	for _, id := range []string{"abc", "def"} {
		coverRequest(t, h, token, "PUT", id, pack, 200)
		coverRequest(t, h, token, "GET", id+"/cover", "", 204)
	}
	if calls.Load() != 1 {
		t.Fatal("quota not enforced")
	}
	if _, err := normalizeCourseCover([]byte("bad data")); err == nil {
		t.Fatal("invalid photo accepted")
	}
	t.Setenv("GEMINI_API_KEY", "fixture")
	t.Setenv("LLM_PROVIDER", "rules")
	if newCourseCoversFromEnv() != nil {
		t.Fatal("rules provider called image model")
	}
	t.Setenv("LLM_PROVIDER", "gemini")
	t.Setenv("COURSE_COVER_ENABLED", "false")
	if newCourseCoversFromEnv() != nil {
		t.Fatal("cover switch ignored")
	}
}
