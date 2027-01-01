package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net/http"
	"os"
	"os/signal"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	_ "modernc.org/sqlite"
)

type server struct {
	db             *sql.DB
	ai             aiClient
	courseVision   aiClient
	covers         *courseCoverQueue
	transcriber    audioTranscriber
	installLimiter installRateLimiter
}

type exerciseCapabilityInput struct {
	ExerciseSlug         string  `json:"exercise_slug"`
	LastLoadKG           float64 `json:"last_load_kg"`
	LastReps             int     `json:"last_reps"`
	LastSets             int     `json:"last_sets,omitempty"`
	PreferredSets        int     `json:"preferred_sets,omitempty"`
	PreferredRestSeconds int     `json:"preferred_rest_seconds,omitempty"`
	TypicalEffort        string  `json:"typical_effort"`
	Confidence           float64 `json:"confidence"`
	Source               string  `json:"source,omitempty"`
}

type planRequest struct {
	RequestID string         `json:"request_id"`
	Locale    string         `json:"locale"`
	Timezone  string         `json:"timezone"`
	Profile   map[string]any `json:"profile"`
	Checkin   struct {
		RawText              string           `json:"raw_text"`
		TrainingStyle        string           `json:"training_style,omitempty"`
		AvailableMinutes     int              `json:"available_minutes"`
		EnergyLevel          int              `json:"energy_level"`
		DaysSinceLastWorkout *int             `json:"days_since_last_workout,omitempty"`
		Pain                 []map[string]any `json:"pain"`
		WantedFocus          []string         `json:"wanted_focus"`
		AvoidedFocus         []string         `json:"avoided_focus"`
	} `json:"checkin"`
	MuscleStates             []map[string]any          `json:"muscle_states"`
	ExerciseCapabilities     []exerciseCapabilityInput `json:"exercise_capabilities"`
	HealthContext            map[string]any            `json:"health_context,omitempty"`
	FrequentExerciseSlugs    []string                  `json:"frequent_exercise_slugs,omitempty"`
	DislikedExerciseSlugs    []string                  `json:"disliked_exercise_slugs,omitempty"`
	PreferredSetsPerExercise int                       `json:"preferred_sets_per_exercise,omitempty"`
	PreferredRepsPerSet      int                       `json:"preferred_reps_per_set,omitempty"`
	AvailableExerciseSlugs   []string                  `json:"available_exercise_slugs"`
}

type adjustRequest struct {
	RequestID        string         `json:"request_id"`
	CurrentPlan      map[string]any `json:"current_plan"`
	CompletedItemIDs []string       `json:"completed_item_ids"`
	Adjustment       struct {
		Type             string `json:"type"`
		RemainingMinutes int    `json:"remaining_minutes"`
		TargetItemID     string `json:"target_item_id"`
		AvoidArea        string `json:"avoid_area"`
		RawText          string `json:"raw_text"`
	} `json:"adjustment"`
	ExerciseCapabilities     []exerciseCapabilityInput `json:"exercise_capabilities,omitempty"`
	FrequentExerciseSlugs    []string                  `json:"frequent_exercise_slugs,omitempty"`
	DislikedExerciseSlugs    []string                  `json:"disliked_exercise_slugs,omitempty"`
	PreferredSetsPerExercise int                       `json:"preferred_sets_per_exercise,omitempty"`
	PreferredRepsPerSet      int                       `json:"preferred_reps_per_set,omitempty"`
	AvailableExerciseSlugs   []string                  `json:"available_exercise_slugs"`
}

type summaryRequest struct {
	RequestID string `json:"request_id"`
	Session   struct {
		ActualDurationSeconds int                `json:"actual_duration_seconds"`
		CompletedSets         int                `json:"completed_sets"`
		SkippedItems          int                `json:"skipped_items"`
		CardioMinutes         int                `json:"cardio_minutes"`
		MuscleCoverage        map[string]float64 `json:"muscle_coverage"`
		Notes                 []string           `json:"notes"`
		MoodTag               string             `json:"mood_tag,omitempty"`
		SelfNote              string             `json:"self_note,omitempty"`
		PlanTitle             string             `json:"plan_title,omitempty"`
	} `json:"session"`
	ComparableHistory []struct {
		Fact string `json:"fact"`
	} `json:"comparable_history"`
}

type greetingRequest struct {
	RequestID            string         `json:"request_id"`
	LocalHour            int            `json:"local_hour"`
	Weekday              string         `json:"weekday,omitempty"`
	HasTodayWorkout      bool           `json:"has_today_workout"`
	DaysSinceLastWorkout *int           `json:"days_since_last_workout,omitempty"`
	Weather              string         `json:"weather,omitempty"`
	HealthContext        map[string]any `json:"health_context,omitempty"`
	LastWorkout          *struct {
		Title         string  `json:"title,omitempty"`
		CompletedSets int     `json:"completed_sets,omitempty"`
		MoodTag       string  `json:"mood_tag,omitempty"`
		SelfNote      string  `json:"self_note,omitempty"`
		TopExercise   string  `json:"top_exercise,omitempty"`
		TopLoadKG     float64 `json:"top_load_kg,omitempty"`
	} `json:"last_workout,omitempty"`
}

type apiError struct {
	Error struct {
		Code      string `json:"code"`
		Message   string `json:"message"`
		RequestID string `json:"request_id,omitempty"`
		Retryable bool   `json:"retryable"`
	} `json:"error"`
}

func main() {
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
		url := "http://127.0.0.1:8080/healthz"
		if len(os.Args) > 3 && os.Args[2] == "--url" {
			url = os.Args[3]
		}
		response, err := http.Get(url)
		if err != nil || response.StatusCode != http.StatusOK {
			os.Exit(1)
		}
		return
	}
	databasePath := env("DATABASE_PATH", "./data/app.db")
	if err := os.MkdirAll(dir(databasePath), 0o755); err != nil {
		log.Fatal(err)
	}
	db, err := sql.Open("sqlite", databasePath)
	if err != nil {
		log.Fatal(err)
	}
	defer db.Close()
	if err := migrate(db); err != nil {
		log.Fatal(err)
	}

	s := &server{db: db, ai: newAIClientFromEnv(), transcriber: newGeminiTranscriberFromEnv()}
	s.courseVision = newImportVisionClient(s.ai)
	s.covers = newCourseCoversFromEnv()
	if s.ai != nil {
		log.Printf("suilian api ai provider=%s model=%s", s.ai.providerName(), s.ai.modelName())
	} else {
		log.Printf("suilian api ai provider=rules (deterministic fallback only)")
	}
	if s.transcriber != nil {
		log.Printf("suilian api voice provider=%s model=%s", s.transcriber.providerName(), s.transcriber.modelName())
	} else {
		log.Printf("suilian api voice disabled (GEMINI_API_KEY not configured)")
	}
	httpServer := &http.Server{Addr: env("HTTP_ADDR", ":8080"), Handler: s.routes(), ReadHeaderTimeout: 5 * time.Second}
	go func() {
		log.Printf("suilian api listening on %s", httpServer.Addr)
		if err := httpServer.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Fatal(err)
		}
	}()
	stop := make(chan os.Signal, 1)
	signal.Notify(stop, syscall.SIGINT, syscall.SIGTERM)
	<-stop
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	_ = httpServer.Shutdown(ctx)
}

func (s *server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", s.health)
	mux.HandleFunc("GET /demo", s.demoStatus)
	mux.HandleFunc("GET /v1/app/version", s.appVersion)
	mux.HandleFunc("GET /v1/app/download", s.appDownload)
	mux.HandleFunc("POST /v1/installations", s.install)
	mux.HandleFunc("POST /v1/coach/plans", s.withAuth(s.plan))
	mux.HandleFunc("POST /v1/coach/adjustments", s.withAuth(s.adjust))
	mux.HandleFunc("POST /v1/coach/summaries", s.withAuth(s.summary))
	mux.HandleFunc("POST /v1/coach/greeting", s.withAuth(s.coachGreeting))
	mux.HandleFunc("GET /v1/coach/chat", s.withAuth(s.getCoachChat))
	mux.HandleFunc("POST /v1/coach/chat", s.withAuth(s.postCoachChat))
	mux.HandleFunc("DELETE /v1/coach/chat", s.withAuth(s.clearCoachChat))
	mux.HandleFunc("GET /v1/coach/memories", s.withAuth(s.listCoachMemories))
	mux.HandleFunc("PUT /v1/coach/memories/{id}", s.withAuth(s.upsertCoachMemory))
	mux.HandleFunc("DELETE /v1/coach/memories/{id}", s.withAuth(s.deleteCoachMemory))
	mux.HandleFunc("POST /v1/coach/transcribe", s.withAuth(s.transcribe))
	mux.HandleFunc("GET /v1/coach/transcribe/live", s.liveTranscribe)
	mux.HandleFunc("POST /v1/course-packs/preview", s.withAuth(s.previewCoursePacks))
	mux.HandleFunc("GET /v1/course-packs", s.withAuth(s.listCoursePacks))
	mux.HandleFunc("GET /v1/course-packs/{id}/cover", s.withAuth(s.coursePackCover))
	mux.HandleFunc("PUT /v1/course-packs/{id}", s.withAuth(s.upsertCoursePack))
	mux.HandleFunc("PATCH /v1/course-packs/{id}", s.withAuth(s.patchCoursePack))
	mux.HandleFunc("DELETE /v1/course-packs/{id}", s.withAuth(s.deleteCoursePack))
	mux.HandleFunc("GET /v1/exercise-presets", s.withAuth(s.listExercisePresets))
	mux.HandleFunc("PUT /v1/exercise-presets/{slug}", s.withAuth(s.upsertExercisePreset))
	mux.HandleFunc("DELETE /v1/exercise-presets/{slug}", s.withAuth(s.deleteExercisePreset))
	return cors(mux)
}

