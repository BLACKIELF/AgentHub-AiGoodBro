package main

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

const (
	testMagpiePin    = "bcde1234bcde1234"
	testMagpieBase   = magpieAGYPrefix + testMagpiePin
	testMagpieModel  = testMagpieBase + geminiModelPath + magpieAGYModel
	testMagpieBody   = `{"contents":[{"role":"user","parts":[{"text":"fixture"}]}]}`
	testMagpieResult = `{"candidates":[{"content":{"parts":[{"text":"fixture output"}]}}]}`
	testMagpieList   = `{"object":"list","data":[{"id":"bcde1234bcde1234","provider":"agy-cli","kind":"account","on":true}]}`
	testMagpieKey    = "sk-magpie-key-" + "0123456789abcdef" + "0123456789abcdef" + "0123456789abcdef"
	testMagpieClient = "776e00abe11465a3070a1e4d976efcc25b92e09ee4031b62a6a8a04d038df4e1"
	testMagpieScope  = `{"limited":false,"heldTo":["models"],"models":["agy-cli/gemini-4-carbon"]}`
)

func magpieTestGateway(transport roundTripFunc) *gateway {
	g := testGateway(nil, nil)
	g.magpie = newMagpieAGYGateway()
	g.magpieKey = testMagpieKey
	g.magpie.client.Transport = transport
	return g
}

func magpieRequest(method, path, body string) *http.Request {
	req := httptest.NewRequest(method, "http://127.0.0.1:18081"+path, strings.NewReader(body))
	req.RemoteAddr = "127.0.0.1:9"
	req.Header.Set("Authorization", "Bearer "+testMagpieClient)
	return req
}

func magpieTestResponse(status int, mediaType, body string) *http.Response {
	return &http.Response{StatusCode: status, Header: http.Header{"Content-Type": {mediaType}},
		Body: io.NopCloser(strings.NewReader(body))}
}

func checkMagpieAccountLookup(t *testing.T, req *http.Request) {
	t.Helper()
	if req.Method != http.MethodGet || req.URL.String() != magpieAGYOrigin+"/v1/magpie/accounts?provider=agy-cli" {
		t.Fatalf("unexpected Magpie account request: %s %s", req.Method, req.URL.Path)
	}
	if len(req.Header) != 1 || req.Header.Get("Accept") != "application/json" {
		t.Fatal("the Magpie account check forwarded client headers")
	}
}

func checkMagpieScopeLookup(t *testing.T, req *http.Request) {
	t.Helper()
	if req.Method != http.MethodGet || req.URL.String() != magpieAGYOrigin+"/v1/magpie/limit" ||
		len(req.Header) != 2 || req.Header.Get("Accept") != "application/json" ||
		req.Header.Get("Authorization") != "Bearer "+testMagpieKey {
		t.Fatal("scope proof did not use the configured managed key")
	}
}

func TestMagpieAGYUsesOnlyPinnedAccountAndModel(t *testing.T) {
	for _, action := range []string{"generateContent", "countTokens"} {
		t.Run(action, func(t *testing.T) {
			calls := 0
			g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
				calls++
				if calls == 1 {
					checkMagpieAccountLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieList), nil
				}
				if calls == 2 {
					checkMagpieScopeLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieScope), nil
				}
				if calls != 3 || req.Method != http.MethodPost ||
					req.URL.String() != magpieAGYOrigin+geminiModelPath+magpieAGYFull+":"+action {
					t.Fatalf("wrong Magpie request or fallback: %d %s %s", calls, req.Method, req.URL.Path)
				}
				if len(req.Header) != 4 || req.Header.Get("X-Magpie-Account") != "agy-cli/"+testMagpiePin ||
					req.Header.Get("Content-Type") != "application/json" || req.Header.Get("Accept") != "application/json" ||
					req.Header.Get("Authorization") != "Bearer "+testMagpieKey ||
					req.GetBody != nil {
					t.Fatal("outgoing request was not independently constructed or was replayable")
				}
				payload, err := io.ReadAll(req.Body)
				if err != nil || string(payload) != testMagpieBody {
					t.Fatal("Gemini body was changed")
				}
				resp := magpieTestResponse(200, "application/json; charset=utf-8", testMagpieResult)
				resp.Header.Set("X-Magpie-Account", "private-response-marker")
				resp.Header.Set("Set-Cookie", "private-response-marker")
				return resp, nil
			})
			req := magpieRequest(http.MethodPost, testMagpieModel+":"+action, testMagpieBody)
			req.Header.Set("X-Api-Key", testMagpieClient)
			req.Header.Set("X-Goog-Api-Key", testMagpieClient)
			req.Header.Set("X-Magpie-Account", "untrusted-selector")
			req.Header.Set("X-Magpie-Session", "untrusted-session")
			req.Header.Set("X-AiGoodBro-Magpie-Key", "untrusted-key")
			req.Header.Set("Cookie", "untrusted-cookie")
			w := httptest.NewRecorder()
			g.ServeHTTP(w, req)
			if calls != 3 || w.Code != 200 || w.Body.String() != testMagpieResult ||
				w.Header().Get("Set-Cookie") != "" || w.Header().Get("X-Magpie-Account") != "" {
				t.Fatalf("wrong local response: calls %d status %d", calls, w.Code)
			}
		})
	}
}

