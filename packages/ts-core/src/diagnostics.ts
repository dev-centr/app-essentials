import { spawn, spawnSync } from 'node:child_process';
import { mkdirSync, writeFileSync } from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { redactKeyValue, redactText } from './redaction.js';

export interface DebugReportInput {
  appId: string;
  appName: string;
  version: string;
  buildId: string;
  commitSha?: string;
  triplet: string;
  toolkit: string;
  installChannel: string;
  updatePolicy: string;
  executablePath: string;
  configDir: string;
  dataDir: string;
  logsDir: string;
  logFilePath: string;
  daemonStatus: string;
  extraFields?: Record<string, string>;
  recentLogTail?: string[];
}

export function osSummary(): string {
  return `${os.type()} ${os.release()} (${os.arch()})`;
}

export function formatDebugReportMarkdown(input: DebugReportInput): string {
  const lines = [
    `# ${input.appName} Diagnostics`,
    '',
    `- **App**: ${input.appName} (\`${input.appId}\`)`,
    `- **Version**: v${input.version.replace(/^v/, '')} (\`${input.buildId}\`)`,
    ...(input.commitSha ? [`- **Commit**: \`${input.commitSha}\``] : []),
    `- **Platform**: ${osSummary()} / \`${input.triplet}\``,
    `- **Toolkit**: ${input.toolkit}`,
    `- **Install Channel**: \`${input.installChannel}\` (policy: \`${input.updatePolicy}\`)`,
    `- **Executable**: \`${redactText(input.executablePath)}\``,
    `- **Config Dir**: \`${redactText(input.configDir)}\``,
    `- **Data Dir**: \`${redactText(input.dataDir)}\``,
    `- **Log File**: \`${redactText(input.logFilePath)}\``,
    `- **Companion Daemon**: ${redactText(input.daemonStatus)}`,
  ];

  if (input.extraFields) {
    for (const [k, v] of Object.entries(input.extraFields)) {
      lines.push(`- **${k}**: ${redactKeyValue(k, v)}`);
    }
  }

  if (input.recentLogTail && input.recentLogTail.length > 0) {
    lines.push('', '## Recent Log Tail', '', '```text', ...input.recentLogTail.map(redactText), '```');
  }

  return lines.join('\n') + '\n';
}

export function exportDebugDumpFile(
  logsDir: string,
  appId: string,
  reportMarkdown: string,
  destinationPath?: string,
): string {
  const stamp = new Date().toISOString().replace(/[:.]/g, '-');
  const target =
    destinationPath ||
    path.join(logsDir, 'dumps', `${appId}-debug-${stamp}.txt`);
  mkdirSync(path.dirname(target), { recursive: true });
  writeFileSync(target, redactText(reportMarkdown), 'utf8');
  return target;
}

export function copyTextToClipboardSync(text: string): boolean {
  try {
    if (process.platform === 'win32') {
      const encoded = Buffer.from(text, 'utf16le').toString('base64');
      const ps = `[Console]::InputEncoding = [System.Text.Encoding]::UTF8; $t = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('${encoded}')); Set-Clipboard -Value $t`;
      const res = spawnSync(
        'powershell.exe',
        ['-NoProfile', '-NonInteractive', '-WindowStyle', 'Hidden', '-Command', ps],
        { windowsHide: true, stdio: 'ignore' },
      );
      return res.status === 0;
    }
    if (process.platform === 'darwin') {
      const res = spawnSync('pbcopy', [], { input: text, stdio: ['pipe', 'ignore', 'ignore'] });
      return res.status === 0;
    }
    for (const [cmd, args] of [
      ['wl-copy', []],
      ['xclip', ['-selection', 'clipboard']],
      ['xsel', ['--clipboard', '--input']],
    ] as const) {
      const res = spawnSync(cmd, [...args], { input: text, stdio: ['pipe', 'ignore', 'ignore'] });
      if (res.status === 0) return true;
    }
  } catch {
    return false;
  }
  return false;
}

export function openPathExternally(targetPath: string): boolean {
  try {
    if (process.platform === 'win32') {
      const child = spawn('explorer.exe', [targetPath], {
        detached: true,
        stdio: 'ignore',
        windowsHide: true,
      });
      child.unref();
      return true;
    }
    const opener = process.platform === 'darwin' ? 'open' : 'xdg-open';
    const child = spawn(opener, [targetPath], {
      detached: true,
      stdio: 'ignore',
      windowsHide: true,
    });
    child.unref();
    return true;
  } catch {
    return false;
  }
}
