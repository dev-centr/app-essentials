//go:build windows

package appessentials

import (
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

func setHiddenCmdAttrs(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow:    true,
		CreationFlags: 0x08000000, // CREATE_NO_WINDOW
	}
}

func copyClipboardHidden(text string) bool {
	cmd := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-WindowStyle", "Hidden", "-Command",
		"$t = [Console]::In.ReadToEnd(); Set-Clipboard -Value $t")
	cmd.Stdin = strings.NewReader(text)
	setHiddenCmdAttrs(cmd)
	return cmd.Run() == nil
}

func openPathHidden(target string) bool {
	cmd := exec.Command("explorer.exe", target)
	setHiddenCmdAttrs(cmd)
	return cmd.Start() == nil
}

func launchInstallerHidden(stagedPath, targetExe, stagingDir string) error {
	psPath := filepath.Join(stagingDir, "apply-once.ps1")
	q := func(s string) string { return "'" + strings.ReplaceAll(s, "'", "''") + "'" }
	ext := strings.ToLower(filepath.Ext(stagedPath))
	body := fmt.Sprintf("$pidToWait = %d\nfor ($i=0; $i -lt 120; $i++) { if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }; Start-Sleep -Milliseconds 250 }\n", os.Getpid())
	if ext == ".zip" {
		body += fmt.Sprintf("$dest = Split-Path -Parent %s\nExpand-Archive -LiteralPath %s -DestinationPath $dest -Force\n", q(targetExe), q(stagedPath))
	} else {
		body += fmt.Sprintf("Start-Process -FilePath %s -ArgumentList @('/S') -Wait -WindowStyle Hidden\n", q(stagedPath))
	}
	body += fmt.Sprintf("if (Test-Path -LiteralPath %s) { Start-Process -FilePath %s }\n", q(targetExe), q(targetExe))
	body += "Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue\n"
	if err := os.WriteFile(psPath, []byte(body), 0o644); err != nil {
		return err
	}
	cmd := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", psPath)
	cmd.SysProcAttr = &syscall.SysProcAttr{
		HideWindow:    true,
		CreationFlags: 0x08000000 | 0x00000200,
	}
	return cmd.Start()
}