func (s *server) health(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
}

type appReleaseArtifact struct {
	VersionCode  int    `json:"version_code"`
	APKSizeBytes int64  `json:"apk_size_bytes"`
	APKSHA256    string `json:"apk_sha256,omitempty"`
	DownloadURL  string `json:"download_url"`
}

type appReleaseArtifacts struct {
	ArmeabiV7a *appReleaseArtifact `json:"armeabi-v7a,omitempty"`
	X8664      *appReleaseArtifact `json:"x86_64,omitempty"`
}

type appReleaseManifest struct {
	VersionCode  int                  `json:"version_code"`
	VersionName  string               `json:"version_name"`
	Commit       string               `json:"commit,omitempty"`
	PublishedAt  string               `json:"published_at,omitempty"`
	ReleaseNotes string               `json:"release_notes"`
	APKSizeBytes int64                `json:"apk_size_bytes"`
	APKSHA256    string               `json:"apk_sha256,omitempty"`
	DownloadURL  string               `json:"download_url"`
	FallbackURL  string               `json:"fallback_url"`
	Artifacts    *appReleaseArtifacts `json:"artifacts,omitempty"`
}

func defaultAppAPKPath() string {
	return env("APP_APK_PATH", dir(env("DATABASE_PATH", "./data/app.db"))+"/FitRelay-latest.apk")
}

func loadAppManifest() appReleaseManifest {
	fallbackRelease := "https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-latest.apk"
	manifest := appReleaseManifest{
		VersionCode:  1,
		VersionName:  "1.0.0",
		ReleaseNotes: "日常体验优化与问题修复。",
		DownloadURL:  fallbackRelease,
		FallbackURL:  fallbackRelease,
	}
	candidates := []string{
		env("APP_RELEASE_MANIFEST_PATH", "/app/release-manifest.json"),
		"./release-manifest.json",
	}
	for _, path := range candidates {
		data, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		if json.Unmarshal(data, &manifest) == nil {
			break
		}
	}
	if codeStr := strings.TrimSpace(os.Getenv("LATEST_ANDROID_VERSION_CODE")); codeStr != "" {
		if code, err := strconv.Atoi(codeStr); err == nil && code > 0 {
			manifest.VersionCode = code
		}
	}
	if name := strings.TrimSpace(os.Getenv("LATEST_ANDROID_VERSION_NAME")); name != "" {
		manifest.VersionName = name
	}
	if dl := strings.TrimSpace(os.Getenv("LATEST_ANDROID_APK_URL")); dl != "" {
		manifest.DownloadURL = dl
	}
	if notes := strings.TrimSpace(os.Getenv("LATEST_ANDROID_NOTES")); notes != "" {
		manifest.ReleaseNotes = notes
	}
	if manifest.FallbackURL == "" {
		manifest.FallbackURL = fallbackRelease
	}
	apkPath := defaultAppAPKPath()
	info, err := os.Stat(apkPath)
	if err == nil && !info.IsDir() {
		if manifest.APKSizeBytes == 0 {
			manifest.APKSizeBytes = info.Size()
		}
	} else if strings.Contains(manifest.DownloadURL, "/v1/app/download") {
		manifest.DownloadURL = manifest.FallbackURL
	}
	return manifest
}

func (s *server) appVersion(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	writeJSON(w, http.StatusOK, loadAppManifest())
}

func (s *server) appDownload(w http.ResponseWriter, r *http.Request) {
	apkPath := defaultAppAPKPath()
	info, err := os.Stat(apkPath)
	if err != nil || info.IsDir() {
		manifest := loadAppManifest()
		if manifest.FallbackURL != "" && !strings.Contains(manifest.FallbackURL, "/v1/app/download") {
			http.Redirect(w, r, manifest.FallbackURL, http.StatusFound)
			return
		}
		writeError(w, http.StatusNotFound, "apk_not_found", "暂无可下载的安装包。", "", false)
		return
	}
	w.Header().Set("Content-Type", "application/vnd.android.package-archive")
	w.Header().Set("Content-Disposition", `attachment; filename="FitRelay-latest.apk"`)
	w.Header().Set("Cache-Control", "no-store")
	http.ServeFile(w, r, apkPath)
}

func (s *server) demoStatus(w http.ResponseWriter, r *http.Request) {
	if !isDemoInviteEnabled() {
		http.NotFound(w, r)
		return
	}
	var installations int
	_ = s.db.QueryRow(`SELECT COUNT(*) FROM installations`).Scan(&installations)
	aiStatus := "确定性规则"
	if s.ai != nil {
		aiStatus = fmt.Sprintf("%s / %s", s.ai.providerName(), s.ai.modelName())
	}
	voiceStatus := "未配置 GEMINI_API_KEY"
	if s.transcriber != nil {
		voiceStatus = fmt.Sprintf("%s / %s", s.transcriber.providerName(), s.transcriber.modelName())
	}
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	fmt.Fprintf(w, `<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>随练 API 状态</title><style>
	:root{color-scheme:light}*{box-sizing:border-box}body{margin:0;background:#f6f6f3;color:#141413;font:15px -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}.wrap{max-width:860px;margin:0 auto;padding:56px 24px}.brand{display:flex;align-items:center;gap:12px;font-weight:700;font-size:18px;letter-spacing:-.02em}.logo{display:grid;width:38px;height:38px;place-items:center;border-radius:10px;background:#fff;border:1px solid #e5e5df}.ok{margin:56px 0 20px;display:inline-flex;align-items:center;gap:8px;padding:6px 12px;border-radius:999px;background:#e9f5ef;color:#2a7b57;font-size:12px;font-weight:600;letter-spacing:.04em}.hero{font-size:44px;line-height:1.12;letter-spacing:-.035em;margin:0;max-width:640px}.grid{display:grid;grid-template-columns:repeat(3,1fr);gap:12px;margin-top:36px}.card{padding:20px;border:1px solid #e5e5df;border-radius:14px;background:#fff}.card b{display:block;font-size:24px;color:#141413;font-variant-numeric:tabular-nums}.card span{display:block;margin-top:6px;color:#6e6e68;font-size:12px}.routes{margin-top:20px;padding:24px;border-radius:14px;background:#fff;border:1px solid #e5e5df}.routes h2{margin:0 0 12px;font-size:14px;color:#6e6e68;font-weight:600}.route{display:flex;justify-content:space-between;align-items:center;padding:12px 0;border-top:1px solid #efefea;color:#141413}.route code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:13px;color:#d94f2a}.route span{color:#6e6e68;font-size:13px}.footer{margin-top:20px;color:#6e6e68;font-size:12px;line-height:1.6}@media(max-width:650px){.hero{font-size:32px}.grid{grid-template-columns:1fr}.wrap{padding-top:32px}}</style></head><body><main class="wrap"><div class="brand"><span class="logo"><svg viewBox="0 0 100 100" width="24" height="24" aria-hidden="true"><polygon points="46.25,20 58.25,20 39.25,80 27.25,80" fill="#141413"/><polygon points="60.75,35 72.75,35 58.5,80 46.5,80" fill="#D94F2A"/></svg></span>随练 · API</div><div class="ok">● SERVICE HEALTHY</div><h1 class="hero">服务运行正常，<br>已准备好连接客户端。</h1><section class="grid"><div class="card"><b>OK</b><span>健康检查</span></div><div class="card"><b>%d</b><span>安装记录</span></div><div class="card"><b>SQLite</b><span>元数据存储</span></div></section><section class="routes"><h2>可用接口</h2><div class="route"><code>POST /v1/installations</code><span>API Key 验证</span></div><div class="route"><code>POST /v1/coach/plans</code><span>生成计划</span></div><div class="route"><code>POST /v1/coach/adjustments</code><span>调整计划</span></div><div class="route"><code>POST /v1/coach/summaries</code><span>事实总结</span></div><div class="route"><code>POST /v1/coach/transcribe</code><span>语音转写</span></div><div class="route"><code>GET/PUT/PATCH/DELETE /v1/course-packs</code><span>课程包云端存储</span></div><div class="route"><code>GET/PUT/DELETE /v1/exercise-presets</code><span>动作重量与组数记忆</span></div><div class="route"><code>GET /v1/app/version</code><span>检查更新</span></div><div class="route"><code>GET /v1/app/download</code><span>下载安装包</span></div></section><p class="footer">计划引擎：%s<br>语音转写：%s</p></main></body></html>`, installations, aiStatus, voiceStatus)
}

