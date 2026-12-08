package appessentials

import (
	"os"
	"strings"
	"testing"
)

func TestRedactionAndManager(t *testing.T) {
	tmp := t.TempDir()
	mgr := NewManager(Config{
		AppID:     "demo-go",
		AppName:   "DemoGo",
		Version:   "0.1.0",
		RepoSlug:  "Desktop-Tooling/demo",
		LogsDir:   tmp,
		ConfigDir: tmp,
		DataDir:   tmp,
		ExtraFieldsProvider: func() map[string]string {
			return map[string]string{"API_TOKEN": "ghp_1234567890abcdef", "Mode": "tray"}
		},
	})
	snap := mgr.Snapshot()
	if !strings.Contains(snap.DebugReportMarkdown, "**API_TOKEN**: [REDACTED]") {
		t.Fatalf("expected secret redaction in report:\n%s", snap.DebugReportMarkdown)
	}
	if strings.Contains(snap.DebugReportMarkdown, "ghp_1234567890abcdef") {
		t.Fatalf("secret leaked")
	}
	dumpPath, err := mgr.ExportDebugDump()
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(dumpPath); err != nil {
		t.Fatal(err)
	}
}
