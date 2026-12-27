package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"image/png"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

const sampleDraft = `{"packs":[{"name":"核心和有氧","exercises":[{"name":"平板支撑","muscle":"核心","kind":"hold","sets":2,"duration_seconds":45,"load_kg":-1,"rest_seconds":30},{"name":"跑步","muscle":"有氧","kind":"cardio","sets":1,"duration_seconds":900}]}]}`

func importRequest(h http.Handler, token, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/v1/course-packs/preview", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func TestCoursePreviewTextIsNotSaved(t *testing.T) {
	s, h := testServer(t)
	token := installForTest(t, h)
	stub, client := deepSeekStub(t, sampleDraft, func(req chatCompletionRequest, _ *http.Request) {
		if req.Messages[0].Content != importPrompt || !strings.Contains(req.Messages[1].Content, "平板支撑") {
			t.Error("expected extraction and original text")
		}
	})
	defer stub.Close()
	s.ai = client
	r := importRequest(h, token, `{"text":"平板支撑 2×45秒 休息30秒 跑步15分钟"}`)
	if r.Code != 200 || !strings.Contains(r.Body.String(), `"duration_seconds":45`) || !strings.Contains(r.Header().Get("Cache-Control"), "no-store") {
		t.Fatalf("preview: %d %s", r.Code, r.Body)
	}
	var count int
	if err := s.db.QueryRow("SELECT COUNT(*) FROM course_packs").Scan(&count); err != nil || count != 0 {
		t.Fatalf("preview changed stored packs: %d %v", count, err)
	}
}

func TestCoursePreviewUsesVisionWithoutPersistingOrEchoingPhotos(t *testing.T) {
	s, h := testServer(t)
	token := installForTest(t, h)
	var buf bytes.Buffer
	if err := png.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 8, 8))); err != nil {
		t.Fatal(err)
	}
	raw := base64.StdEncoding.EncodeToString(buf.Bytes())
	photo := importPhoto{Data: raw, MimeType: "image/png"}
	sBody, _ := json.Marshal(courseSource{Text: "仅供识别", Images: []importPhoto{photo, photo}})
	stub, client := geminiStub(t, "completed", sampleDraft, func(req geminiInteractionRequest, _ *http.Request) {
		if req.Store || req.SystemInstruction != importPrompt || req.ResponseFormat == nil || req.ResponseFormat.Schema["properties"] == nil {
			t.Error("expected non-stored structured extraction")
		}
		parts, ok := req.Input.([]any)
		if !ok || len(parts) != 3 {
			t.Errorf("expected text + both images")
			return
		}
		for _, v := range parts[1:] {
			part := v.(map[string]any)
			if part["type"] != "image" || part["mime_type"] != "image/png" || part["data"] != raw {
				t.Error("wrong multimodal part")
			}
		}
	})
	defer stub.Close()
	s.courseVision = client
	r := importRequest(h, token, string(sBody))
	if r.Code != 200 || strings.Contains(r.Body.String(), raw) || strings.Contains(r.Body.String(), "仅供识别") {
		t.Fatalf("bad response %d %s", r.Code, r.Body)
	}
	s.courseVision = nil
	if r = importRequest(h, token, string(sBody)); r.Code != 503 {
		t.Errorf("expected no vision fallback, got %d", r.Code)
	}
}

func TestCoursePreviewValidatesSourceAndProviderOutput(t *testing.T) {
	s, h := testServer(t)
	token := installForTest(t, h)
	if got := importRequest(h, "", `{"text":"x"}`).Code; got != 401 {
		t.Fatalf("unauthenticated result %d", got)
	}
	cases := []struct {
		body string
		code int
	}{
		{`{}`, 422}, {`{"images":[{"data":"not-an-image","mime_type":"image/jpeg"}]}`, 422},
		{`{"text":"x","owner_key":"ignored"}`, 400}, {`{"text":"x"}{}`, 400},
		{`{"text":"` + strings.Repeat("练", 6001) + `"}`, 422},
		{`{"text":"` + strings.Repeat("a", 6<<20) + `"}`, 413},
		{`{"text":"训练日"}`, 503},
	}
	for _, tc := range cases {
		if got := importRequest(h, token, tc.body).Code; got != tc.code {
			t.Errorf("expected %d, got %d", tc.code, got)
		}
	}
	for _, tc := range []struct {
		out  string
		want int
	}{
		{`{"packs":[]}`, 422},
		{strings.Replace(sampleDraft, `"sets":2`, `"sets":-2`, 1), 502},
		{strings.Replace(sampleDraft, "45", "9999999", 1), 502},
		{"invalid-json-with-PRIVATE_DATA", 502},
	} {
		stub, client := deepSeekStub(t, tc.out, nil)
		s.ai = client
		rec := importRequest(h, token, `{"text":"测试课程"}`)
		stub.Close()
		if rec.Code != tc.want || strings.Contains(rec.Body.String(), "PRIVATE_DATA") {
			t.Fatalf("unexpected response %d %s", rec.Code, rec.Body)
		}
	}
}