func (s *server) install(w http.ResponseWriter, r *http.Request) {
	if allowed, retryAfter := s.installLimiter.allow(installSourceKey(r), envInt("INSTALLATION_REQUESTS_PER_HOUR", defaultInstallRequestsPerHour)); !allowed {
		w.Header().Set("Retry-After", strconv.Itoa(retryAfter))
		writeError(w, http.StatusTooManyRequests, "rate_limited", "验证请求过于频繁，请稍后再试。", "", true)
		return
	}
	var request struct {
		InviteCode string `json:"invite_code"`
		Platform   string `json:"platform"`
		AppVersion string `json:"app_version"`
	}
	if !decodeJSON(w, r, &request) {
		return
	}
	inviteCode := strings.TrimSpace(request.InviteCode)
	if inviteCode == "" || strings.TrimSpace(request.AppVersion) == "" {
		writeError(w, http.StatusBadRequest, "invalid_installation", "API Key 无效或格式不正确。", "", false)
		return
	}
	codeHash := tokenHash(inviteCode)
	if !isDemoInviteEnabled() && isDemoInviteCodeHash(codeHash) {
		writeError(w, http.StatusBadRequest, "invalid_installation", "API Key 无效或格式不正确。", "", false)
		return
	}
	now := time.Now().UnixMilli()
	tx, err := s.db.BeginTx(r.Context(), nil)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法创建安装记录。", "", true)
		return
	}
	defer func() { _ = tx.Rollback() }()

	var inviteID string
	var maxActivations, activationCount int
	var expiresAt, revokedAt sql.NullInt64
	err = tx.QueryRow(
		`SELECT id, max_activations, activation_count, expires_at_ms, revoked_at_ms FROM invite_codes WHERE code_hash=?`,
		codeHash,
	).Scan(&inviteID, &maxActivations, &activationCount, &expiresAt, &revokedAt)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_installation", "API Key 无效或格式不正确。", "", false)
		return
	}
	if revokedAt.Valid || (expiresAt.Valid && expiresAt.Int64 <= now) || activationCount >= maxActivations {
		writeError(w, http.StatusBadRequest, "invalid_installation", "API Key 已失效或达到使用上限。", "", false)
		return
	}
	if _, err := tx.Exec(`UPDATE invite_codes SET activation_count=activation_count+1, updated_at_ms=? WHERE id=?`, now, inviteID); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法更新邀请码状态。", "", true)
		return
	}

	token := randomToken(32)
	id := "ins_" + randomToken(12)
	_, err = tx.Exec(
		`INSERT INTO installations(id, token_hash, invite_code_id, app_platform, app_version, created_at_ms, last_seen_at_ms) VALUES(?,?,?,?,?,?,?)`,
		id, tokenHash(token), inviteID, request.Platform, request.AppVersion, now, now,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法创建安装记录。", "", true)
		return
	}
	if err := tx.Commit(); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法创建安装记录。", "", true)
		return
	}
	writeJSON(w, http.StatusCreated, map[string]string{"installation_id": id, "access_token": token})
}

const healthAIConsentHeader = "X-FitRelay-Health-AI"

// Older clients may include Health Connect readings without having asked
// for online coaching consent. Never relay those readings to an AI provider.
// Keep only numeric summaries, excluding user-defined workout titles.
func healthForAI(r *http.Request, input map[string]any) map[string]any {
	if r.Header.Get(healthAIConsentHeader) != "1" || len(input) == 0 {
		return nil
	}
	out := make(map[string]any)
	for _, key := range []string{
		"sleep_minutes", "deep_sleep_minutes", "rem_sleep_minutes",
		"workouts_last_7_days_count", "workouts_last_7_days_minutes",
		"steps_today", "active_calories_today", "resting_heart_rate_bpm",
	} {
		if v, ok := input[key].(float64); ok {
			out[key] = v
		}
	}
	if workout, ok := input["latest_workout"].(map[string]any); ok {
		latest := make(map[string]any)
		for _, key := range []string{"duration_minutes", "hours_ago"} {
			if v, ok := workout[key].(float64); ok {
				latest[key] = v
			}
		}
		if len(latest) != 0 {
			out["latest_workout"] = latest
		}
	}
	return out
}

func (s *server) plan(w http.ResponseWriter, r *http.Request) {
	var request planRequest
	if !decodeJSON(w, r, &request) {
		return
	}
	if request.RequestID == "" || request.Checkin.AvailableMinutes < 5 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_checkin", "训练时间至少需要 5 分钟。", request.RequestID, false)
		return
	}
	if reasonCode, message, stop := detectHighRisk(request); stop {
		writeJSON(w, http.StatusOK, map[string]any{"result_type": "stop_and_seek_help", "request_id": request.RequestID, "reason_code": reasonCode, "message": message})
		return
	}
	dislikedSet := makeSlugSet(request.DislikedExerciseSlugs)
	request.AvailableExerciseSlugs = filterOutSlugs(request.AvailableExerciseSlugs, dislikedSet)
	allowed := makeSlugSet(request.AvailableExerciseSlugs)
	timedCore := request.Checkin.TrainingStyle != ""
	if timedCore {
		if request.Checkin.TrainingStyle != "mat_pilates" && request.Checkin.TrainingStyle != "deep_core" {
			writeError(w, http.StatusUnprocessableEntity, "unsupported_training_style", "暂不支持该训练方式。", request.RequestID, false)
			return
		}
		if len(allowed) == 0 || slices.Contains(request.Checkin.AvoidedFocus, "core") {
			writeError(w, http.StatusUnprocessableEntity, "no_matching_exercises", "没有符合本次核心训练要求的动作。", request.RequestID, false)
			return
		}
		// Strength history must not reintroduce weights or rep targets into timed sessions.
		request.ExerciseCapabilities = []exerciseCapabilityInput{}
		request.FrequentExerciseSlugs = nil
		request.PreferredSetsPerExercise = 0
		request.PreferredRepsPerSet = 0
	} else if len(request.FrequentExerciseSlugs) > 0 {
		request.FrequentExerciseSlugs = filterOutSlugs(request.FrequentExerciseSlugs, dislikedSet)
	}
	if s.ai != nil && len(allowed) > 0 {
		started := time.Now()
		var aiPlan workoutPlan
		aiInput := request
		aiInput.HealthContext = healthForAI(r, request.HealthContext)
		err := s.ai.completeJSON(r.Context(), "generate_workout_plan", aiInput, &aiPlan)
		knownCaps := buildKnownCapabilities(request.ExerciseCapabilities)
		repaired := false
		if err == nil && timedCore {
			err = validateTimedCorePlan(&aiPlan, request.Checkin.AvailableMinutes)
		}
		if err == nil {
			repaired, err = validateAIPlan(&aiPlan, request.Checkin.AvailableMinutes, allowed, knownCaps)
		}
		if err == nil {
			source := "ai"
			if repaired {
				source = "repaired_ai"
			}
			s.recordAIRun(r, request.RequestID, "plans", "succeeded", time.Since(started))
			writeJSON(w, http.StatusOK, map[string]any{"result_type": "workout_plan", "request_id": request.RequestID, "source": source, "plan": aiPlan})
			return
		}
		log.Printf("AI plan fallback request_id=%s reason=%v", request.RequestID, err)
		s.recordAIRun(r, request.RequestID, "plans", "fallback", time.Since(started))
	}
	if timedCore {
		// Only the client has the style-specific catalog and offline planner.
		writeError(w, http.StatusServiceUnavailable, "training_style_unavailable", "在线专项计划暂不可用，请使用本地专项计划。", request.RequestID, true)
		return
	}
	plan := deterministicPlanForRequest(request)
	writeJSON(w, http.StatusOK, map[string]any{"result_type": "workout_plan", "request_id": request.RequestID, "source": "deterministic_fallback", "plan": plan})
}

func (s *server) adjust(w http.ResponseWriter, r *http.Request) {
	var request adjustRequest
	if !decodeJSON(w, r, &request) {
		return
	}
	minutes := request.Adjustment.RemainingMinutes
	if minutes < 10 {
		minutes = 10
	}
	dislikedSet := makeSlugSet(request.DislikedExerciseSlugs)
	request.AvailableExerciseSlugs = filterOutSlugs(request.AvailableExerciseSlugs, dislikedSet)
	if len(request.FrequentExerciseSlugs) > 0 {
		request.FrequentExerciseSlugs = filterOutSlugs(request.FrequentExerciseSlugs, dislikedSet)
	}
	if s.ai != nil && request.RequestID != "" {
		started := time.Now()
		var aiPlan workoutPlan
		err := s.ai.completeJSON(r.Context(), "adjust_workout_plan", request, &aiPlan)
		allowed := make(map[string]bool)
		for slug := range allowedSlugsFromPlan(request.CurrentPlan) {
			if !dislikedSet[slug] {
				allowed[slug] = true
			}
		}
		// Keep already-completed exercises allowed so in-progress validation never fails.
		completedSlugs := completedSlugsFromPlan(request.CurrentPlan, request.CompletedItemIDs)
		for slug := range completedSlugs {
			allowed[slug] = true
		}
		for _, slug := range request.AvailableExerciseSlugs {
			if slug != "" && !dislikedSet[slug] {
				allowed[slug] = true
			}
		}
		repaired := false
		if err == nil && len(allowed) > 0 {
			knownCaps := buildKnownCapabilities(request.ExerciseCapabilities)
			repaired, err = validateAIPlan(&aiPlan, minutes, allowed, knownCaps)
		}
		if err == nil {
			source := "ai"
			if repaired {
				source = "repaired_ai"
			}
			s.recordAIRun(r, request.RequestID, "adjustments", "succeeded", time.Since(started))
			writeJSON(w, http.StatusOK, map[string]any{"result_type": "workout_plan", "request_id": request.RequestID, "source": source, "plan": aiPlan})
			return
		}
		log.Printf("AI adjustment fallback request_id=%s reason=%v", request.RequestID, err)
		s.recordAIRun(r, request.RequestID, "adjustments", "fallback", time.Since(started))
	}
	plan := deterministicAdjustPlan(request, minutes)
	writeJSON(w, http.StatusOK, map[string]any{"result_type": "workout_plan", "request_id": request.RequestID, "source": "deterministic_fallback", "plan": plan})
}

