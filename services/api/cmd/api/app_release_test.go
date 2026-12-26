package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"testing"
)

func clearAppVersionEnvOverrides(t *testing.T) {
	t.Helper()
	for _, key := range []string{
		"LATEST_ANDROID_VERSION_CODE",
		"LATEST_ANDROID_VERSION_NAME",
		"LATEST_ANDROID_APK_URL",
		"LATEST_ANDROID_NOTES",
	} {
		t.Setenv(key, "")
	}
}

func TestAppVersionArtifactsCompatibility(t *testing.T) {
	const (
		arm64SHA  = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
		armv7SHA  = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
		x8664SHA  = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
		armv7URL  = "https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-armeabi-v7a.apk"
		x8664URL  = "https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-x86_64.apk"
		latestURL = "https://github.com/Jax-Rene/FitRelay/releases/download/latest-dev/FitRelay-latest.apk"
	)

	for _, tc := range []struct {
		name               string
		legacy, missingAPK bool
	}{
		{"all_architectures", false, false},
		{"legacy_arm64_only", true, false},
		{"fallback_preserves_other_architectures", false, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			clearAppVersionEnvOverrides(t)
			tmp := t.TempDir()
			manifestPath := filepath.Join(tmp, "release-manifest.json")
			apkPath := filepath.Join(tmp, "FitRelay-latest.apk")
			if !tc.missingAPK {
				if err := os.WriteFile(apkPath, []byte("fake-arm64-apk"), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			// Use the wire format independently of the API structs, so tag changes are caught.
			want := map[string]any{
				"version_code": 2042, "version_name": "1.0.42", "commit": "abc1234",
				"published_at": "2026-12-26T10:00:00Z", "release_notes": "支持多架构更新",
				"apk_size_bytes": 123456, "apk_sha256": arm64SHA,
				"download_url": "https://fitrelay-api.test/v1/app/download", "fallback_url": latestURL,
			}
			if !tc.legacy {
				want["artifacts"] = map[string]any{
					"armeabi-v7a": map[string]any{
						"version_code": 1042, "apk_size_bytes": 111111, "apk_sha256": armv7SHA, "download_url": armv7URL,
					},
					"x86_64": map[string]any{
						"version_code": 4042, "apk_size_bytes": 222222, "apk_sha256": x8664SHA, "download_url": x8664URL,
					},
				}
			}
			input, err := json.Marshal(want)
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(manifestPath, input, 0o644); err != nil {
				t.Fatal(err)
			}
			t.Setenv("APP_RELEASE_MANIFEST_PATH", manifestPath)
			t.Setenv("APP_APK_PATH", apkPath)
			_, handler := testServer(t)
			resp := httptest.NewRecorder()
			handler.ServeHTTP(resp, httptest.NewRequest(http.MethodGet, "/v1/app/version", nil))
			if resp.Code != http.StatusOK || resp.Header().Get("Cache-Control") != "no-store" {
				t.Fatalf("unexpected release response: status=%d headers=%v", resp.Code, resp.Header())
			}
			if tc.missingAPK {
				want["download_url"] = latestURL
			}
			expected, err := json.Marshal(want)
			if err != nil {
				t.Fatal(err)
			}
			var received, expectedObject map[string]any
			if err := json.Unmarshal(resp.Body.Bytes(), &received); err != nil {
				t.Fatal(err)
			}
			if err := json.Unmarshal(expected, &expectedObject); err != nil {
				t.Fatal(err)
			}
			if !reflect.DeepEqual(received, expectedObject) {
				t.Fatalf("want %s, got %s", expected, resp.Body.String())
			}
		})
	}
}
