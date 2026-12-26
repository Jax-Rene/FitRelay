package main

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"
)

func newInstallTestServer(t *testing.T, clock *time.Time) *server {
	t.Helper()
	db, err := sql.Open("sqlite", filepath.Join(t.TempDir(), "test.db"))
	if err != nil {
		t.Fatalf("open sqlite: %v", err)
	}
	t.Cleanup(func() { _ = db.Close() })
	if err := migrate(db); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	s := &server{db: db}
	if clock != nil {
		s.installLimiter.now = func() time.Time { return *clock }
	}
	return s
}

func doInstallRequest(handler http.Handler, remoteAddr string, headers map[string][]string, inviteCode string) *httptest.ResponseRecorder {
	body, _ := json.Marshal(map[string]string{
		"invite_code": inviteCode,
		"platform":    "android",
		"app_version": "1.0.0",
	})
	req := httptest.NewRequest(http.MethodPost, "/v1/installations", bytes.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.RemoteAddr = remoteAddr
	for k, vals := range headers {
		for _, v := range vals {
			req.Header.Add(k, v)
		}
	}
	rec := httptest.NewRecorder()
	handler.ServeHTTP(rec, req)
	return rec
}

func TestInstallRateLimitWindowResetAndIsolation(t *testing.T) {
	t.Setenv("DEFAULT_INVITE_CODE", "TEST-INVITE-001")
	t.Setenv("INSTALLATION_REQUESTS_PER_HOUR", "2")
	t.Setenv("TRUST_PROXY_HEADERS", "")

	now := time.Date(2026, 12, 26, 10, 0, 0, 0, time.UTC)
	s := newInstallTestServer(t, &now)
	handler := s.routes()

	rec1 := doInstallRequest(handler, "198.51.100.10:1111", nil, "TEST-INVITE-001")
	if rec1.Code != http.StatusCreated {
		t.Fatalf("first install status = %d, want 201", rec1.Code)
	}
	var created struct {
		AccessToken string `json:"access_token"`
	}
	if err := json.Unmarshal(rec1.Body.Bytes(), &created); err != nil || created.AccessToken == "" {
		t.Fatalf("decode access_token failed: err=%v body=%s", err, rec1.Body.String())
	}

	// Same peer IP with a different ephemeral port shares the bucket.
	rec2 := doInstallRequest(handler, "198.51.100.10:2222", nil, "TEST-INVITE-001")
	if rec2.Code != http.StatusCreated {
		t.Fatalf("second install status = %d, want 201", rec2.Code)
	}

	now = now.Add(15 * time.Minute)
	rec3 := doInstallRequest(handler, "198.51.100.10:3333", nil, "TEST-INVITE-001")
	if rec3.Code != http.StatusTooManyRequests {
		t.Fatalf("third install status = %d, want 429", rec3.Code)
	}
	if got := rec3.Header().Get("Retry-After"); got != "2700" {
		t.Fatalf("Retry-After = %q, want 2700", got)
	}
	var errResp apiError
	if err := json.Unmarshal(rec3.Body.Bytes(), &errResp); err != nil {
		t.Fatalf("decode 429 response: %v", err)
	}
	if errResp.Error.Code != "rate_limited" || !errResp.Error.Retryable || !strings.Contains(errResp.Error.Message, "频繁") {
		t.Fatalf("unexpected 429 body: %+v", errResp)
	}

	// /healthz and authenticated routes remain unaffected by the installation limiter.
	healthReq := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	healthReq.RemoteAddr = "198.51.100.10:4444"
	healthRec := httptest.NewRecorder()
	handler.ServeHTTP(healthRec, healthReq)
	if healthRec.Code != http.StatusOK {
		t.Fatalf("healthz status = %d, want 200", healthRec.Code)
	}

	greetReq := httptest.NewRequest(http.MethodPost, "/v1/coach/greeting", strings.NewReader(`{"local_hour":10}`))
	greetReq.RemoteAddr = "198.51.100.10:4445"
	greetReq.Header.Set("Authorization", "Bearer "+created.AccessToken)
	greetRec := httptest.NewRecorder()
	handler.ServeHTTP(greetRec, greetReq)
	if greetRec.Code != http.StatusOK {
		t.Fatalf("authenticated greeting status = %d, want 200", greetRec.Code)
	}

	// Just before window expiry, Retry-After rounds up to 1 second.
	now = now.Add(44*time.Minute + 59*time.Second + 500*time.Millisecond)
	rec4 := doInstallRequest(handler, "198.51.100.10:5555", nil, "TEST-INVITE-001")
	if rec4.Code != http.StatusTooManyRequests || rec4.Header().Get("Retry-After") != "1" {
		t.Fatalf("pre-reset status=%d Retry-After=%q, want 429 and 1", rec4.Code, rec4.Header().Get("Retry-After"))
	}

	// Once the hourly window expires, the counter resets.
	now = now.Add(500 * time.Millisecond)
	rec5 := doInstallRequest(handler, "198.51.100.10:6666", nil, "TEST-INVITE-001")
	if rec5.Code != http.StatusCreated {
		t.Fatalf("post-reset status = %d, want 201", rec5.Code)
	}
}

func TestInstallRateLimitPeersAndProxyHeaders(t *testing.T) {
	t.Setenv("DEFAULT_INVITE_CODE", "TEST-INVITE-001")
	t.Setenv("INSTALLATION_REQUESTS_PER_HOUR", "1")

	t.Run("ignores forwarding headers by default and isolates different peers", func(t *testing.T) {
		t.Setenv("TRUST_PROXY_HEADERS", "")
		now := time.Date(2026, 12, 26, 11, 0, 0, 0, time.UTC)
		s := newInstallTestServer(t, &now)
		handler := s.routes()

		r1 := doInstallRequest(handler, "198.51.100.10:1001", map[string][]string{
			"X-Forwarded-For": {"203.0.113.1"},
			"X-Real-IP":       {"203.0.113.1"},
		}, "TEST-INVITE-001")
		if r1.Code != http.StatusCreated {
			t.Fatalf("peer A first status = %d, want 201", r1.Code)
		}

		// Changing spoofed headers must not bypass limit for the same RemoteAddr host.
		r2 := doInstallRequest(handler, "198.51.100.10:1002", map[string][]string{
			"X-Forwarded-For": {"203.0.113.2"},
			"X-Real-IP":       {"203.0.113.3"},
		}, "TEST-INVITE-001")
		if r2.Code != http.StatusTooManyRequests {
			t.Fatalf("peer A second with spoofed headers status = %d, want 429", r2.Code)
		}

		// A different peer IP has its own independent quota.
		r3 := doInstallRequest(handler, "198.51.100.20:1003", nil, "TEST-INVITE-001")
		if r3.Code != http.StatusCreated {
			t.Fatalf("peer B first status = %d, want 201", r3.Code)
		}
	})

	t.Run("uses last valid X-Forwarded-For IP only when TRUST_PROXY_HEADERS=true", func(t *testing.T) {
		t.Setenv("TRUST_PROXY_HEADERS", "true")
		now := time.Date(2026, 12, 26, 12, 0, 0, 0, time.UTC)
		s := newInstallTestServer(t, &now)
		handler := s.routes()

		// Spoofed prefix followed by Caddy-appended client IP.
		r1 := doInstallRequest(handler, "172.18.0.1:40001", map[string][]string{
			"X-Forwarded-For": {"198.51.100.1, 203.0.113.10"},
		}, "TEST-INVITE-001")
		if r1.Code != http.StatusCreated {
			t.Fatalf("client 1 first status = %d, want 201", r1.Code)
		}

		// Attacker varies spoofed prefix while Caddy appends the same client IP.
		r2 := doInstallRequest(handler, "172.18.0.1:40002", map[string][]string{
			"X-Forwarded-For": {"198.51.100.2", "203.0.113.10"},
		}, "TEST-INVITE-001")
		if r2.Code != http.StatusTooManyRequests {
			t.Fatalf("client 1 second with different spoofed prefix status = %d, want 429", r2.Code)
		}

		// Different client behind the same Caddy proxy gets its own quota.
		r3 := doInstallRequest(handler, "172.18.0.1:40003", map[string][]string{
			"X-Forwarded-For": {"198.51.100.1, 203.0.113.11"},
		}, "TEST-INVITE-001")
		if r3.Code != http.StatusCreated {
			t.Fatalf("client 2 first status = %d, want 201", r3.Code)
		}

		// Invalid X-Forwarded-For falls back to RemoteAddr host.
		r4 := doInstallRequest(handler, "172.18.0.1:40004", map[string][]string{
			"X-Forwarded-For": {"not-an-ip"},
		}, "TEST-INVITE-001")
		if r4.Code != http.StatusCreated {
			t.Fatalf("fallback first status = %d, want 201", r4.Code)
		}
		r5 := doInstallRequest(handler, "172.18.0.1:40005", map[string][]string{
			"X-Forwarded-For": {"still-not-an-ip"},
		}, "TEST-INVITE-001")
		if r5.Code != http.StatusTooManyRequests {
			t.Fatalf("fallback second status = %d, want 429", r5.Code)
		}
	})
}

func TestInstallRateLimitDefaultAndBounds(t *testing.T) {
	t.Run("defaults to 30 requests per hour", func(t *testing.T) {
		t.Setenv("DEFAULT_INVITE_CODE", "TEST-INVITE-001")
		t.Setenv("INSTALLATION_REQUESTS_PER_HOUR", "")
		t.Setenv("TRUST_PROXY_HEADERS", "")
		now := time.Date(2026, 12, 26, 13, 0, 0, 0, time.UTC)
		s := newInstallTestServer(t, &now)
		handler := s.routes()

		for i := 0; i < defaultInstallRequestsPerHour; i++ {
			rec := doInstallRequest(handler, "198.51.100.30:2000", nil, "TEST-INVITE-001")
			if rec.Code != http.StatusCreated {
				t.Fatalf("request %d status = %d, want 201", i+1, rec.Code)
			}
		}
		rec := doInstallRequest(handler, "198.51.100.30:2000", nil, "TEST-INVITE-001")
		if rec.Code != http.StatusTooManyRequests {
			t.Fatalf("request 31 status = %d, want 429", rec.Code)
		}
		if got, err := strconv.Atoi(rec.Header().Get("Retry-After")); err != nil || got != 3600 {
			t.Fatalf("Retry-After = %q, want 3600", rec.Header().Get("Retry-After"))
		}
	})

	t.Run("enforces fixed key bound and purges expired entries", func(t *testing.T) {
		now := time.Date(2026, 12, 26, 14, 0, 0, 0, time.UTC)
		limiter := &installRateLimiter{
			now:     func() time.Time { return now },
			window:  time.Hour,
			maxKeys: 3,
		}
		for i, key := range []string{"10.0.0.1", "10.0.0.2", "10.0.0.3"} {
			now = now.Add(time.Duration(i) * time.Minute)
			if ok, _ := limiter.allow(key, 5); !ok {
				t.Fatalf("expected %s allowed", key)
			}
		}
		now = now.Add(time.Minute)
		if ok, _ := limiter.allow("10.0.0.4", 5); !ok {
			t.Fatalf("expected 10.0.0.4 allowed")
		}
		if len(limiter.entries) != 3 {
			t.Fatalf("entries len = %d, want 3", len(limiter.entries))
		}
		if _, exists := limiter.entries["10.0.0.1"]; exists {
			t.Fatalf("expected oldest entry 10.0.0.1 to be evicted")
		}

		// After window expiry, expired entries are purged on next call.
		now = now.Add(2 * time.Hour)
		if ok, _ := limiter.allow("10.0.0.5", 5); !ok {
			t.Fatalf("expected 10.0.0.5 allowed")
		}
		if len(limiter.entries) != 1 {
			t.Fatalf("entries len after purge = %d, want 1", len(limiter.entries))
		}
	})

	t.Run("is concurrency-safe", func(t *testing.T) {
		now := time.Date(2026, 12, 26, 15, 0, 0, 0, time.UTC)
		limiter := &installRateLimiter{
			now:    func() time.Time { return now },
			window: time.Hour,
		}
		const limit = 30
		const total = 60
		var wg sync.WaitGroup
		var mu sync.Mutex
		allowedCount := 0
		for i := 0; i < total; i++ {
			wg.Add(1)
			go func() {
				defer wg.Done()
				if ok, _ := limiter.allow("203.0.113.50", limit); ok {
					mu.Lock()
					allowedCount++
					mu.Unlock()
				}
			}()
		}
		wg.Wait()
		if allowedCount != limit {
			t.Fatalf("concurrent allowed = %d, want %d", allowedCount, limit)
		}
	})
}

func TestDemoStatusGating(t *testing.T) {
	s := newInstallTestServer(t, nil)
	handler := s.routes()

	cases := []struct {
		name       string
		allowDemo  string
		appEnv     string
		env        string
		wantStatus int
	}{
		{name: "disabled by default", allowDemo: "", appEnv: "", env: "", wantStatus: http.StatusNotFound},
		{name: "disabled when false", allowDemo: "false", appEnv: "", env: "", wantStatus: http.StatusNotFound},
		{name: "disabled in APP_ENV=production even if flag set", allowDemo: "true", appEnv: "production", env: "", wantStatus: http.StatusNotFound},
		{name: "disabled in ENV=prod even if flag set", allowDemo: "true", appEnv: "", env: "prod", wantStatus: http.StatusNotFound},
		{name: "enabled in non-production when ALLOW_DEMO_INVITE=true", allowDemo: "true", appEnv: "development", env: "", wantStatus: http.StatusOK},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			t.Setenv("ALLOW_DEMO_INVITE", tc.allowDemo)
			t.Setenv("APP_ENV", tc.appEnv)
			t.Setenv("GO_ENV", "")
			t.Setenv("ENV", tc.env)

			if got, want := isDemoInviteEnabled(), tc.wantStatus == http.StatusOK; got != want {
				t.Fatalf("demo invite support = %v, want %v", got, want)
			}
			req := httptest.NewRequest(http.MethodGet, "/demo", nil)
			rec := httptest.NewRecorder()
			handler.ServeHTTP(rec, req)
			if rec.Code != tc.wantStatus {
				t.Fatalf("GET /demo status = %d, want %d", rec.Code, tc.wantStatus)
			}
			body := rec.Body.String()
			if tc.wantStatus == http.StatusNotFound {
				if strings.Contains(body, "安装记录") || strings.Contains(body, "计划引擎") {
					t.Fatalf("disabled /demo leaked status content: %s", body)
				}
			} else if !strings.Contains(body, "安装记录") || !strings.Contains(body, "计划引擎") {
				t.Fatalf("enabled /demo missing expected status content")
			}

			// /healthz always stays available.
			hRec := httptest.NewRecorder()
			handler.ServeHTTP(hRec, httptest.NewRequest(http.MethodGet, "/healthz", nil))
			if hRec.Code != http.StatusOK {
				t.Fatalf("GET /healthz status = %d, want 200", hRec.Code)
			}
		})
	}
}
