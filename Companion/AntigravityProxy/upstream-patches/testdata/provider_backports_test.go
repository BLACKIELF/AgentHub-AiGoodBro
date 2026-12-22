package main

import (
	"fmt"
	"testing"
	"time"

	"github.com/router-for-me/CLIProxyAPI/v8/internal/runtime/executor/helps"
)

// Exercise the production gateway, provider backend, Claude SDK executor, and
// actual translators. The final upstream transport is fully synthetic/offline.
func TestClaudeTruncationThroughGateway(t *testing.T) {
	for _, format := range []string{"chat", "responses"} {
		for _, stream := range []bool{false, true} {
			for _, kind := range []string{"text", "tool", "tool_complete_json"} {
				for _, reason := range []string{"model_context_window_exceeded", "max_tokens"} {
					t.Run(fmt.Sprintf("%s/stream=%t/%s/%s", format, stream, kind, reason), func(t *testing.T) {
						body := claudeTruncationEvents(kind, reason)
						w, calls, p := syntheticClaudeGateway(t, format, stream, 200, body)
						if calls != 1 {
							t.Fatalf("upstream calls = %d, want 1", calls)
						}
						if w.Code != 200 {
							t.Fatalf("status = %d, want 200", w.Code)
						}
						rows, _ := p.snapshotsForProvider("claude")
						if len(rows) != 2 {
							t.Fatal("fixture lost its second eligible account")
						}
						for _, row := range rows {
							if row.InFlight != 0 || row.State != "ready" {
								t.Fatal("account lease or readiness changed")
							}
						}
						if format == "chat" {
							assertChatTruncation(t, w.Body.String(), stream, kind)
						} else {
							assertResponsesTruncation(t, w.Body.String(), stream, kind)
						}
					})
				}
			}
		}
	}
}

// Exercise the SDK helper used by the Antigravity executor on HTTP 429.
func TestStructuredRetryDelay(t *testing.T) {
	const retry = `"@type":"type.googleapis.com/google.rpc.RetryInfo"`
	const quota = `"@type":"type.googleapis.com/google.rpc.ErrorInfo"`
	for _, tc := range []struct {
		name, detail string
		want         time.Duration
	}{
		{"proto retry", retry + `,"retry_delay":"250s"`, 250 * time.Second},
		{"proto quota", quota + `,"metadata":{"quota_reset_delay":"5m"}`, 5 * time.Minute},
		{"canonical first", retry + `,"retryDelay":"17s","retry_delay":"40s"`, 17 * time.Second},
		{"malformed canonical", retry + `,"retryDelay":"invalid","retry_delay":"1.5s"`, 1500 * time.Millisecond},
		{"negative canonical", quota + `,"metadata":{"quotaResetDelay":"-1s","quota_reset_delay":"12s"}`, 12 * time.Second},
		{"zero preserved", retry + `,"retry_delay":"0s"`, 0},
		{"negative", retry + `,"retry_delay":"-1s"`, -1},
		{"non-string", retry + `,"retry_delay":0`, -1},
		{"wrong type", quota + `,"retry_delay":"30s"`, -1},
		{"invalid", quota + `,"metadata":{"quota_reset_delay":"bad"}`, -1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := helps.ParseRetryDelay([]byte(`{"error":{"details":[{` + tc.detail + `}]}}`))
			if tc.want < 0 {
				if err == nil || got != nil {
					t.Fatal("invalid hint accepted")
				}
			} else if err != nil || got == nil || *got != tc.want {
				t.Fatalf("unexpected retry hint %v, want %v", got, tc.want)
			}
		})
	}
}