func (s *server) summary(w http.ResponseWriter, r *http.Request) {
	var request summaryRequest
	if !decodeJSON(w, r, &request) {
		return
	}
	fact := fmt.Sprintf("本次实际完成 %d 个有效组。", request.Session.CompletedSets)
	headline := "一次扎实的训练。"
	if request.Session.CompletedSets <= 0 || request.Session.ActualDurationSeconds <= 0 {
		headline = "今天先到这里，没有虚构完成数据。"
	}
	if len(request.ComparableHistory) > 0 && request.ComparableHistory[0].Fact != "" {
		fact = request.ComparableHistory[0].Fact
	}
	fallbackComment := deterministicCoachComment(request)
	if s.ai != nil && request.RequestID != "" {
		allowedFacts := []string{fmt.Sprintf("本次实际完成 %d 个有效组。", request.Session.CompletedSets)}
		for _, history := range request.ComparableHistory {
			if history.Fact != "" {
				allowedFacts = append(allowedFacts, history.Fact)
			}
		}
		started := time.Now()
		var generated aiSummary
		err := s.ai.completeJSON(r.Context(), "summarize_workout_facts", map[string]any{"session": request.Session, "allowed_facts": allowedFacts}, &generated)
		if err == nil {
			err = validateAISummary(generated, allowedFacts)
		}
		if err == nil {
			comment := strings.TrimSpace(generated.CoachComment)
			if comment == "" {
				comment = fallbackComment
			}
			s.recordAIRun(r, request.RequestID, "summaries", "succeeded", time.Since(started))
			writeJSON(w, http.StatusOK, map[string]any{
				"request_id":        request.RequestID,
				"headline":          generated.Headline,
				"factual_message":   generated.FactualMessage,
				"grounded_facts":    generated.GroundedFacts,
				"coach_comment":     comment,
				"memory_candidates": []any{},
				"source":            "ai",
			})
			return
		}
		log.Printf("AI summary fallback request_id=%s reason=%v", request.RequestID, err)
		s.recordAIRun(r, request.RequestID, "summaries", "fallback", time.Since(started))
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"request_id":        request.RequestID,
		"headline":          headline,
		"factual_message":   fact,
		"grounded_facts":    []string{fact},
		"coach_comment":     fallbackComment,
		"memory_candidates": []any{},
		"source":            "deterministic_fallback",
	})
}

func deterministicCoachComment(request summaryRequest) string {
	note := strings.TrimSpace(request.Session.SelfNote)
	mood := strings.TrimSpace(request.Session.MoodTag)
	if request.Session.CompletedSets <= 0 {
		return "来都来了就已经赢一半，歇够了下次再接着练。"
	}
	var base string
	switch mood {
	case "great", "爽到了":
		base = "听得出来今天练得很通透，回去好好吃一顿、早点睡。"
	case "pumped", "泵感拉满":
		base = "这充血感值回票价了！拉伸一下肩背，让恢复更快点。"
	case "steady", "稳稳拿下":
		base = "节奏稳稳当当就是最厉害的进步，下次继续保持这股劲儿。"
	case "tough", "勉强撑完":
		base = "不太顺的一天也能扛完，这种日子其实最攒底气，记得多喝水早休息。"
	case "light", "活动了一下":
		base = "不用每次都拼尽全力，把身体活动开、出点汗就已经很棒啦。"
	default:
		if request.Session.CompletedSets >= 12 {
			base = "今天这训练量挺足的，练完放松一下，明天会感觉身体更轻。"
		} else {
			base = "踏实把今天这一练落袋了，不着急，咱们一次次慢慢来。"
		}
	}
	if note != "" {
		return base + " 小纸条我帮你收好啦，下次开练前会提醒你。"
	}
	return base
}

func normalizeGreetingMood(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "night", "cheer", "rest", "ready", "proud", "wave":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		return "wave"
	}
}

func deterministicCoachGreeting(req greetingRequest) aiGreeting {
	if req.HasTodayWorkout {
		return aiGreeting{
			Greeting: "今天已经把训练拿下了，剩下的时间安心吃饭休息就好。",
			Mood:     "proud",
			Tag:      "已打卡",
		}
	}
	if req.LocalHour >= 22 || req.LocalHour < 5 {
		return aiGreeting{
			Greeting: "这么晚还准备动一动？别硬冲极限，活动开出点汗就挺好。",
			Mood:     "night",
			Tag:      "深夜陪练",
		}
	}
	if req.LastWorkout != nil && strings.TrimSpace(req.LastWorkout.SelfNote) != "" {
		note := strings.TrimSpace(req.LastWorkout.SelfNote)
		if len([]rune(note)) > 18 {
			note = string([]rune(note)[:18]) + "…"
		}
		return aiGreeting{
			Greeting: fmt.Sprintf("上次你留了纸条「%s」，今天开练前记得先留意一下。", note),
			Mood:     "ready",
			Tag:      "上次纸条",
		}
	}
	if sleepRaw, ok := req.HealthContext["sleep_minutes"]; ok {
		var sleepMin float64
		switch v := sleepRaw.(type) {
		case float64:
			sleepMin = v
		case int:
			sleepMin = float64(v)
		}
		if sleepMin > 0 && sleepMin < 360 {
			return aiGreeting{
				Greeting: fmt.Sprintf("昨晚只睡了约 %.1f 小时，今天重量咱们先稳住，不拼极限。", sleepMin/60.0),
				Mood:     "rest",
				Tag:      "轻一点练",
			}
		}
	}
	if req.DaysSinceLastWorkout != nil && *req.DaysSinceLastWorkout >= 5 {
		return aiGreeting{
			Greeting: fmt.Sprintf("隔了 %d 天又见面啦，今天先拿轻一点的重量找找发力感。", *req.DaysSinceLastWorkout),
			Mood:     "cheer",
			Tag:      "欢迎回来",
		}
	}
	if req.LastWorkout != nil && req.LastWorkout.TopExercise != "" && req.LastWorkout.TopLoadKG > 0 {
		loadStr := fmt.Sprintf("%.1f", req.LastWorkout.TopLoadKG)
		if req.LastWorkout.TopLoadKG == float64(int(req.LastWorkout.TopLoadKG)) {
			loadStr = fmt.Sprintf("%d", int(req.LastWorkout.TopLoadKG))
		}
		return aiGreeting{
			Greeting: fmt.Sprintf("上次 %s 做到 %s kg，今天状态好咱们稳稳冲完 4 组。", req.LastWorkout.TopExercise, loadStr),
			Mood:     "ready",
			Tag:      "状态在线",
		}
	}
	if strings.Contains(req.Weather, "雨") {
		return aiGreeting{
			Greeting: "外面下雨懒得出门也正常，真去了就先从热身慢慢活动开。",
			Mood:     "wave",
			Tag:      "雨天开练",
		}
	}
	if req.LocalHour < 11 {
		return aiGreeting{
			Greeting: "早安！早起活动开，一整天状态都会顺很多。",
			Mood:     "cheer",
			Tag:      "元气开练",
		}
	}
	if req.LocalHour < 18 {
		return aiGreeting{
			Greeting: "下午好，准备抽点时间给身体充个电吗？今天想练啥跟我说。",
			Mood:     "wave",
			Tag:      "随时开练",
		}
	}
	return aiGreeting{
		Greeting: "忙完一天来出点汗最解压了，跟我说说今晚有多少时间？",
		Mood:     "wave",
		Tag:      "今晚陪练",
	}
}

func (s *server) coachGreeting(w http.ResponseWriter, r *http.Request) {
	var request greetingRequest
	if !decodeJSON(w, r, &request) {
		return
	}
	// Apply consent filtering before both AI and deterministic greeting/tag branches.
	request.HealthContext = healthForAI(r, request.HealthContext)
	fallback := deterministicCoachGreeting(request)
	if s.ai != nil && request.RequestID != "" {
		started := time.Now()
		var generated aiGreeting
		err := s.ai.completeJSON(r.Context(), "coach_greeting", request, &generated)
		if err == nil && strings.TrimSpace(generated.Greeting) != "" {
			mood := normalizeGreetingMood(generated.Mood)
			tag := strings.TrimSpace(generated.Tag)
			if tag == "" {
				tag = fallback.Tag
			}
			s.recordAIRun(r, request.RequestID, "greeting", "succeeded", time.Since(started))
			writeJSON(w, http.StatusOK, map[string]any{
				"request_id": request.RequestID,
				"greeting":   strings.TrimSpace(generated.Greeting),
				"mood":       mood,
				"tag":        tag,
				"source":     "ai",
			})
			return
		}
		if err != nil {
			log.Printf("AI greeting fallback request_id=%s reason=%v", request.RequestID, err)
		}
		s.recordAIRun(r, request.RequestID, "greeting", "fallback", time.Since(started))
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"request_id": request.RequestID,
		"greeting":   fallback.Greeting,
		"mood":       fallback.Mood,
		"tag":        fallback.Tag,
		"source":     "deterministic_fallback",
	})
}