func TestImportClientRespectsPreviewDeadlineOnly(t *testing.T) {
	base := &http.Client{Timeout: 12 * time.Second, Transport: http.DefaultTransport}
	preview := clientForOperation(base, importOperation)
	if preview.Timeout != 45*time.Second || base.Timeout != 12*time.Second || preview.Transport != base.Transport ||
		clientForOperation(base, "plan") != base {
		t.Fatal("import changed the shared chat client")
	}
}

func TestCourseVisionSeparatesTextCredentials(t *testing.T) {
	t.Setenv("GOOGLE_API_KEY", "")
	t.Setenv("GEMINI_API_KEY", "")
	t.Setenv("LLM_API_KEY", "demo-text-only")
	ai := &deepSeekClient{}
	if newImportVisionClient(ai) != nil {
		t.Fatal("reused unrelated provider credentials")
	}
	t.Setenv("GEMINI_API_KEY", "demo-camera")
	client, ok := newImportVisionClient(ai).(*geminiClient)
	if !ok || client.apiKey != "demo-camera" || newImportVisionClient(client) != client {
		t.Fatal("wrong vision client")
	}
}

func TestCoursePhotoBoundary(t *testing.T) {
	ctx := context.Background()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 28, 28)), nil); err != nil {
		t.Fatal(err)
	}
	sample := append(buf.Bytes(), []byte("synthetic metadata")...)
	part := importPhoto{Data: base64.StdEncoding.EncodeToString(sample), MimeType: "image/jpeg"}
	parts := []importPhoto{part, part, part, part}
	src := courseSource{Images: parts}
	if !prepareImportSource(ctx, &src) {
		t.Fatal("four valid images rejected")
	}
	for _, img := range src.Images {
		clean, err := base64.StdEncoding.DecodeString(img.Data)
		if err != nil || bytes.Contains(clean, []byte("synthetic metadata")) {
			t.Fatal("unexpected file payload forwarded")
		}
	}
	if prepareImportSource(ctx, &courseSource{Images: append(parts, part)}) {
		t.Fatal("five images accepted")
	}
	oversized := part
	oversized.Data = base64.StdEncoding.EncodeToString(append(sample, make([]byte, 1<<20)...))
	if prepareImportSource(ctx, &courseSource{Images: []importPhoto{oversized, oversized, oversized, oversized}}) {
		t.Fatal("raw size check missed extra bytes")
	}
	if _, _, ok := prepareImportPhoto(ctx, buf.Bytes()[:buf.Len()-6], "image/jpeg", 1<<20); ok {
		t.Fatal("accepted truncated image")
	}
	buf.Reset()
	if err := jpeg.Encode(&buf, image.NewGray(image.Rect(0, 0, 3000, 2800)), nil); err != nil {
		t.Fatal(err)
	}
	if _, _, ok := prepareImportPhoto(ctx, buf.Bytes(), "image/jpeg", 1<<20); ok {
		t.Fatal("accepted > 8 MP")
	}
}

func TestCourseDenseImageBatch(t *testing.T) {
	// A detailed image already compressed by the mobile encoder can exceed
	// the request budget if the server always re-encodes at higher quality.
	pixels := image.NewGray(image.Rect(0, 0, 1080, 1680))
	state := uint32(202612)
	for i := range pixels.Pix {
		state = state*1664525 + 1013904223
		pixels.Pix[i] = uint8(state >> 24)
	}
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, pixels, &jpeg.Options{Quality: 68}); err != nil {
		t.Fatal(err)
	}
	t.Logf("raw size per photo %d", buf.Len())
	if buf.Len() > 1<<20 || buf.Len() < 800<<10 {
		t.Fatal("unexpected test image size")
	}
	part := importPhoto{Data: base64.StdEncoding.EncodeToString(buf.Bytes()), MimeType: "image/jpeg"}
	src := courseSource{Images: []importPhoto{part, part, part, part}}
	if !prepareImportSource(context.Background(), &src) {
		t.Fatal("rejected four valid compressed photos")
	}
	total := 0
	for _, p := range src.Images {
		clean, err := base64.StdEncoding.DecodeString(p.Data)
		if err != nil || p.MimeType != "image/jpeg" {
			t.Fatal("unexpected result")
		}
		cfg, err := jpeg.DecodeConfig(bytes.NewReader(clean))
		if err != nil || cfg.Width != 1080 || cfg.Height != 1680 {
			t.Fatal("lost detail unnecessarily")
		}
		total += len(clean)
	}
	if total > 4<<20 {
		t.Fatal("cleaned batch too large")
	}
}

