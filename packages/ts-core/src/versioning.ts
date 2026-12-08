import os from 'node:os';
import path from 'node:path';
import type { InstallChannel, UpdatePolicy } from './types.js';

export interface ParsedSemver {
  major: number;
  minor: number;
  patch: number;
  prerelease: string;
}

export function parseSemver(raw: string): ParsedSemver | null {
  const trimmed = raw.trim().replace(/^v/i, '');
  const noBuild = trimmed.split('+')[0] ?? '';
  const dashIdx = noBuild.indexOf('-');
  const core = dashIdx >= 0 ? noBuild.slice(0, dashIdx) : noBuild;
  const prerelease = dashIdx >= 0 ? noBuild.slice(dashIdx + 1) : '';
  const parts = core.split('.');
  if (parts.length !== 3) return null;
  const nums = parts.map((p) => Number.parseInt(p, 10));
  if (nums.some((n) => !Number.isFinite(n) || n < 0 || String(n).length === 0)) return null;
  return { major: nums[0], minor: nums[1], patch: nums[2], prerelease };
}

export function compareSemver(aRaw: string, bRaw: string): number {
  const a = parseSemver(aRaw);
  const b = parseSemver(bRaw);
  if (!a || !b) {
    return aRaw.localeCompare(bRaw);
  }
  if (a.major !== b.major) return a.major - b.major;
  if (a.minor !== b.minor) return a.minor - b.minor;
  if (a.patch !== b.patch) return a.patch - b.patch;
  if (!a.prerelease && !b.prerelease) return 0;
  if (!a.prerelease) return 1;
  if (!b.prerelease) return -1;
  return a.prerelease.localeCompare(b.prerelease);
}

export function normalizeEnvPrefix(appId: string): string {
  return appId
    .replace(/[^a-zA-Z0-9]+/g, '_')
    .replace(/^_+|_+$/g, '')
    .toUpperCase();
}

export function readUpdatePolicy(appId: string, configPolicy?: string): UpdatePolicy {
  const prefix = normalizeEnvPrefix(appId);
  const candidates = [
    process.env[`${prefix}_UPDATE_POLICY`],
    process.env[`${prefix}_DISABLE_AUTO_UPDATE`] === '1' ||
    process.env[`${prefix}_DISABLE_AUTO_UPDATE`] === 'true'
      ? 'disabled'
      : undefined,
    process.env.DEVCENTR_UPDATE_POLICY,
    configPolicy,
  ];
  for (const raw of candidates) {
    if (!raw) continue;
    const norm = raw.trim().toLowerCase();
    if (norm === 'disabled' || norm === 'off' || norm === 'none') return 'disabled';
    if (norm === 'notify_only' || norm === 'notify' || norm === 'manual') return 'notify_only';
    if (norm === 'auto' || norm === 'enabled') return 'auto';
  }
  return 'auto';
}

export function currentTriplet(): { os: 'windows' | 'macos' | 'linux'; arch: 'x64' | 'arm64' | 'x86'; triplet: string } {
  const plat =
    process.platform === 'win32' ? 'windows' : process.platform === 'darwin' ? 'macos' : 'linux';
  const arch =
    process.arch === 'arm64' ? 'arm64' : process.arch === 'ia32' ? 'x86' : 'x64';
  return { os: plat, arch, triplet: `${plat}-${arch}` };
}

export function detectInstallChannel(
  exePath: string = process.execPath,
  env: NodeJS.ProcessEnv = process.env,
): InstallChannel {
  const override = env.DEVCENTR_INSTALL_CHANNEL?.trim().toLowerCase();
  if (override) {
    const allowed: InstallChannel[] = [
      'direct',
      'winget',
      'msstore',
      'homebrew',
      'package_manager',
      'scoop',
      'cargo',
      'npm',
      'dev',
    ];
    if (allowed.includes(override as InstallChannel)) {
      return override as InstallChannel;
    }
  }

  const lower = path.resolve(exePath).toLowerCase().replace(/\\/g, '/');
  if (lower.includes('/windowsapps/')) return 'msstore';
  if (lower.includes('/winget/packages/') || lower.includes('/microsoft/winget/')) return 'winget';
  if (lower.includes('/scoop/apps/')) return 'scoop';
  if (lower.includes('/opt/homebrew/') || lower.includes('/usr/local/cellar/') || lower.includes('/home/linuxbrew/'))
    return 'homebrew';
  if (lower.includes('/.cargo/bin/')) return 'cargo';
  if (lower.includes('/node_modules/')) return 'npm';
  if (
    lower.startsWith('/usr/bin/') ||
    lower.startsWith('/usr/lib/') ||
    lower.includes('/.nix-profile/') ||
    lower.startsWith('/nix/store/') ||
    lower.includes('/snap/') ||
    lower.includes('/flatpak/')
  ) {
    return 'package_manager';
  }
  if (
    lower.includes('/target/debug/') ||
    lower.includes('/target/release/') ||
    lower.includes('/.dub/') ||
    lower.includes('/dist-electron/') ||
    lower.includes('electron.exe') ||
    lower.endsWith('/electron') ||
    lower.endsWith('/node.exe') ||
    lower.endsWith('/node')
  ) {
    return 'dev';
  }
  return 'direct';
}

export function defaultAppDirs(appId: string, appName: string): {
  logsDir: string;
  configDir: string;
  dataDir: string;
} {
  const home = os.homedir();
  if (process.platform === 'win32') {
    const localAppData = process.env.LOCALAPPDATA || path.join(home, 'AppData', 'Local');
    const roamingAppData = process.env.APPDATA || path.join(home, 'AppData', 'Roaming');
    const dirName = appName || appId;
    return {
      logsDir: path.join(localAppData, dirName, 'logs'),
      configDir: path.join(roamingAppData, dirName),
      dataDir: path.join(localAppData, dirName),
    };
  }
  if (process.platform === 'darwin') {
    const dirName = appName || appId;
    return {
      logsDir: path.join(home, 'Library', 'Logs', dirName),
      configDir: path.join(home, 'Library', 'Application Support', dirName),
      dataDir: path.join(home, 'Library', 'Application Support', dirName),
    };
  }
  const stateHome = process.env.XDG_STATE_HOME || path.join(home, '.local', 'state');
  const configHome = process.env.XDG_CONFIG_HOME || path.join(home, '.config');
  const dataHome = process.env.XDG_DATA_HOME || path.join(home, '.local', 'share');
  return {
    logsDir: path.join(stateHome, appId, 'logs'),
    configDir: path.join(configHome, appId),
    dataDir: path.join(dataHome, appId),
  };
}