func TestMagpieAGYListsOnlyCarbonFromItsProvider(t *testing.T) {
	for _, path := range []string{"/v1/models", "/v1beta/models"} {
		t.Run(path, func(t *testing.T) {
			calls := 0
			g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
				calls++
				switch calls {
				case 1:
					checkMagpieAccountLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieList), nil
				case 2:
					checkMagpieScopeLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieScope), nil
				case 3:
					if req.Method != http.MethodGet || req.URL.String() != magpieAGYOrigin+"/v1/models" ||
						req.Header.Get("Authorization") != "Bearer "+testMagpieKey {
						t.Fatalf("wrong model discovery target: %s %s", req.Method, req.URL.Path)
					}
					return magpieTestResponse(200, "application/json", `{"object":"list","data":[
						{"id":"agy-cli/gemini-4-carbon"},{"id":"agy-cli/gemini-4-neon"},
						{"id":"unqualified-fixture"},{"id":"other/gemini-4-carbon"}]}`), nil
				default:
					t.Fatal("unexpected request or fallback")
					return nil, nil
				}
			})
			w := httptest.NewRecorder()
			g.ServeHTTP(w, magpieRequest(http.MethodGet, testMagpieBase+path, ""))
			listing := w.Body.String()
			if calls != 3 || w.Code != 200 || !strings.Contains(listing, magpieAGYModel) ||
				strings.Contains(listing, "neon") || strings.Contains(listing, "fixture") ||
				strings.Contains(listing, "other/") || strings.Contains(listing, testMagpiePin) {
				t.Fatalf("unexpected local model listing: calls %d status %d", calls, w.Code)
			}
		})
	}
}

func TestMagpieAGYRejectsInvalidRequestsBeforeUpstream(t *testing.T) {
	g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
		t.Fatal("request escaped the explicit Magpie route")
		return nil, nil
	})
	for _, tc := range []struct {
		name, path, body, mutate string
		status                   int
	}{
		{"no authorization", testMagpieModel + ":generateContent", testMagpieBody, "authority", 401},
		{"browser origin", testMagpieModel + ":generateContent", testMagpieBody, "browser", 403},
		{"remote address", testMagpieModel + ":generateContent", testMagpieBody, "remote", 403},
		{"wrong host", testMagpieModel + ":generateContent", testMagpieBody, "host", 403},
		{"empty pin", magpieAGYPrefix + geminiModelPath + magpieAGYModel + ":generateContent", testMagpieBody, "", 404},
		{"other provider", "/magpie/codex/" + testMagpiePin + geminiModelPath + magpieAGYModel + ":generateContent", testMagpieBody, "", 404},
		{"escaped pin", magpieAGYPrefix + "%62" + testMagpiePin[1:] + geminiModelPath + magpieAGYModel + ":generateContent", testMagpieBody, "", 404},
		{"escaped separators", testMagpieBase + "%2Fv1beta/models/" + magpieAGYModel + ":generateContent", testMagpieBody, "", 404},
		{"admin path", testMagpieBase + "/v1/magpie/admin/accounts", testMagpieBody, "", 404},
		{"foreign model", testMagpieBase + geminiModelPath + "other/" + magpieAGYModel + ":generateContent", testMagpieBody, "", 404},
		{"Neon model", testMagpieBase + geminiModelPath + "gemini-4-neon:generateContent", testMagpieBody, "", 404},
		{"auto model", testMagpieBase + geminiModelPath + "auto/agy:generateContent", testMagpieBody, "", 404},
		{"key query", testMagpieModel + ":streamGenerateContent?alt=sse&key=synthetic", testMagpieBody, "", 400},
		{"body model override", testMagpieModel + ":generateContent", `{"model":"auto"}`, "", 400},
		{"JSON array", testMagpieModel + ":generateContent", `[]`, "", 400},
		{"size limit", testMagpieModel + ":generateContent", strings.Repeat(" ", 16<<20+1), "", 413},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := magpieRequest(http.MethodPost, tc.path, tc.body)
			switch tc.mutate {
			case "authority":
				req.Header.Del("Authorization")
			case "browser":
				req.Header.Set("Origin", "http://127.0.0.1:18081")
			case "remote":
				req.RemoteAddr = "192.0.2.1:9"
			case "host":
				req.Host = "localhost:18081"
			}
			w := httptest.NewRecorder()
			g.ServeHTTP(w, req)
			if w.Code != tc.status {
				t.Fatalf("status %d, want %d", w.Code, tc.status)
			}
		})
	}
}