func detectHighRisk(request planRequest) (string, string, bool) {
	if len(request.Checkin.Pain) > 0 && request.Checkin.EnergyLevel <= 1 {
		return "pain_and_low_readiness", "今天先不要训练。持续不适请咨询医生或康复师。", true
	}
	for _, pain := range request.Checkin.Pain {
		if severity, ok := pain["severity"].(float64); ok && severity >= 4 {
			return "severe_pain_signal", "检测到较明显的身体不适，今天建议先停止训练，持续不适请咨询医生或康复师。", true
		}
	}
	redFlags := []struct {
		keyword string
		code    string
	}{
		{"胸痛", "chest_pain"},
		{"胸闷", "chest_pain"},
		{"眩晕", "dizziness"},
		{"晕厥", "syncope"},
		{"眼前发黑", "dizziness"},
		{"呼吸困难", "dyspnea"},
		{"喘不上气", "dyspnea"},
		{"锐痛", "acute_sharp_pain"},
		{"刺痛", "acute_sharp_pain"},
		{"放射痛", "radiating_pain"},
		{"麻木", "numbness"},
		{"剧痛", "severe_pain"},
		{"骨折", "severe_injury"},
		{"脱臼", "severe_injury"},
		{"严重伤病", "severe_injury"},
	}
	texts := []string{request.Checkin.RawText}
	for _, pain := range request.Checkin.Pain {
		if desc, ok := pain["description"].(string); ok {
			texts = append(texts, desc)
		}
	}
	for _, text := range texts {
		for _, flag := range redFlags {
			if strings.Contains(text, flag.keyword) {
				return flag.code, fmt.Sprintf("检测到“%s”等需要谨慎对待的信号，今天建议先停止训练，必要时咨询医生或专业人士。", flag.keyword), true
			}
		}
	}
	return "", "", false
}

func deterministicAdjustPlan(request adjustRequest, minutes int) map[string]any {
	rawExercises, ok := request.CurrentPlan["exercises"].([]any)
	if !ok || len(rawExercises) == 0 {
		plan := deterministicPlan(minutes)
		plan["title"] = "缩短版全身训练"
		plan["coach_message"] = fmt.Sprintf("已按剩余 %d 分钟重排，保留三个主要动作。", minutes)
		return plan
	}
	completed := make(map[string]bool, len(request.CompletedItemIDs))
	for _, id := range request.CompletedItemIDs {
		completed[id] = true
	}

	kept := make([]map[string]any, 0, len(rawExercises))
	remaining := make([]map[string]any, 0, len(rawExercises))
	for idx, raw := range rawExercises {
		item, ok := raw.(map[string]any)
		if !ok {
			continue
		}
		cloned := make(map[string]any, len(item))
		for k, v := range item {
			cloned[k] = v
		}
		if cloned["item_id"] == nil {
			cloned["item_id"] = fmt.Sprintf("item_%d", idx+1)
		}
		itemID := fmt.Sprint(cloned["item_id"])
		if completed[itemID] {
			kept = append(kept, cloned)
		} else {
			remaining = append(remaining, cloned)
		}
	}

	switch request.Adjustment.Type {
	case "reduce_intensity":
		for _, ex := range remaining {
			if sets, ok := ex["sets"].(float64); ok && sets > 1 {
				ex["sets"] = int(sets) - 1
			}
		}
	case "shorten":
		maxRemaining := 3
		if minutes <= 20 {
			maxRemaining = 2
		}
		if len(remaining) > maxRemaining {
			remaining = remaining[:maxRemaining]
		}
		for _, ex := range remaining {
			if sets, ok := ex["sets"].(float64); ok && sets > 2 {
				ex["sets"] = 2
			}
		}
	}

	combined := make([]map[string]any, 0, len(kept)+len(remaining))
	combined = append(combined, kept...)
	dislikedSet := makeSlugSet(request.DislikedExerciseSlugs)
	for _, ex := range remaining {
		if len(dislikedSet) > 0 {
			if slug, ok := ex["exercise_slug"].(string); ok && dislikedSet[slug] {
				continue
			}
			if rawAlts, ok := ex["alternative_slugs"].([]any); ok {
				filteredAlts := make([]string, 0, len(rawAlts))
				for _, rawAlt := range rawAlts {
					if altSlug, ok := rawAlt.(string); ok && !dislikedSet[altSlug] {
						filteredAlts = append(filteredAlts, altSlug)
					}
				}
				ex["alternative_slugs"] = filteredAlts
			}
		}
		combined = append(combined, ex)
	}
	for i := range combined {
		combined[i]["order_index"] = i
	}
	title, _ := request.CurrentPlan["title"].(string)
	if request.Adjustment.Type == "shorten" || title == "" {
		title = "缩短版训练"
	}
	goalSummary, _ := request.CurrentPlan["goal_summary"].(string)
	if goalSummary == "" {
		goalSummary = "保留已完成内容并调整剩余训练。"
	}
	return map[string]any{
		"plan_id":            "plan_" + randomToken(10),
		"title":              title,
		"session_type":       "mixed",
		"goal_summary":       goalSummary,
		"coach_message":      fmt.Sprintf("已按剩余 %d 分钟调整当前计划，已完成部分不会被重置。", minutes),
		"estimated_minutes":  minutes,
		"intensity_guidance": "动作稳定优先，保持合理余力。",
		"exercises":          combined,
	}
}

func allowedSlugsFromPlan(plan map[string]any) map[string]bool {
	allowed := make(map[string]bool)
	exercises, _ := plan["exercises"].([]any)
	for _, rawExercise := range exercises {
		exercise, _ := rawExercise.(map[string]any)
		if slug, ok := exercise["exercise_slug"].(string); ok && slug != "" {
			allowed[slug] = true
		}
		if alternatives, ok := exercise["alternative_slugs"].([]any); ok {
			for _, rawSlug := range alternatives {
				if slug, ok := rawSlug.(string); ok && slug != "" {
					allowed[slug] = true
				}
			}
		}
	}
	return allowed
}

func makeSlugSet(slugs []string) map[string]bool {
	set := make(map[string]bool, len(slugs))
	for _, raw := range slugs {
		slug := strings.TrimSpace(raw)
		if slug != "" {
			set[slug] = true
		}
	}
	return set
}

func filterOutSlugs(slugs []string, excluded map[string]bool) []string {
	if len(excluded) == 0 {
		return slugs
	}
	out := make([]string, 0, len(slugs))
	for _, raw := range slugs {
		slug := strings.TrimSpace(raw)
		if slug == "" || excluded[slug] {
			continue
		}
		out = append(out, slug)
	}
	return out
}

func completedSlugsFromPlan(plan map[string]any, completedItemIDs []string) map[string]bool {
	result := make(map[string]bool)
	if len(completedItemIDs) == 0 {
		return result
	}
	completedIDs := makeSlugSet(completedItemIDs)
	exercises, _ := plan["exercises"].([]any)
	for _, rawExercise := range exercises {
		exercise, _ := rawExercise.(map[string]any)
		itemID := fmt.Sprint(exercise["item_id"])
		if !completedIDs[itemID] {
			continue
		}
		if slug, ok := exercise["exercise_slug"].(string); ok && slug != "" {
			result[slug] = true
		}
	}
	return result
}

func buildKnownCapabilities(items []exerciseCapabilityInput) map[string]knownCapability {
	if len(items) == 0 {
		return nil
	}
	knownCaps := make(map[string]knownCapability, len(items))
	for _, capability := range items {
		if capability.LastLoadKG > 0 {
			knownCaps[capability.ExerciseSlug] = knownCapability{
				LastLoadKG:    capability.LastLoadKG,
				TypicalEffort: capability.TypicalEffort,
				IsUserPreset:  capability.Source == "user_preset",
			}
		}
	}
	return knownCaps
}

