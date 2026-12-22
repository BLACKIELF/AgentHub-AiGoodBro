package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net"
	"net/http"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

const (
	magpieAGYOrigin   = "http://127.0.0.1:3425"
	magpieAGYProvider = "agy-cli"
	magpieAGYPrefix   = "/magpie/" + magpieAGYProvider + "/"
	magpieAGYModel    = "gemini-4-carbon"
	magpieAGYFull     = magpieAGYProvider + "/" + magpieAGYModel
	magpieAuthDomain  = "aigoodbro-magpie-agy-v1/"
	geminiModelPath   = "/v1beta/models/"
)

var magpieAGYPin = regexp.MustCompile(`^[a-f0-9]{16,64}$`)
var magpieGatewayKey = regexp.MustCompile(`^sk-magpie-key-[a-f0-9]{48}$`)

type magpieAGYGateway struct {
	client *http.Client
}

func newMagpieAGYGateway() *magpieAGYGateway {
	return &magpieAGYGateway{client: &http.Client{
		Transport: &http.Transport{
			// No environment/system proxy or credentials on this loopback hop.
			DialContext:            (&net.Dialer{Timeout: 2 * time.Second}).DialContext,
			DisableCompression:     true,
			IdleConnTimeout:        30 * time.Second,
			ResponseHeaderTimeout:  2 * time.Minute,
			MaxResponseHeaderBytes: 16 << 10,
		},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}
}

func magpieAGYClientKey(key, account string) string {
	mac := hmac.New(sha256.New, []byte(key))
	_, _ = io.WriteString(mac, magpieAuthDomain+account)
	return hex.EncodeToString(mac.Sum(nil))
}

func (g *gateway) serveMagpieAGY(w http.ResponseWriter, r *http.Request, clientKey string) {
	if r.URL.RawPath != "" || r.URL.ForceQuery || r.Header.Get("Upgrade") != "" ||
		!strings.HasPrefix(r.URL.Path, magpieAGYPrefix) {
		writeError(w, 404, "route_not_found")
		return
	}
	account, tail, ok := strings.Cut(strings.TrimPrefix(r.URL.Path, magpieAGYPrefix), "/")
	if !ok || !magpieAGYPin.MatchString(account) {
		writeError(w, 404, "route_not_found")
		return
	}
	if len(clientKey) != sha256.Size*2 || !magpieGatewayKey.MatchString(g.magpieKey) ||
		subtle.ConstantTimeCompare([]byte(clientKey), []byte(magpieAGYClientKey(g.magpieKey, account))) != 1 {
		writeError(w, 401, "unauthorized")
		return
	}
	path := "/" + tail
	listing := r.Method == http.MethodGet && (path == "/v1/models" || path == "/v1beta/models")
	action := ""
	if !listing {
		model, method, ok := strings.Cut(strings.TrimPrefix(path, geminiModelPath), ":")
		if r.Method != http.MethodPost || !strings.HasPrefix(path, geminiModelPath) || !ok ||
			(method != "generateContent" && method != "streamGenerateContent" && method != "countTokens") {
			writeError(w, 404, "route_not_found")
			return
		}
		if model != magpieAGYModel {
			writeError(w, 404, "model_unavailable")
			return
		}
		action = method
	}
	if r.URL.RawQuery != "" && (action != "streamGenerateContent" || r.URL.RawQuery != "alt=sse") {
		writeError(w, 400, "invalid_query")
		return
	}
	if g.magpie == nil {
		writeError(w, 503, "magpie_unavailable")
		return
	}
	select {
	case g.slots <- struct{}{}:
		defer func() { <-g.slots }()
	default:
		writeError(w, 503, "gateway_busy")
		return
	}
	var body []byte
	if !listing {
		var err error
		body, err = readBounded(r.Body, 16<<20)
		if err != nil {
			writeError(w, 413, "request_too_large")
			return
		}
		var object map[string]json.RawMessage
		if json.Unmarshal(body, &object) != nil || object == nil || object["model"] != nil {
			writeError(w, 400, "invalid_json")
			return
		}
	}
	bound, err := g.magpie.accountAvailable(r.Context(), account)
	if err != nil {
		writeError(w, 503, "magpie_unavailable")
		return
	}
	if !bound {
		writeError(w, 403, "magpie_account_unavailable")
		return
	}
	scoped, err := g.magpie.carbonScope(r.Context(), g.magpieKey)
	if err != nil {
		writeError(w, 503, "magpie_unavailable")
		return
	}
	if !scoped {
		writeError(w, 428, "magpie_scope_required")
		return
	}
	if listing {
		models, err := g.magpie.models(r.Context(), g.magpieKey)
		if err != nil {
			writeError(w, 503, "magpie_unavailable")
			return
		}
		writeModelListing(w, magpieAGYProvider, path, models)
		return
	}
	g.magpie.forward(w, r, g.magpieKey, account, action, body)
}

func (m *magpieAGYGateway) accountAvailable(ctx context.Context, account string) (bool, error) {
	var list struct {
		Object string `json:"object"`
		Data   []struct {
			ID       string `json:"id"`
			Provider string `json:"provider"`
			Kind     string `json:"kind"`
			On       bool   `json:"on"`
		} `json:"data"`
	}
	if err := m.readJSON(ctx, "/v1/magpie/accounts?provider="+magpieAGYProvider, "", &list); err != nil {
		return false, err
	}
	if list.Object != "list" || list.Data == nil {
		return false, errors.New("invalid_magpie_inventory")
	}
	found := 0
	available := false
	for _, row := range list.Data {
		if row.ID == account && row.Provider == magpieAGYProvider {
			found++
			available = row.Kind == "account" && row.On
		}
	}
	return found == 1 && available, nil
}

// Account pinning alone still permits a configured fallback model on the same
// account. Magpie enforces a managed key's model scope on actual candidates.
func (m *magpieAGYGateway) carbonScope(ctx context.Context, key string) (bool, error) {
	var scope struct {
		HeldTo []string `json:"heldTo"`
		Models []string `json:"models"`
	}
	if err := m.readJSON(ctx, "/v1/magpie/limit", key, &scope); err != nil {
		return false, err
	}
	return slices.Contains(scope.HeldTo, "models") && len(scope.Models) == 1 && scope.Models[0] == magpieAGYFull, nil
}

func (m *magpieAGYGateway) models(ctx context.Context, key string) ([]string, error) {
	var list struct {
		Object string `json:"object"`
		Data   []struct {
			ID string `json:"id"`
		} `json:"data"`
	}
	if err := m.readJSON(ctx, "/v1/models", key, &list); err != nil {
		return nil, err
	}
	if list.Object != "list" || list.Data == nil {
		return nil, errors.New("invalid_magpie_catalog")
	}
	for _, row := range list.Data {
		if row.ID == magpieAGYFull {
			return []string{magpieAGYModel}, nil
		}
	}
	return nil, nil
}

func (m *magpieAGYGateway) readJSON(ctx context.Context, path, key string, destination any) error {
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, magpieAGYOrigin+path, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Accept", "application/json")
	if key != "" {
		req.Header.Set("Authorization", "Bearer "+key)
	}
	resp, err := m.client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK || !magpieContentType(resp, "application/json") {
		return errors.New("invalid_magpie_response")
	}
	data, err := readBounded(resp.Body, 4<<20)
	if err != nil {
		return err
	}
	return json.Unmarshal(data, destination)
}

func (m *magpieAGYGateway) forward(w http.ResponseWriter, incoming *http.Request, key, account, action string, body []byte) {
	ctx, cancel := context.WithTimeout(incoming.Context(), 15*time.Minute)
	defer cancel()
	stream := action == "streamGenerateContent"
	endpoint := magpieAGYOrigin + geminiModelPath + magpieAGYFull + ":" + action
	responseType := "application/json"
	if stream {
		endpoint += "?alt=sse"
		responseType = "text/event-stream"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body))
	if err != nil {
		writeError(w, 502, "magpie_request_failed")
		return
	}
	// Construct headers from scratch and disable replay of inference bodies.
	req.GetBody = nil
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Accept", responseType)
	req.Header.Set("Authorization", "Bearer "+key)
	req.Header.Set("X-Magpie-Account", magpieAGYProvider+"/"+account)
	resp, err := m.client.Do(req)
	if err != nil {
		writeError(w, 503, "magpie_unavailable")
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		writeMagpieResponseError(w, resp)
		return
	}
	if !magpieContentType(resp, responseType) {
		writeError(w, 502, "invalid_magpie_response")
		return
	}
	if stream {
		streamMagpieResponse(w, resp.Body)
		return
	}
	data, err := readBounded(resp.Body, 16<<20)
	if err != nil || !json.Valid(data) {
		writeError(w, 502, "invalid_magpie_response")
		return
	}
	w.Header().Set("Content-Type", responseType)
	_, _ = w.Write(data)
}

