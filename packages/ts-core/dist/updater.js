import { createHash } from 'node:crypto';
import { spawn } from 'node:child_process';
import { createWriteStream, existsSync, mkdirSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import path from 'node:path';
import { compareSemver } from './versioning.js';
export function parseSha256Sums(content) {
    const map = new Map();
    for (const raw of content.split(/\r?\n/)) {
        const line = raw.trim();
        if (!line)
            continue;
        const m = /^([a-fA-F0-9]{64})\s+\*?(.+)$/.exec(line);
        if (m) {
            map.set(m[2].trim(), m[1].toLowerCase());
        }
    }
    return map;
}
function normalizeLegacyArtifactMap(rawArtifacts) {
    const list = [];
    for (const [platformKey, kinds] of Object.entries(rawArtifacts)) {
        const [osPart = 'windows', archPart = 'x64'] = platformKey.split('-');
        for (const [kind, item] of Object.entries(kinds || {})) {
            if (!item || !item.url || !item.sha256)
                continue;
            list.push({
                os: osPart,
                arch: archPart,
                kind: kind === 'setup' ? (osPart === 'windows' ? 'nsis' : 'installer') : kind,
                name: item.name || path.basename(item.url),
                url: item.url,
                sha256: item.sha256.toLowerCase(),
                size: item.size,
            });
        }
    }
    return list;
}
export function parseUpdateFeedPayload(payload) {
    if (!payload || typeof payload !== 'object')
        return null;
    const obj = payload;
    // Canonical latest.json or legacy object feed
    if (typeof obj.version === 'string' && obj.artifacts && typeof obj.artifacts === 'object') {
        const artifacts = Array.isArray(obj.artifacts)
            ? obj.artifacts
            : normalizeLegacyArtifactMap(obj.artifacts);
        return {
            schema: typeof obj.schema === 'string' ? obj.schema : undefined,
            app: typeof obj.app === 'string' ? obj.app : undefined,
            channel: typeof obj.channel === 'string' ? obj.channel : 'stable',
            version: obj.version.replace(/^v/, ''),
            buildId: typeof obj.buildId === 'string' ? obj.buildId : undefined,
            publishedAt: typeof obj.publishedAt === 'string' ? obj.publishedAt : undefined,
            releaseNotesUrl: typeof obj.releaseNotesUrl === 'string' ? obj.releaseNotesUrl : undefined,
            notes: typeof obj.notes === 'string' ? obj.notes : undefined,
            artifacts,
        };
    }
    // GitHub Releases API shape
    if (typeof obj.tag_name === 'string' && Array.isArray(obj.assets)) {
        const version = obj.tag_name.replace(/^v/, '');
        const artifacts = [];
        for (const asset of obj.assets) {
            const name = String(asset.name || '');
            const url = String(asset.browser_download_url || '');
            if (!name || !url || name === 'latest.json' || /SHA256SUMS/i.test(name))
                continue;
            const lower = name.toLowerCase();
            const os = /win|\.exe$|\.msi$/.test(lower)
                ? 'windows'
                : /mac|darwin|\.dmg$/.test(lower)
                    ? 'macos'
                    : 'linux';
            const arch = /arm64|aarch64/.test(lower) ? 'arm64' : /x86|i686/.test(lower) ? 'x86' : 'x64';
            const kind = lower.endsWith('.msi')
                ? 'msi'
                : /setup.*\.exe$/.test(lower)
                    ? 'nsis'
                    : lower.endsWith('.dmg')
                        ? 'dmg'
                        : lower.endsWith('.appimage')
                            ? 'appimage'
                            : lower.endsWith('.zip')
                                ? 'zip'
                                : 'portable';
            artifacts.push({
                os,
                arch,
                kind,
                name,
                url,
                sha256: '',
                size: typeof asset.size === 'number' ? asset.size : undefined,
            });
        }
        return {
            channel: 'stable',
            version,
            publishedAt: typeof obj.published_at === 'string' ? obj.published_at : undefined,
            releaseNotesUrl: typeof obj.html_url === 'string' ? obj.html_url : undefined,
            artifacts,
        };
    }
    return null;
}
export function selectBestArtifact(artifacts, targetOs, targetArch) {
    const candidates = artifacts.filter((a) => a.os.toLowerCase() === targetOs && (a.arch.toLowerCase() === targetArch || a.arch === 'universal'));
    if (candidates.length === 0)
        return undefined;
    const order = targetOs === 'windows'
        ? ['nsis', 'msi', 'portable', 'zip', 'binary']
        : targetOs === 'macos'
            ? ['dmg', 'pkg', 'zip', 'tar.gz', 'binary']
            : ['appimage', 'deb', 'tar.gz', 'zip', 'binary'];
    candidates.sort((a, b) => {
        const ia = order.indexOf(a.kind.toLowerCase());
        const ib = order.indexOf(b.kind.toLowerCase());
        return (ia === -1 ? 99 : ia) - (ib === -1 ? 99 : ib);
    });
    return candidates[0];
}
export function managedUpgradeCommand(channel, opts) {
    switch (channel) {
        case 'winget':
            return opts.wingetId ? `winget upgrade --id ${opts.wingetId}` : 'winget upgrade';
        case 'msstore':
            return opts.msStoreUrl || 'Update via Microsoft Store Library';
        case 'homebrew':
            return opts.homebrewCask ? `brew upgrade --cask ${opts.homebrewCask}` : 'brew upgrade';
        case 'package_manager':
            return 'Update via your system package manager (apt/dnf/pacman/nix/flatpak)';
        case 'scoop':
            return `scoop update ${opts.repoSlug.split('/').pop() || ''}`.trim();
        case 'cargo':
            return `cargo install --locked ${opts.repoSlug.split('/').pop() || ''}`.trim();
        case 'npm':
            return `pnpm up -g ${opts.repoSlug.split('/').pop() || ''}`.trim();
        default:
            return undefined;
    }
}
export async function fetchFeedWithFallback(repoSlug, explicitFeedUrl) {
    const urls = [
        explicitFeedUrl,
        `https://github.com/${repoSlug}/releases/latest/download/latest.json`,
        `https://api.github.com/repos/${repoSlug}/releases/latest`,
    ].filter((u) => Boolean(u));
    for (const url of urls) {
        try {
            const res = await fetch(url, {
                headers: {
                    Accept: 'application/json',
                    'User-Agent': 'devcentr-app-essentials/0.1.0',
                },
                signal: AbortSignal.timeout(12_000),
            });
            if (!res.ok)
                continue;
            const json = (await res.json());
            const feed = parseUpdateFeedPayload(json);
            if (!feed)
                continue;
            // If GitHub API response omitted sha256 on assets, look for SHA256SUMS.txt asset.
            if (feed.artifacts.some((a) => !a.sha256) && Array.isArray(json.assets)) {
                const sumAsset = json.assets.find((a) => /^SHA256SUMS(\.txt)?$/i.test(String(a.name || '')));
                if (sumAsset?.browser_download_url) {
                    const sumRes = await fetch(String(sumAsset.browser_download_url), {
                        headers: { 'User-Agent': 'devcentr-app-essentials/0.1.0' },
                        signal: AbortSignal.timeout(10_000),
                    });
                    if (sumRes.ok) {
                        const sums = parseSha256Sums(await sumRes.text());
                        for (const artifact of feed.artifacts) {
                            const found = sums.get(artifact.name);
                            if (found)
                                artifact.sha256 = found;
                        }
                    }
                }
            }
            return feed;
        }
        catch {
            // Try next fallback URL.
        }
    }
    return null;
}
export async function downloadAndVerifyArtifact(artifact, stagingDir) {
    if (!artifact.sha256 || !/^[a-fA-F0-9]{64}$/.test(artifact.sha256)) {
        throw new Error(`Refusing update without valid SHA-256 checksum for ${artifact.name}`);
    }
    mkdirSync(stagingDir, { recursive: true });
    const finalPath = path.join(stagingDir, artifact.name);
    const partPath = `${finalPath}.part`;
    const res = await fetch(artifact.url, {
        headers: { 'User-Agent': 'devcentr-app-essentials/0.1.0' },
        signal: AbortSignal.timeout(120_000),
    });
    if (!res.ok || !res.body) {
        throw new Error(`Failed to download update (${res.status})`);
    }
    const hash = createHash('sha256');
    const out = createWriteStream(partPath);
    try {
        const reader = res.body.getReader();
        while (true) {
            const { done, value } = await reader.read();
            if (done)
                break;
            const buf = Buffer.from(value);
            hash.update(buf);
            out.write(buf);
        }
        await new Promise((resolve, reject) => {
            out.end(() => resolve());
            out.on('error', reject);
        });
    }
    catch (err) {
        try {
            out.close();
        }
        catch { }
        if (existsSync(partPath))
            unlinkSync(partPath);
        throw err;
    }
    const actual = hash.digest('hex').toLowerCase();
    if (actual !== artifact.sha256.toLowerCase()) {
        if (existsSync(partPath))
            unlinkSync(partPath);
        throw new Error(`SHA-256 mismatch for ${artifact.name}: expected ${artifact.sha256}, got ${actual}`);
    }
    if (existsSync(finalPath))
        unlinkSync(finalPath);
    renameSync(partPath, finalPath);
    return finalPath;
}
export function launchQuitFirstInstaller(opts) {
    mkdirSync(opts.stagingDir, { recursive: true });
    const ext = path.extname(opts.stagedPath).toLowerCase();
    if (process.platform === 'win32') {
        const scriptPath = path.join(opts.stagingDir, 'apply-once.ps1');
        const escapedStaged = opts.stagedPath.replace(/'/g, "''");
        const escapedTarget = opts.targetExe.replace(/'/g, "''");
        const argsList = (opts.extraInstallerArgs && opts.extraInstallerArgs.length > 0
            ? opts.extraInstallerArgs
            : ext === '.msi'
                ? ['/i', opts.stagedPath, '/passive', '/norestart']
                : ['/S'])
            .map((a) => `'${a.replace(/'/g, "''")}'`)
            .join(', ');
        const body = ext === '.zip'
            ? `$ErrorActionPreference = 'Stop'
$pidToWait = ${opts.currentPid}
for ($i = 0; $i -lt 120; $i++) {
  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 250
}
$dest = Split-Path -Parent '${escapedTarget}'
Expand-Archive -LiteralPath '${escapedStaged}' -DestinationPath $dest -Force
${opts.relaunchAfterInstall !== false ? `Start-Process -FilePath '${escapedTarget}'` : ''}
Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue
`
            : ext === '.msi'
                ? `$ErrorActionPreference = 'Stop'
$pidToWait = ${opts.currentPid}
for ($i = 0; $i -lt 120; $i++) {
  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 250
}
Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', '${escapedStaged}', '/passive', '/norestart') -Wait -WindowStyle Hidden
${opts.relaunchAfterInstall !== false ? `Start-Process -FilePath '${escapedTarget}'` : ''}
Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue
`
                : `$ErrorActionPreference = 'Stop'
$pidToWait = ${opts.currentPid}
for ($i = 0; $i -lt 120; $i++) {
  if (-not (Get-Process -Id $pidToWait -ErrorAction SilentlyContinue)) { break }
  Start-Sleep -Milliseconds 250
}
Start-Process -FilePath '${escapedStaged}' -ArgumentList @(${argsList}) -Wait -WindowStyle Hidden
${opts.relaunchAfterInstall !== false ? `if (Test-Path -LiteralPath '${escapedTarget}') { Start-Process -FilePath '${escapedTarget}' }` : ''}
Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue
`;
        writeFileSync(scriptPath, body, 'utf8');
        const child = spawn('powershell.exe', ['-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', scriptPath], { detached: true, stdio: 'ignore', windowsHide: true });
        child.unref();
        return;
    }
    // POSIX atomic binary / AppImage replacement after PID exits
    const scriptPath = path.join(opts.stagingDir, 'apply-once.sh');
    const script = `#!/bin/sh
PID_TO_WAIT=${opts.currentPid}
i=0
while kill -0 "$PID_TO_WAIT" 2>/dev/null && [ $i -lt 120 ]; do
  sleep 0.25
  i=$((i + 1))
done
if [ "${ext}" = ".appimage" ] || [ "${ext}" = "" ]; then
  chmod +x "${opts.stagedPath}"
  mv -f "${opts.stagedPath}" "${opts.targetExe}"
  ${opts.relaunchAfterInstall !== false ? `"${opts.targetExe}" >/dev/null 2>&1 &` : ''}
else
  ${process.platform === 'darwin' ? `open "${opts.stagedPath}"` : `xdg-open "${opts.stagedPath}" >/dev/null 2>&1 &`}
fi
rm -f "$0"
`;
    writeFileSync(scriptPath, script, { encoding: 'utf8', mode: 0o755 });
    const child = spawn('/bin/sh', [scriptPath], { detached: true, stdio: 'ignore' });
    child.unref();
}
export function isNewerVersion(candidate, current) {
    return compareSemver(candidate, current) > 0;
}
export function verifyLocalFileSha256(filePath, expectedHex) {
    const actual = createHash('sha256').update(readFileSync(filePath)).digest('hex').toLowerCase();
    return actual === expectedHex.toLowerCase();
}