func deterministicPlanForRequest(request planRequest) map[string]any {
	if len(request.DislikedExerciseSlugs) == 0 &&
		request.PreferredSetsPerExercise <= 0 &&
		request.PreferredRepsPerSet <= 0 &&
		len(request.ExerciseCapabilities) == 0 {
		return deterministicPlan(request.Checkin.AvailableMinutes)
	}
	minutes := request.Checkin.AvailableMinutes
	dislikedSet := makeSlugSet(request.DislikedExerciseSlugs)
	preferredSets := request.PreferredSetsPerExercise
	if preferredSets <= 0 {
		preferredSets = 4
	}
	if preferredSets > 5 {
		preferredSets = 5
	}
	preferredReps := request.PreferredRepsPerSet
	if preferredReps <= 0 {
		preferredReps = 12
	}
	if preferredReps > 30 {
		preferredReps = 30
	}
	capsBySlug := make(map[string]exerciseCapabilityInput, len(request.ExerciseCapabilities))
	for _, capItem := range request.ExerciseCapabilities {
		if slug := strings.TrimSpace(capItem.ExerciseSlug); slug != "" {
			capsBySlug[slug] = capItem
		}
	}
	applyCap := func(item map[string]any) {
		slug, _ := item["exercise_slug"].(string)
		capItem, ok := capsBySlug[slug]
		if !ok {
			return
		}
		if capItem.PreferredSets > 0 {
			sets := capItem.PreferredSets
			if sets > 8 {
				sets = 8
			}
			item["sets"] = sets
		}
		if capItem.LastLoadKG > 0 {
			item["suggested_load_kg"] = capItem.LastLoadKG
			if capItem.Source == "user_preset" {
				item["load_basis"] = "user_input"
			} else {
				item["load_basis"] = "previous_session"
			}
		}
		if capItem.PreferredRestSeconds >= 15 && capItem.PreferredRestSeconds <= 300 {
			item["rest_seconds"] = capItem.PreferredRestSeconds
		}
	}
	base := []map[string]any{
		{"item_id": "item_1", "order_index": 0, "block_type": "strength", "exercise_slug": "leg_press", "sets": preferredSets, "reps_min": preferredReps, "reps_max": preferredReps, "target_rir": 3, "rest_seconds": 90, "suggested_load_kg": 65, "load_basis": "conservative_adjustment", "cue": "腰臀贴紧靠背，膝盖与脚尖方向一致。", "alternative_slugs": []string{"machine_leg_extension"}},
		{"item_id": "item_2", "order_index": 1, "block_type": "strength", "exercise_slug": "machine_chest_press", "sets": preferredSets, "reps_min": preferredReps, "reps_max": preferredReps, "target_rir": 3, "rest_seconds": 90, "suggested_load_kg": 30, "load_basis": "explore", "cue": "肩胛稳定，不耸肩。", "alternative_slugs": []string{"dumbbell_bench_press"}},
		{"item_id": "item_3", "order_index": 2, "block_type": "strength", "exercise_slug": "lat_pulldown", "sets": preferredSets, "reps_min": preferredReps, "reps_max": preferredReps, "target_rir": 3, "rest_seconds": 90, "suggested_load_kg": 40, "load_basis": "previous_session", "cue": "拉向锁骨附近，避免大幅后仰。", "alternative_slugs": []string{"assisted_pull_up"}},
		{"item_id": "item_4", "order_index": 3, "block_type": "strength", "exercise_slug": "machine_leg_curl", "sets": preferredSets, "reps_min": preferredReps, "reps_max": preferredReps, "target_rir": 3, "rest_seconds": 75, "suggested_load_kg": 25, "load_basis": "explore", "cue": "控制回程，不要快速弹回。", "alternative_slugs": []string{"seated_leg_curl"}},
		{"item_id": "item_5", "order_index": 4, "block_type": "cardio", "exercise_slug": "incline_treadmill_walk", "sets": 1, "target_duration_seconds": 600, "target_rir": 3, "rest_seconds": 0, "load_basis": "explore", "cue": "保持能够说完整句子的强度。", "alternative_slugs": []string{"elliptical"}},
	}
	for _, item := range base {
		if item["block_type"] == "strength" {
			applyCap(item)
		}
	}
	filtered := make([]map[string]any, 0, len(base))
	for _, item := range base {
		slug, _ := item["exercise_slug"].(string)
		if dislikedSet[slug] {
			continue
		}
		if alts, ok := item["alternative_slugs"].([]string); ok {
			item["alternative_slugs"] = filterOutSlugs(alts, dislikedSet)
		}
		filtered = append(filtered, item)
	}
	maxStrength := 4
	if minutes <= 45 {
		maxStrength = 3
	}
	if minutes <= 25 {
		maxStrength = 2
	}
	selected := make([]map[string]any, 0, maxStrength+1)
	strengthCount := 0
	totalSets := 0
	for _, item := range filtered {
		if item["block_type"] == "cardio" {
			if minutes >= 45 && totalSets+1 <= 20 {
				item["item_id"] = fmt.Sprintf("item_%d", len(selected)+1)
				item["order_index"] = len(selected)
				selected = append(selected, item)
				totalSets++
			}
			continue
		}
		if strengthCount >= maxStrength {
			continue
		}
		sets := item["sets"].(int)
		if totalSets+sets > 20 {
			continue
		}
		item["item_id"] = fmt.Sprintf("item_%d", len(selected)+1)
		item["order_index"] = len(selected)
		selected = append(selected, item)
		strengthCount++
		totalSets += sets
	}
	if len(selected) == 0 {
		for _, slug := range request.AvailableExerciseSlugs {
			if dislikedSet[slug] {
				continue
			}
			fallbackItem := map[string]any{
				"item_id": "item_1", "order_index": 0, "block_type": "strength",
				"exercise_slug": slug, "sets": preferredSets, "reps_min": preferredReps, "reps_max": preferredReps,
				"target_rir": 3, "rest_seconds": 90, "load_basis": "explore",
				"cue": "动作稳定、全程可控。", "alternative_slugs": []string{},
			}
			applyCap(fallbackItem)
			selected = append(selected, fallbackItem)
			break
		}
	}
	estimatedMinutes := minutes
	if estimatedMinutes > 68 {
		estimatedMinutes = 68
	}
	return map[string]any{
		"plan_id":            "plan_" + randomToken(10),
		"title":              "恢复型全身力量 + 有氧",
		"session_type":       "recovery_full_body",
		"goal_summary":       "精简器械数量，每个力量动作集中完成 4 组，减少切换设备。",
		"coach_message":      "今天把强度留在还有约 3 次余力，动作稳定优先。",
		"estimated_minutes":  estimatedMinutes,
		"intensity_guidance": "每组保留约 3 次余力；动作稳定优先。",
		"exercises":          selected,
	}
}

func deterministicPlan(minutes int) map[string]any {
	all := []map[string]any{
		{"item_id": "item_1", "order_index": 0, "block_type": "strength", "exercise_slug": "leg_press", "sets": 3, "reps_min": 10, "reps_max": 12, "target_rir": 3, "rest_seconds": 90, "suggested_load_kg": 65, "load_basis": "conservative_adjustment", "cue": "腰臀贴紧靠背，膝盖与脚尖方向一致。", "alternative_slugs": []string{"machine_leg_extension"}},
		{"item_id": "item_2", "order_index": 1, "block_type": "strength", "exercise_slug": "machine_chest_press", "sets": 3, "reps_min": 8, "reps_max": 12, "target_rir": 3, "rest_seconds": 90, "suggested_load_kg": 30, "load_basis": "explore", "cue": "肩胛稳定，不耸肩。", "alternative_slugs": []string{"dumbbell_bench_press"}},
		{"item_id": "item_3", "order_index": 2, "block_type": "strength", "exercise_slug": "lat_pulldown", "sets": 3, "reps_min": 10, "reps_max": 12, "target_rir": 3, "rest_seconds": 90, "suggested_load_kg": 40, "load_basis": "previous_session", "cue": "拉向锁骨附近，避免大幅后仰。", "alternative_slugs": []string{"assisted_pull_up"}},
		{"item_id": "item_4", "order_index": 3, "block_type": "strength", "exercise_slug": "machine_leg_curl", "sets": 2, "reps_min": 10, "reps_max": 15, "target_rir": 3, "rest_seconds": 75, "suggested_load_kg": 25, "load_basis": "explore", "cue": "控制回程，不要快速弹回。", "alternative_slugs": []string{"seated_leg_curl"}},
		{"item_id": "item_5", "order_index": 4, "block_type": "cardio", "exercise_slug": "incline_treadmill_walk", "sets": 1, "target_duration_seconds": 900, "target_rir": 3, "rest_seconds": 0, "load_basis": "explore", "cue": "保持能够说完整句子的强度。", "alternative_slugs": []string{"elliptical"}},
	}
	count := len(all)
	if minutes <= 45 {
		count = 3
	}
	if minutes <= 20 {
		count = 2
	}
	estimatedMinutes := minutes
	if count == len(all) && estimatedMinutes > 68 {
		estimatedMinutes = 68
	}
	return map[string]any{"plan_id": "plan_" + randomToken(10), "title": "恢复型全身力量 + 有氧", "session_type": "recovery_full_body", "goal_summary": "重新覆盖主要肌群，找回动作节奏，不做补偿性加量。", "coach_message": "今天把强度留在还有约 3 次余力，动作稳定优先。", "estimated_minutes": estimatedMinutes, "intensity_guidance": "每组保留约 3 次余力；动作稳定优先。", "exercises": all[:count]}
}

const (
	demoInviteCode    = "EARLY-ACCESS-001"
	demoInviteEnvFlag = "ALLOW_DEMO_INVITE"
)

func isDemoInviteEnabled() bool {
	if os.Getenv(demoInviteEnvFlag) != "true" {
		return false
	}
	for _, key := range []string{"APP_ENV", "GO_ENV", "ENV"} {
		switch strings.ToLower(strings.TrimSpace(os.Getenv(key))) {
		case "prod", "production":
			return false
		}
	}
	return true
}

func isDemoInviteCodeHash(hash string) bool {
	return strings.EqualFold(strings.TrimSpace(hash), tokenHash(demoInviteCode))
}