func TestMagpieAGYRequiresOneEnabledSubscription(t *testing.T) {
	for name, list := range map[string]string{
		"missing":  `{"object":"list","data":[]}`,
		"disabled": strings.Replace(testMagpieList, "true", "false", 1),
		"API key":  strings.Replace(testMagpieList, "\"account\"", "\"key\"", 1),
		"mismatch": strings.Replace(testMagpieList, "agy-cli", "antigravity", 1),
		"duplicate": `{"object":"list","data":[{"id":"bcde1234bcde1234","provider":"agy-cli","kind":"account","on":true},
			{"id":"bcde1234bcde1234","provider":"agy-cli","kind":"account","on":true}]}`,
	} {
		t.Run(name, func(t *testing.T) {
			calls := 0
			g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
				calls++
				checkMagpieAccountLookup(t, req)
				return magpieTestResponse(200, "application/json", list), nil
			})
			w := httptest.NewRecorder()
			g.ServeHTTP(w, magpieRequest(http.MethodPost, testMagpieModel+":generateContent", testMagpieBody))
			if calls != 1 || w.Code != 403 || strings.Contains(w.Body.String(), testMagpiePin) {
				t.Fatalf("unbound request was not refused: calls %d status %d", calls, w.Code)
			}
		})
	}
}

func TestMagpieAGYRequiresExactPrivateModelScope(t *testing.T) {
	t.Run("public header never supplies the key", func(t *testing.T) {
		g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
			t.Fatal("a caller supplied the missing private key")
			return nil, nil
		})
		g.magpieKey = ""
		req := magpieRequest(http.MethodPost, testMagpieModel+":generateContent", testMagpieBody)
		req.Header.Set("X-AiGoodBro-Magpie-Key", testMagpieKey)
		w := httptest.NewRecorder()
		g.ServeHTTP(w, req)
		if w.Code != http.StatusUnauthorized || !strings.Contains(w.Body.String(), "unauthorized") {
			t.Fatalf("missing private key should refuse the client, got %d", w.Code)
		}
	})

	for name, scope := range map[string]string{
		"unrestricted": `{"limited":false}`,
		"wrong scope":  `{"heldTo":["accounts"],"models":["agy-cli/gemini-4-carbon"]}`,
		"wildcard":     `{"heldTo":["models"],"models":["agy-cli/*"]}`,
		"extra model":  `{"heldTo":["models"],"models":["agy-cli/gemini-4-carbon","agy-cli/gemini-4-neon"]}`,
		"same suffix":  `{"heldTo":["models"],"models":["other/gemini-4-carbon"]}`,
	} {
		t.Run(name, func(t *testing.T) {
			calls := 0
			g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
				calls++
				if calls == 1 {
					checkMagpieAccountLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieList), nil
				}
				if calls != 2 {
					t.Fatal("inference tried with an insufficient scope")
				}
				checkMagpieScopeLookup(t, req)
				return magpieTestResponse(200, "application/json", scope), nil
			})
			w := httptest.NewRecorder()
			g.ServeHTTP(w, magpieRequest(http.MethodPost, testMagpieModel+":generateContent", testMagpieBody))
			if calls != 2 || w.Code != http.StatusPreconditionRequired || strings.Contains(w.Body.String(), testMagpieKey) {
				t.Fatalf("insufficient scope did not fail closed: calls %d status %d", calls, w.Code)
			}
		})
	}
}

