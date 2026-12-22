package patches

import (
	"bytes"
	"encoding/json"
	"os/exec"
	"strings"
	"testing"
)

// Only these assertions require the reviewed SDK. The isolated adapter
// contains package main alone, so this test cannot invoke itself.
func TestReviewedProviderSDK(t *testing.T) {
	tests := []string{"TestClaudeTruncationThroughGateway", "TestStructuredRetryDelay"}
	cmd := exec.CommandContext(t.Context(), "python3", "go.py", "--build-root", t.TempDir(),
		"test", "-mod=readonly", "-race", "-count=1", "-json", "-run", "^("+strings.Join(tests, "|")+")$", ".")
	cmd.Dir = ".."
	output, err := cmd.Output()
	if err != nil {
		t.Fatalf("isolated provider SDK tests failed: %v (run python3 go.py test -race -v ./... for details)", err)
	}
	passed := map[string]bool{}
	for _, line := range bytes.Split(output, []byte{'\n'}) {
		var event struct{ Action, Test string }
		if json.Unmarshal(line, &event) == nil && event.Action == "pass" {
			passed[event.Test] = true
		}
	}
	for _, name := range tests {
		if !passed[name] {
			t.Fatalf("missing successful SDK assertion: %s", name)
		}
		t.Logf("verified %s", name)
	}
}