func extractBearerToken(r *http.Request) (token string, present bool, valid bool) {
	headers := r.Header.Values("Authorization")
	if len(headers) == 0 {
		return "", false, false
	}
	if len(headers) > 1 {
		return "", true, false
	}
	header := strings.TrimSpace(headers[0])
	if header == "" {
		return "", false, false
	}
	scheme, rest, ok := strings.Cut(header, " ")
	if !ok || !strings.EqualFold(scheme, "Bearer") {
		return "", true, false
	}
	tok := strings.TrimSpace(rest)
	if tok == "" || strings.ContainsAny(tok, " \t\r\n") {
		return "", true, false
	}
	return tok, true, true
}

func (s *server) authenticateRequestWithOwner(w http.ResponseWriter, r *http.Request) (string, string, bool) {
	token, present, valid := extractBearerToken(r)
	if !valid {
		msg := "缺少访问凭证。"
		if present {
			msg = "访问凭证格式无效。"
		}
		writeError(w, http.StatusUnauthorized, "unauthorized", msg, "", false)
		return "", "", false
	}
	var id, inviteCodeID, inviteCodeHash string
	if err := s.db.QueryRow(
		`SELECT i.id, ic.id, ic.code_hash
		 FROM installations i
		 INNER JOIN invite_codes ic ON ic.id = i.invite_code_id
		 WHERE i.token_hash=? AND i.status='active' AND ic.revoked_at_ms IS NULL`,
		tokenHash(token),
	).Scan(&id, &inviteCodeID, &inviteCodeHash); err != nil {
		writeError(w, http.StatusUnauthorized, "unauthorized", "访问凭证无效。", "", false)
		return "", "", false
	}
	if !isDemoInviteEnabled() && isDemoInviteCodeHash(inviteCodeHash) {
		writeError(w, http.StatusUnauthorized, "unauthorized", "访问凭证无效。", "", false)
		return "", "", false
	}
	now := time.Now().UnixMilli()
	if !s.allowRateLimit(id, now) {
		writeError(w, http.StatusTooManyRequests, "rate_limited", "请求过于频繁，请稍后再试。", "", true)
		return "", "", false
	}
	_, _ = s.db.Exec(`UPDATE installations SET last_seen_at_ms=? WHERE id=?`, now, id)
	ownerKey := inviteCodeID
	if ownerKey == "" {
		ownerKey = id
	}
	return id, ownerKey, true
}

func (s *server) authenticateRequest(w http.ResponseWriter, r *http.Request) (string, bool) {
	id, _, ok := s.authenticateRequestWithOwner(w, r)
	return id, ok
}

func (s *server) withAuth(next http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id, ownerKey, ok := s.authenticateRequestWithOwner(w, r)
		if !ok {
			return
		}
		ctx := context.WithValue(r.Context(), installationIDKey{}, id)
		ctx = context.WithValue(ctx, ownerKeyCtxKey{}, ownerKey)
		next(w, r.WithContext(ctx))
	}
}

func ownerKeyFromContext(r *http.Request) string {
	if owner, ok := r.Context().Value(ownerKeyCtxKey{}).(string); ok && owner != "" {
		return owner
	}
	if id, ok := r.Context().Value(installationIDKey{}).(string); ok {
		return id
	}
	return ""
}

func (s *server) allowRateLimit(installationID string, nowMs int64) bool {
	perMin := envInt("RATE_LIMIT_PER_MIN", 60)
	perDay := envInt("RATE_LIMIT_PER_DAY", 1000)
	if !s.bumpRateBucket(installationID, nowMs, 60, perMin) {
		return false
	}
	return s.bumpRateBucket(installationID, nowMs, 86400, perDay)
}

func (s *server) bumpRateBucket(installationID string, nowMs int64, bucketSeconds int64, limit int) bool {
	if limit <= 0 {
		return true
	}
	bucketMs := bucketSeconds * 1000
	bucketStart := (nowMs / bucketMs) * bucketMs
	var count int
	err := s.db.QueryRow(
		`INSERT INTO rate_limit_counters(installation_id, bucket_start_ms, bucket_seconds, request_count, updated_at_ms)
		 VALUES(?,?,?,1,?)
		 ON CONFLICT(installation_id, bucket_start_ms, bucket_seconds)
		 DO UPDATE SET request_count=request_count+1, updated_at_ms=excluded.updated_at_ms
		 RETURNING request_count`,
		installationID, bucketStart, bucketSeconds, nowMs,
	).Scan(&count)
	if err != nil {
		return true
	}
	return count <= limit
}

func envInt(key string, fallback int) int {
	raw := strings.TrimSpace(os.Getenv(key))
	if raw == "" {
		return fallback
	}
	value, err := strconv.Atoi(raw)
	if err != nil || value <= 0 {
		return fallback
	}
	return value
}

type installationIDKey struct{}
type ownerKeyCtxKey struct{}

func (s *server) recordAIRunWithProvider(r *http.Request, requestID, endpoint, provider, model, status string, latency time.Duration) {
	installationID, _ := r.Context().Value(installationIDKey{}).(string)
	now := time.Now().UnixMilli()
	validationStatus := "passed"
	errorCode := ""
	if status == "fallback" || status == "failed" {
		validationStatus = "failed"
		errorCode = "provider_or_validation_failure"
	}
	_, _ = s.db.Exec(`INSERT INTO ai_runs(id, installation_id, request_id, endpoint, provider, model, prompt_version, status, validation_status, latency_ms, error_code, created_at_ms, completed_at_ms)
		VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
		ON CONFLICT(request_id) DO UPDATE SET status=excluded.status, validation_status=excluded.validation_status, latency_ms=excluded.latency_ms, error_code=excluded.error_code, completed_at_ms=excluded.completed_at_ms`,
		"air_"+randomToken(12), installationID, requestID, endpoint, provider, model, "v1", status, validationStatus, latency.Milliseconds(), errorCode, now, now)
}

func (s *server) recordAIRun(r *http.Request, requestID, endpoint, status string, latency time.Duration) {
	provider := ""
	model := ""
	if s.ai != nil {
		provider = s.ai.providerName()
		model = s.ai.modelName()
	}
	s.recordAIRunWithProvider(r, requestID, endpoint, provider, model, status, latency)
}

func (s *server) transcribe(w http.ResponseWriter, r *http.Request) {
	defer r.Body.Close()
	var request struct {
		RequestID   string `json:"request_id"`
		AudioBase64 string `json:"audio_base64"`
		MimeType    string `json:"mime_type"`
	}
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 6<<20))
	if err := decoder.Decode(&request); err != nil {
		writeError(w, http.StatusBadRequest, "invalid_json", "音频请求格式无效。", "", false)
		return
	}
	audioB64 := strings.TrimSpace(request.AudioBase64)
	if audioB64 == "" {
		writeError(w, http.StatusUnprocessableEntity, "invalid_audio", "音频内容为空，请重新录制。", request.RequestID, false)
		return
	}
	if _, err := base64.StdEncoding.DecodeString(audioB64); err != nil {
		writeError(w, http.StatusUnprocessableEntity, "invalid_audio", "音频编码格式无效。", request.RequestID, false)
		return
	}
	mimeType := normalizeAudioMimeType(request.MimeType)
	if s.transcriber == nil {
		writeError(w, http.StatusServiceUnavailable, "voice_not_configured", "服务端尚未配置 Gemini 语音密钥（GEMINI_API_KEY），请先使用文字输入。", request.RequestID, false)
		return
	}
	started := time.Now()
	transcript, err := s.transcriber.transcribeAudio(r.Context(), audioB64, mimeType)
	if err != nil {
		log.Printf("voice transcribe failed request_id=%s reason=%v", request.RequestID, err)
		s.recordAIRunWithProvider(r, request.RequestID, "transcribe", s.transcriber.providerName(), s.transcriber.modelName(), "failed", time.Since(started))
		writeError(w, http.StatusBadGateway, "transcribe_failed", "语音识别暂时失败，请重试或改用文字输入。", request.RequestID, true)
		return
	}
	if request.RequestID != "" {
		s.recordAIRunWithProvider(r, request.RequestID, "transcribe", s.transcriber.providerName(), s.transcriber.modelName(), "succeeded", time.Since(started))
	}
	writeJSON(w, http.StatusOK, map[string]string{
		"request_id": request.RequestID,
		"transcript": transcript,
		"provider":   s.transcriber.providerName(),
		"model":      s.transcriber.modelName(),
	})
}

func normalizeAudioMimeType(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "audio/mp4", "audio/x-m4a", "audio/m4a":
		return "audio/m4a"
	case "audio/aac", "audio/mpeg", "audio/mp3", "audio/wav", "audio/ogg", "audio/webm", "audio/flac", "audio/opus":
		return strings.ToLower(strings.TrimSpace(raw))
	default:
		return "audio/m4a"
	}
}