func TestMagpieAGYClientKeyIsScopedToAccountAndRoute(t *testing.T) {
	if magpieAGYClientKey(testMagpieKey, testMagpiePin) != testMagpieClient {
		t.Fatal("account key derivation differs from the HMAC test vector")
	}
	g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
		t.Fatal("an unauthorized client reached Magpie")
		return nil, nil
	})
	g.pool = readyPool(1)
	otherAccount := magpieAGYPrefix + "8765432187654321" + geminiModelPath + magpieAGYModel + ":generateContent"
	for _, tc := range []struct {
		name   string
		method string
		path   string
		key    string
		status int
	}{
		{"legacy key cannot use Magpie", http.MethodPost, testMagpieModel + ":generateContent", testKey, 401},
		{"legacy key cannot discover Magpie models", http.MethodGet, testMagpieBase + "/v1/models", testKey, 401},
		{"account A key cannot use account B", http.MethodPost, otherAccount, testMagpieClient, 401},
		{"manual managed key is never the client credential", http.MethodPost, testMagpieModel + ":generateContent", testMagpieKey, 401},
		{"Magpie key cannot use legacy gateway", http.MethodGet, "/providers/antigravity/v1/models", testMagpieClient, 401},
		{"legacy key still uses legacy gateway", http.MethodGet, "/providers/antigravity/v1/models", testKey, 200},
	} {
		t.Run(tc.name, func(t *testing.T) {
			req := magpieRequest(tc.method, tc.path, testMagpieBody)
			req.Header.Set("Authorization", "Bearer "+tc.key)
			w := httptest.NewRecorder()
			g.ServeHTTP(w, req)
			if w.Code != tc.status {
				t.Fatalf("status %d, want %d", w.Code, tc.status)
			}
		})
	}
}

func TestMagpieAGYStartupValidatesOptionalKey(t *testing.T) {
	s := startup{SchemaVersion: 1, ClientKey: testKey}
	if err := s.validate(); err != nil {
		t.Fatal("legacy startup stopped working")
	}
	s.MagpieKey = testMagpieKey
	if err := s.validate(); err != nil {
		t.Fatal("generated Magpie key shape was rejected")
	}
	for _, key := range []string{testMagpieKey + "0", "unmanaged", testMagpieKey[:len(testMagpieKey)-1] + "z", testMagpieKey + "\n"} {
		s.MagpieKey = key
		if err := s.validate(); err == nil || err.Error() != "invalid_startup" {
			t.Fatal("invalid key should produce only a generic startup error")
		}
	}
}

func TestMagpieAGYPreservesStreamAndFlushesBeforeEOF(t *testing.T) {
	w := httptest.NewRecorder()
	first, second := "data: {\"candidates\":[]}\n\n", "data: {\"usageMetadata\":{}}\n\n"
	calls := 0
	g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
		calls++
		if calls == 1 {
			checkMagpieAccountLookup(t, req)
			return magpieTestResponse(200, "application/json", testMagpieList), nil
		}
		if calls == 2 {
			checkMagpieScopeLookup(t, req)
			return magpieTestResponse(200, "application/json", testMagpieScope), nil
		}
		if calls != 3 || req.URL.String() != magpieAGYOrigin+geminiModelPath+magpieAGYFull+":streamGenerateContent?alt=sse" ||
			req.Header.Get("Accept") != "text/event-stream" || req.Header.Get("X-Magpie-Account") != "agy-cli/"+testMagpiePin ||
			req.Header.Get("Authorization") != "Bearer "+testMagpieKey {
			t.Fatal("unexpected stream request or fallback")
		}
		resp := magpieTestResponse(200, "text/event-stream", "")
		var reads int
		resp.Body = io.NopCloser(magpieReader(func(p []byte) (int, error) {
			reads++
			switch reads {
			case 1:
				return copy(p, first), nil
			case 2:
				if !w.Flushed || w.Body.String() != first {
					t.Fatal("the first SSE frame was held until a later frame")
				}
				return copy(p, second), nil
			default:
				return 0, io.EOF
			}
		}))
		return resp, nil
	})
	g.ServeHTTP(w, magpieRequest(http.MethodPost, testMagpieModel+":streamGenerateContent?alt=sse", testMagpieBody))
	if calls != 3 || w.Code != 200 || w.Body.String() != first+second {
		t.Fatalf("stream was not preserved: calls %d status %d", calls, w.Code)
	}
}

type magpieReader func([]byte) (int, error)

func (f magpieReader) Read(p []byte) (int, error) { return f(p) }

