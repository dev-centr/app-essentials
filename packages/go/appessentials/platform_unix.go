//go:build !windows

package appessentials

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
)

func setHiddenCmdAttrs(cmd *exec.Cmd) {}

func copyClipboardHidden(text string) bool {
	if runtime.GOOS == "darwin" {
		cmd := exec.Command("pbcopy")
		cmd.Stdin = strings.NewReader(text)
		return cmd.Run() == nil
	}
	for _, c := range [][]string{{"wl-copy"}, {"xclip", "-selection", "clipboard"}, {"xsel", "--clipboard", "--input"}} {
		cmd := exec.Command(c[0], c[1:]...)
		cmd.Stdin = strings.NewReader(text)
		if cmd.Run() == nil {
			return true
		}
	}
	return false
}

func openPathHidden(target string) bool {
	prog := "xdg-open"
	if runtime.GOOS == "darwin" {
		prog = "open"
	}
	return exec.Command(prog, target).Start() == nil
}

func launchInstallerHidden(stagedPath, targetExe, stagingDir string) error {
	shPath := filepath.Join(stagingDir, "apply-once.sh")
	body := fmt.Sprintf("#!/bin/sh\ni=0\nwhile kill -0 %d 2>/dev/null && [ $i -lt 120 ]; do sleep 0.25; i=$((i+1)); done\nchmod +x %q && mv -f %q %q\n%q >/dev/null 2>&1 &\nrm -f \"$0\"\n",
		os.Getpid(), stagedPath, stagedPath, targetExe, targetExe)
	if err := os.WriteFile(shPath, []byte(body), 0o755); err != nil {
		return err
	}
	return exec.Command("/bin/sh", shPath).Start()
}