func migrate(db *sql.DB) error {
	_, err := db.Exec(`PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000;
	CREATE TABLE IF NOT EXISTS invite_codes(id TEXT PRIMARY KEY, code_hash TEXT NOT NULL UNIQUE, label TEXT NOT NULL DEFAULT '', max_activations INTEGER NOT NULL DEFAULT 1, activation_count INTEGER NOT NULL DEFAULT 0, expires_at_ms INTEGER, revoked_at_ms INTEGER, created_at_ms INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL);
	CREATE TABLE IF NOT EXISTS installations(id TEXT PRIMARY KEY, token_hash TEXT NOT NULL UNIQUE, invite_code_id TEXT, status TEXT NOT NULL DEFAULT 'active', app_platform TEXT NOT NULL, app_version TEXT NOT NULL, created_at_ms INTEGER NOT NULL, last_seen_at_ms INTEGER NOT NULL);
	CREATE TABLE IF NOT EXISTS rate_limit_counters(installation_id TEXT NOT NULL, bucket_start_ms INTEGER NOT NULL, bucket_seconds INTEGER NOT NULL, request_count INTEGER NOT NULL DEFAULT 0, updated_at_ms INTEGER NOT NULL, PRIMARY KEY(installation_id, bucket_start_ms, bucket_seconds));
	CREATE TABLE IF NOT EXISTS ai_runs(id TEXT PRIMARY KEY, installation_id TEXT, request_id TEXT NOT NULL UNIQUE, endpoint TEXT NOT NULL, provider TEXT NOT NULL DEFAULT '', model TEXT NOT NULL DEFAULT '', prompt_version TEXT NOT NULL DEFAULT 'v1', status TEXT NOT NULL, validation_status TEXT, input_tokens INTEGER, output_tokens INTEGER, latency_ms INTEGER, retry_count INTEGER NOT NULL DEFAULT 0, error_code TEXT, request_fingerprint TEXT, created_at_ms INTEGER NOT NULL, completed_at_ms INTEGER);
	CREATE TABLE IF NOT EXISTS course_packs(owner_key TEXT NOT NULL, id TEXT NOT NULL, name TEXT NOT NULL, exercises_json TEXT NOT NULL, created_at_ms INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL, last_used_at_ms INTEGER, usage_count INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(owner_key, id));
	CREATE INDEX IF NOT EXISTS course_packs_owner_used_idx ON course_packs(owner_key, COALESCE(last_used_at_ms, updated_at_ms) DESC);
	CREATE TABLE IF NOT EXISTS course_pack_covers(
      owner_key TEXT NOT NULL, pack_id TEXT NOT NULL, signature TEXT NOT NULL, photo BLOB NOT NULL,
      PRIMARY KEY(owner_key, pack_id)
    );
    CREATE TRIGGER IF NOT EXISTS delete_course_pack_cover AFTER DELETE ON course_packs
    BEGIN
      DELETE FROM course_pack_covers WHERE owner_key=OLD.owner_key AND pack_id=OLD.id;
    END;
    CREATE TABLE IF NOT EXISTS exercise_presets(owner_key TEXT NOT NULL, exercise_slug TEXT NOT NULL, load_kg REAL, sets INTEGER, rest_seconds INTEGER, updated_at_ms INTEGER NOT NULL, PRIMARY KEY(owner_key, exercise_slug));
	CREATE TABLE IF NOT EXISTS coach_chat_messages(owner_key TEXT NOT NULL, id TEXT NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL, mood TEXT NOT NULL DEFAULT '', extracted_memories_json TEXT NOT NULL DEFAULT '[]', created_at_ms INTEGER NOT NULL, PRIMARY KEY(owner_key, id));
	CREATE INDEX IF NOT EXISTS coach_chat_owner_time_idx ON coach_chat_messages(owner_key, created_at_ms ASC);
	CREATE TABLE IF NOT EXISTS coach_memories(owner_key TEXT NOT NULL, id TEXT NOT NULL, memory_type TEXT NOT NULL, content TEXT NOT NULL, source TEXT NOT NULL DEFAULT 'chat', confidence REAL NOT NULL DEFAULT 0.9, status TEXT NOT NULL DEFAULT 'confirmed', created_at_ms INTEGER NOT NULL, updated_at_ms INTEGER NOT NULL, PRIMARY KEY(owner_key, id));
	CREATE INDEX IF NOT EXISTS coach_memories_owner_updated_idx ON coach_memories(owner_key, updated_at_ms DESC);`)
	if err != nil {
		return err
	}
	if err := ensureColumn(db, "installations", "invite_code_id", "TEXT"); err != nil {
		return err
	}
	if err := ensureColumn(db, "exercise_presets", "rest_seconds", "INTEGER"); err != nil {
		return err
	}
	columns := map[string]string{
		"provider":            "TEXT NOT NULL DEFAULT ''",
		"model":               "TEXT NOT NULL DEFAULT ''",
		"prompt_version":      "TEXT NOT NULL DEFAULT 'v1'",
		"validation_status":   "TEXT",
		"input_tokens":        "INTEGER",
		"output_tokens":       "INTEGER",
		"retry_count":         "INTEGER NOT NULL DEFAULT 0",
		"error_code":          "TEXT",
		"request_fingerprint": "TEXT",
	}
	for name, definition := range columns {
		if err := ensureColumn(db, "ai_runs", name, definition); err != nil {
			return err
		}
	}
	return seedInviteCodes(db)
}

func seedInviteCodes(db *sql.DB) error {
	now := time.Now().UnixMilli()
	allowDemo := isDemoInviteEnabled()

	var codes []string
	if allowDemo {
		codes = append(codes, demoInviteCode)
	}
	if defaultCode := strings.TrimSpace(os.Getenv("DEFAULT_INVITE_CODE")); defaultCode != "" {
		codes = append(codes, defaultCode)
	}
	if extra := strings.TrimSpace(os.Getenv("INVITE_CODES")); extra != "" {
		for _, part := range strings.Split(extra, ",") {
			trimmed := strings.TrimSpace(part)
			if trimmed != "" {
				codes = append(codes, trimmed)
			}
		}
	}
	for _, code := range codes {
		codeHash := tokenHash(code)
		if !allowDemo && isDemoInviteCodeHash(codeHash) {
			continue
		}
		_, err := db.Exec(
			`INSERT OR IGNORE INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms)
			 VALUES(?,?,?,10000,0,?,?)`,
			"inv_"+codeHash[:12], codeHash, "seeded", now, now,
		)
		if err != nil {
			return fmt.Errorf("seed invite code: %w", err)
		}
	}

	// Only seed explicitly configured key hashes; existing DB rows remain usable untouched.
	var hashes []string
	if extraHashes := strings.TrimSpace(os.Getenv("INVITE_CODE_HASHES")); extraHashes != "" {
		for _, part := range strings.Split(extraHashes, ",") {
			h := strings.ToLower(strings.TrimSpace(part))
			if len(h) == 64 && isValidHex(h) {
				hashes = append(hashes, h)
			}
		}
	}
	for _, h := range hashes {
		if !allowDemo && isDemoInviteCodeHash(h) {
			continue
		}
		_, err := db.Exec(
			`INSERT OR IGNORE INTO invite_codes(id, code_hash, label, max_activations, activation_count, created_at_ms, updated_at_ms)
			 VALUES(?,?,?,10000,0,?,?)`,
			"inv_h_"+h[:12], h, "key", now, now,
		)
		if err != nil {
			return fmt.Errorf("seed invite code hash: %w", err)
		}
	}
	return nil
}

func isValidHex(s string) bool {
	_, err := hex.DecodeString(s)
	return err == nil
}

func ensureColumn(db *sql.DB, table, name, definition string) error {
	rows, err := db.Query("PRAGMA table_info(" + table + ")")
	if err != nil {
		return fmt.Errorf("inspect %s schema: %w", table, err)
	}
	found := false
	for rows.Next() {
		var cid int
		var columnName, columnType string
		var notNull, primaryKey int
		var defaultValue any
		if err := rows.Scan(&cid, &columnName, &columnType, &notNull, &defaultValue, &primaryKey); err != nil {
			rows.Close()
			return fmt.Errorf("read %s schema: %w", table, err)
		}
		if columnName == name {
			found = true
		}
	}
	if err := rows.Close(); err != nil {
		return fmt.Errorf("close %s schema rows: %w", table, err)
	}
	if found {
		return nil
	}
	if _, err := db.Exec("ALTER TABLE " + table + " ADD COLUMN " + name + " " + definition); err != nil {
		return fmt.Errorf("add %s.%s: %w", table, name, err)
	}
	return nil
}

func decodeJSON(w http.ResponseWriter, r *http.Request, destination any) bool {
	defer r.Body.Close()
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 262144))
	if err := decoder.Decode(destination); err != nil {
		writeError(w, http.StatusBadRequest, "invalid_json", "请求格式无效。", "", false)
		return false
	}
	return true
}
func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
func writeError(w http.ResponseWriter, status int, code, message, requestID string, retryable bool) {
	var response apiError
	response.Error.Code = code
	response.Error.Message = message
	response.Error.RequestID = requestID
	response.Error.Retryable = retryable
	writeJSON(w, status, response)
}
func cors(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Access-Control-Allow-Origin", "*")
		w.Header().Set("Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS")
		w.Header().Set("Access-Control-Allow-Headers", "Authorization, Content-Type, "+healthAIConsentHeader)
		if r.Method == http.MethodOptions {
			w.WriteHeader(http.StatusNoContent)
			return
		}
		next.ServeHTTP(w, r)
	})
}
func randomToken(bytes int) string {
	value := make([]byte, bytes)
	if _, err := rand.Read(value); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(value)
}
func tokenHash(token string) string {
	value := sha256.Sum256([]byte(token))
	return hex.EncodeToString(value[:])
}
func env(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}
func dir(path string) string {
	index := strings.LastIndex(path, "/")
	if index < 0 {
		return "."
	}
	return path[:index]
}