func TestMagpieAGYAbortsAnInterruptedStream(t *testing.T) {
	for _, name := range []string{"client cancellation", "upstream read failure"} {
		t.Run(name, func(t *testing.T) {
			const first = "data: {\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"partial\"}]}}]}\n\n"
			forceFailure := make(chan struct{})
			upstreamReadError := make(chan error, 1)
			var inferenceCalls atomic.Int32
			g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
				switch req.URL.Path {
				case "/v1/magpie/accounts":
					checkMagpieAccountLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieList), nil
				case "/v1/magpie/limit":
					checkMagpieScopeLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieScope), nil
				case geminiModelPath + magpieAGYFull + ":streamGenerateContent":
					inferenceCalls.Add(1)
				default:
					t.Error("an interrupted stream used an unexpected upstream route")
					return nil, errors.New("unexpected fixture route")
				}
				firstRead := true
				resp := magpieTestResponse(http.StatusOK, "text/event-stream", "")
				resp.Body = io.NopCloser(magpieReader(func(p []byte) (int, error) {
					if firstRead {
						firstRead = false
						return copy(p, first), nil
					}
					var err error
					select {
					case <-req.Context().Done():
						err = req.Context().Err()
					case <-forceFailure:
						err = io.ErrUnexpectedEOF
					}
					upstreamReadError <- err
					return 0, err
				}))
				return resp, nil
			})
			server := httptest.NewUnstartedServer(g)
			g.host = server.Listener.Addr().String()
			server.Start()
			defer server.Close()

			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer cancel()
			req, err := http.NewRequestWithContext(ctx, http.MethodPost,
				server.URL+testMagpieModel+":streamGenerateContent", strings.NewReader(testMagpieBody))
			if err != nil {
				t.Fatal(err)
			}
			req.Header.Set("Authorization", "Bearer "+testMagpieClient)
			resp, err := server.Client().Do(req)
			if err != nil {
				t.Fatal(err)
			}
			defer resp.Body.Close()
			got := make([]byte, len(first))
			if resp.StatusCode != http.StatusOK {
				t.Fatalf("stream failed before its first frame: %d", resp.StatusCode)
			}
			if _, err := io.ReadFull(resp.Body, got); err != nil || string(got) != first {
				t.Fatalf("first SSE frame was not delivered intact: %v", err)
			}

			expected := io.ErrUnexpectedEOF
			if name == "client cancellation" {
				expected = context.Canceled
				cancel()
			} else {
				close(forceFailure)
			}
			select {
			case err := <-upstreamReadError:
				if !errors.Is(err, expected) {
					t.Fatalf("wrong upstream termination: %v, want %v", err, expected)
				}
			case <-time.After(5 * time.Second):
				t.Fatal("upstream streaming request was not interrupted")
			}

			if body, err := io.ReadAll(resp.Body); len(body) != 0 ||
				(!errors.Is(err, io.ErrUnexpectedEOF) && !errors.Is(err, expected)) {
				t.Fatalf("partial SSE looked complete or acquired additional data: %d bytes, %v", len(body), err)
			}
			if calls := inferenceCalls.Load(); calls != 1 {
				t.Fatalf("interrupted stream was replayed: %d upstream inference requests", calls)
			}
		})
	}
}

func TestMagpieAGYDoesNotReplayOrExposeErrors(t *testing.T) {
	for _, tc := range []struct {
		name, retry    string
		upstream, want int
	}{
		{"offline", "1", 0, 503},
		{"redirect", "", 307, 502},
		{"rate limit", "45", 429, 429},
		{"server offline", "45", 503, 503},
		{"vendor forbidden", "", 403, 403},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			g := magpieTestGateway(func(req *http.Request) (*http.Response, error) {
				calls++
				if calls == 1 {
					checkMagpieAccountLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieList), nil
				}
				if calls == 2 {
					checkMagpieScopeLookup(t, req)
					return magpieTestResponse(200, "application/json", testMagpieScope), nil
				}
				if calls != 3 || req.URL.Host != "127.0.0.1:3425" || req.Method != http.MethodPost {
					t.Fatal("redirect, credential fallback, or retry escaped")
				}
				if tc.upstream == 0 {
					return nil, errors.New("private-error-marker")
				}
				resp := magpieTestResponse(tc.upstream, "application/json", "private-error-marker")
				resp.Header.Set("Retry-After", "45")
				resp.Header.Set("Location", "http://redirect.invalid/")
				resp.Header.Set("X-Should-Retry", "false")
				return resp, nil
			})
			w := httptest.NewRecorder()
			g.ServeHTTP(w, magpieRequest(http.MethodPost, testMagpieModel+":streamGenerateContent", testMagpieBody))
			if calls != 3 || w.Code != tc.want || w.Header().Get("Retry-After") != tc.retry ||
				w.Header().Get("Location") != "" || strings.Contains(w.Body.String(), "private-error-marker") {
				t.Fatalf("wrong failure: calls %d status %d", calls, w.Code)
			}
			if tc.upstream >= 400 && w.Header().Get("X-Should-Retry") != "false" {
				t.Fatal("the safe retry prohibition was dropped")
			}
		})
	}
}
