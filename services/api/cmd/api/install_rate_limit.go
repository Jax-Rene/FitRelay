package main

import (
	"net"
	"net/http"
	"net/netip"
	"os"
	"strings"
	"sync"
	"time"
)

const (
	defaultInstallRequestsPerHour = 30
	defaultInstallRateMaxKeys     = 4096
)

type installRateEntry struct {
	count   int
	resetAt time.Time
}

// installRateLimiter enforces a bounded per-source hourly quota in memory.
type installRateLimiter struct {
	mu          sync.Mutex
	entries     map[string]installRateEntry
	lastCleanup time.Time
	now         func() time.Time
	window      time.Duration
	maxKeys     int
}

func (l *installRateLimiter) allow(key string, limit int) (bool, int) {
	if limit <= 0 {
		return true, 0
	}
	now, window, maxKeys := time.Now(), l.window, l.maxKeys
	if l.now != nil {
		now = l.now()
	}
	if window <= 0 {
		window = time.Hour
	}
	if maxKeys <= 0 {
		maxKeys = defaultInstallRateMaxKeys
	}
	l.mu.Lock()
	defer l.mu.Unlock()
	if l.entries == nil {
		l.entries = make(map[string]installRateEntry)
		l.lastCleanup = now
	}
	if now.Sub(l.lastCleanup) >= window {
		l.purgeExpiredLocked(now)
	}
	if entry, ok := l.entries[key]; ok && now.Before(entry.resetAt) {
		if entry.count >= limit {
			secs := int((entry.resetAt.Sub(now) + time.Second - 1) / time.Second)
			return false, max(secs, 1)
		}
		entry.count++
		l.entries[key] = entry
		return true, 0
	}
	if len(l.entries) >= maxKeys {
		l.purgeExpiredLocked(now)
		if len(l.entries) >= maxKeys {
			var oldestKey string
			var oldestReset time.Time
			for k, entry := range l.entries {
				if oldestReset.IsZero() || entry.resetAt.Before(oldestReset) {
					oldestKey, oldestReset = k, entry.resetAt
				}
			}
			delete(l.entries, oldestKey)
		}
	}
	l.entries[key] = installRateEntry{count: 1, resetAt: now.Add(window)}
	return true, 0
}

func (l *installRateLimiter) purgeExpiredLocked(now time.Time) {
	for k, entry := range l.entries {
		if !now.Before(entry.resetAt) {
			delete(l.entries, k)
		}
	}
	l.lastCleanup = now
}

func installSourceKey(r *http.Request) string {
	if strings.EqualFold(strings.TrimSpace(os.Getenv("TRUST_PROXY_HEADERS")), "true") {
		// Caddy appends the immediate client IP at the end of X-Forwarded-For.
		headers := r.Header.Values("X-Forwarded-For")
		for i := len(headers) - 1; i >= 0; i-- {
			parts := strings.Split(headers[i], ",")
			for j := len(parts) - 1; j >= 0; j-- {
				if addr, err := netip.ParseAddr(strings.TrimSpace(parts[j])); err == nil {
					return addr.WithZone("").Unmap().String()
				}
			}
		}
	}
	host := strings.TrimSpace(r.RemoteAddr)
	if h, _, err := net.SplitHostPort(host); err == nil {
		host = strings.TrimSpace(h)
	}
	if addr, err := netip.ParseAddr(host); err == nil {
		return addr.WithZone("").Unmap().String()
	}
	if host == "" {
		return "unknown"
	}
	return host
}