func TestCoursePhotoCancellation(t *testing.T) {
	var b bytes.Buffer
	if err := png.Encode(&b, image.NewGray(image.Rect(0, 0, 12, 12))); err != nil {
		t.Fatal(err)
	}
	data, err := json.Marshal(courseSource{Images: []importPhoto{{Data: base64.StdEncoding.EncodeToString(b.Bytes()), MimeType: "image/png"}}})
	if err != nil {
		t.Fatal(err)
	}
	for i := 0; i < cap(courseImageSlots); i++ {
		courseImageSlots <- struct{}{}
		defer func() { <-courseImageSlots }()
	}
	send := func(ctx context.Context) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodPost, "/v1/course-packs/preview", bytes.NewReader(data)).WithContext(ctx)
		rec := httptest.NewRecorder()
		(&server{}).previewCoursePacks(rec, r)
		return rec
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if got := send(ctx); got.Body.Len() != 0 {
		t.Error("unexpected response after caller canceled")
	}
	// Unlike a pre-expired request, an active request has to leave the
	// occupied decoder queue via ctx.Done() when the deadline arrives.
	waiting, endWait := context.WithTimeout(context.Background(), 25*time.Millisecond)
	defer endWait()
	if got := send(waiting); got.Code != http.StatusGatewayTimeout || waiting.Err() != context.DeadlineExceeded ||
		!strings.Contains(got.Body.String(), `"retryable":true`) {
		t.Fatalf("deadline in image queue: %d, %v", got.Code, waiting.Err())
	}
	timeout, stop := context.WithDeadline(context.Background(), time.Now().Add(-time.Second))
	defer stop()
	if got := send(timeout); got.Code != http.StatusGatewayTimeout || !strings.Contains(got.Body.String(), `"retryable":true`) {
		t.Errorf("expected retryable timeout, got %d", got.Code)
	}
}

func TestCoursePNGReencodeFallback(t *testing.T) {
	// The left half is transparent. The right half is dense synthetic ink.
	im := image.NewNRGBA(image.Rect(0, 0, 256, 128))
	state := uint32(31)
	for y := 0; y < 128; y++ {
		for x := 128; x < 256; x++ {
			i := im.PixOffset(x, y)
			state = state*1664525 + 1013904223
			im.Pix[i], im.Pix[i+1], im.Pix[i+2], im.Pix[i+3] = byte(state>>24), byte(state>>16), byte(state>>8), 255
		}
	}
	var input bytes.Buffer
	if err := png.Encode(&input, im); err != nil {
		t.Fatal(err)
	}
	const budget = 16 << 10
	if input.Len() <= budget {
		t.Fatal("test PNG is too small")
	}
	photo, n, ok := prepareImportPhoto(context.Background(), input.Bytes(), "image/png", budget)
	if !ok || photo.MimeType != "image/jpeg" || n > budget {
		t.Fatal("missing bounded JPEG fallback")
	}
	b, err := base64.StdEncoding.DecodeString(photo.Data)
	if err != nil || len(b) != n {
		t.Fatal("wrong photo size")
	}
	result, err := jpeg.Decode(bytes.NewReader(b))
	if err != nil {
		t.Fatal("wrong MIME type")
	}
	if r, g, b, _ := result.At(32, 32).RGBA(); r < 63000 || g < 63000 || b < 63000 {
		t.Fatal("transparent background darkened")
	}
}

func TestCourseImportSavedNotesAndRestOnSecondDevice(t *testing.T) {
	_, h := testServer(t)
	first := installWithCode(t, h, testInviteCode)
	second := installWithCode(t, h, testInviteCode)
	body := `{"name":"教练课","exercises":[
        {"exercise_slug":"dumbbell_bench_press","cue_is_course_note":true,"cue":"每只 12.5kg","rest_seconds":0},
        {"exercise_slug":"leg_press","rest_seconds":360}
    ]}`
	save := httptest.NewRequest(http.MethodPut, "/v1/course-packs/coach", strings.NewReader(body))
	save.Header.Set("Authorization", "Bearer "+first)
	saved := httptest.NewRecorder()
	h.ServeHTTP(saved, save)
	if saved.Code != http.StatusOK {
		t.Fatalf("save course: %d", saved.Code)
	}
	load := httptest.NewRequest(http.MethodGet, "/v1/course-packs", nil)
	load.Header.Set("Authorization", "Bearer "+second)
	res := httptest.NewRecorder()
	h.ServeHTTP(res, load)
	var got struct {
		Packs []coursePackPayload `json:"course_packs"`
	}
	if res.Code != http.StatusOK || json.Unmarshal(res.Body.Bytes(), &got) != nil || len(got.Packs) != 1 {
		t.Fatalf("read course: %d", res.Code)
	}
	moves := got.Packs[0].Exercises
	if len(moves) != 2 || moves[0]["cue_is_course_note"] != true || moves[0]["cue"] != "每只 12.5kg" ||
		moves[0]["rest_seconds"] != float64(0) || moves[1]["rest_seconds"] != float64(360) {
		t.Fatalf("saved details changed: %+v", moves)
	}
}