func magpieContentType(resp *http.Response, expected string) bool {
	mediaType, _, err := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	encoding := resp.Header.Get("Content-Encoding")
	return err == nil && mediaType == expected && (encoding == "" || strings.EqualFold(encoding, "identity"))
}

func writeMagpieResponseError(w http.ResponseWriter, resp *http.Response) {
	status := resp.StatusCode
	if status < 400 || status > 599 {
		writeError(w, 502, "invalid_magpie_response")
		return
	}
	if status == 429 || status == 503 {
		if retry, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && retry >= 0 && retry <= 86400 {
			w.Header().Set("Retry-After", strconv.Itoa(retry))
		} else if deadline, err := http.ParseTime(resp.Header.Get("Retry-After")); err == nil {
			w.Header().Set("Retry-After", deadline.UTC().Format(http.TimeFormat))
		}
	}
	if strings.EqualFold(resp.Header.Get("X-Should-Retry"), "false") {
		w.Header().Set("X-Should-Retry", "false")
	}
	writeError(w, status, "magpie_request_failed")
}

func streamMagpieResponse(w http.ResponseWriter, body io.Reader) {
	stream := bufio.NewReader(body)
	if _, err := stream.Peek(1); err != nil {
		writeError(w, 502, "invalid_magpie_stream")
		return
	}
	w.Header().Set("Content-Type", "text/event-stream")
	writer := magpieStreamWriter{response: w, controller: http.NewResponseController(w)}
	if _, err := io.Copy(writer, stream); err != nil {
		// The HTTP handler aborts a truncated stream without changing or replaying it.
		panic(http.ErrAbortHandler)
	}
}

type magpieStreamWriter struct {
	response   http.ResponseWriter
	controller *http.ResponseController
}

func (w magpieStreamWriter) Write(data []byte) (int, error) {
	_ = w.controller.SetWriteDeadline(time.Now().Add(30 * time.Second))
	n, err := w.response.Write(data)
	if err == nil {
		err = w.controller.Flush()
	}
	return n, err
}
