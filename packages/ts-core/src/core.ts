import path from 'node:path';
import {
  copyTextToClipboardSync,
  exportDebugDumpFile,
  formatDebugReportMarkdown,
  openPathExternally,
  osSummary,
} from './diagnostics.js';
import { RotatingLogger, type LogLevel } from './logging.js';
import {
  downloadAndVerifyArtifact,
  fetchFeedWithFallback,
  isNewerVersion,
  launchQuitFirstInstaller,
  managedUpgradeCommand,
  selectBestArtifact,
} from './updater.js';
import {
  currentTriplet,
  defaultAppDirs,
  detectInstallChannel,
  readUpdatePolicy,
} from './versioning.js';
import type {
  AppEssentialsBridge,
  AppEssentialsOptions,
  InstallChannel,
  UpdateArtifact,
  UpdateStatus,
  UpdatesDiagnosticsSnapshot,
} from './types.js';

export class AppEssentialsManager implements AppEssentialsBridge {
  readonly opts: AppEssentialsOptions;
  readonly logger: RotatingLogger;
  readonly dirs: { logsDir: string; configDir: string; dataDir: string };
  readonly executablePath: string;
  readonly installChannel: InstallChannel;
  readonly triplet: string;
  readonly osName: 'windows' | 'macos' | 'linux';
  readonly archName: 'x64' | 'arm64' | 'x86';

  private autoCheckEnabled = true;
  private updateStatus: UpdateStatus = 'idle';
  private statusMessage = 'Click Check for updates to query the release feed.';
  private latestVersion?: string;
  private lastCheckedAt?: string;
  private releaseNotesUrl?: string;
  private pendingArtifact?: UpdateArtifact;
  private stagedPath?: string;

  constructor(opts: AppEssentialsOptions) {
    this.opts = opts;
    this.executablePath = opts.executablePath || process.execPath;
    const plat = currentTriplet();
    this.osName = plat.os;
    this.archName = plat.arch;
    this.triplet = plat.triplet;
    this.installChannel = detectInstallChannel(this.executablePath);
    const defaults = defaultAppDirs(opts.appId, opts.appName);
    this.dirs = {
      logsDir: opts.logsDir || defaults.logsDir,
      configDir: opts.configDir || defaults.configDir,
      dataDir: opts.dataDir || defaults.dataDir,
    };
    this.logger = new RotatingLogger({
      appId: opts.appId,
      appName: opts.appName,
      version: opts.version,
      buildId: opts.buildId || opts.version.replace(/^v/, ''),
      triplet: this.triplet,
      installChannel: this.installChannel,
      logsDir: this.dirs.logsDir,
    });
    const policy = readUpdatePolicy(opts.appId);
    if (policy === 'disabled') {
      this.updateStatus = 'disabled_by_policy';
      this.statusMessage = 'Automatic updates disabled by environment/enterprise policy.';
    } else if (this.installChannel !== 'direct') {
      this.updateStatus = 'managed_externally';
      this.statusMessage = `Managed by ${this.installChannel}. Check will still report newer releases.`;
    }
  }

  async getSnapshot(): Promise<UpdatesDiagnosticsSnapshot> {
    const policy = readUpdatePolicy(this.opts.appId);
    const buildId = this.opts.buildId || this.opts.version.replace(/^v/, '');
    const daemonStatus = this.opts.daemonStatusProvider ? this.opts.daemonStatusProvider() : 'standalone';
    const extraFields = this.opts.extraDebugFieldsProvider ? this.opts.extraDebugFieldsProvider() : undefined;
    const recentLogTail = this.logger.readTail(25);
    const managedCommand = managedUpgradeCommand(this.installChannel, this.opts);
    const debugReportMarkdown = formatDebugReportMarkdown({
      appId: this.opts.appId,
      appName: this.opts.appName,
      version: this.opts.version,
      buildId,
      commitSha: this.opts.commitSha,
      triplet: this.triplet,
      toolkit: this.opts.toolkit || 'Electron / Web',
      installChannel: this.installChannel,
      updatePolicy: policy,
      executablePath: this.executablePath,
      configDir: this.dirs.configDir,
      dataDir: this.dirs.dataDir,
      logsDir: this.dirs.logsDir,
      logFilePath: this.logger.logFilePath,
      daemonStatus,
      extraFields,
      recentLogTail,
    });

    const canApply =
      policy === 'auto' &&
      this.installChannel === 'direct' &&
      Boolean(this.pendingArtifact?.sha256) &&
      (this.updateStatus === 'update_available' || this.updateStatus === 'ready_to_apply');

    return {
      appId: this.opts.appId,
      appName: this.opts.appName,
      currentVersion: this.opts.version.replace(/^v/, ''),
      buildId,
      commitSha: this.opts.commitSha,
      triplet: this.triplet,
      toolkit: this.opts.toolkit || 'Electron / Web',
      installChannel: this.installChannel,
      updatePolicy: policy,
      updateStatus: this.updateStatus,
      statusMessage: this.statusMessage,
      latestVersion: this.latestVersion,
      lastCheckedAt: this.lastCheckedAt,
      releaseNotesUrl: this.releaseNotesUrl,
      managedCommand,
      canApply,
      autoCheckEnabled: this.autoCheckEnabled,
      verboseLogging: this.logger.isVerbose(),
      logFilePath: this.logger.logFilePath,
      logsDir: this.dirs.logsDir,
      configDir: this.dirs.configDir,
      dataDir: this.dirs.dataDir,
      executablePath: this.executablePath,
      osVersion: osSummary(),
      daemonStatus,
      debugReportMarkdown,
      recentLogTail,
    };
  }

  async checkForUpdates(): Promise<UpdatesDiagnosticsSnapshot> {
    const policy = readUpdatePolicy(this.opts.appId);
    if (policy === 'disabled') {
      this.updateStatus = 'disabled_by_policy';
      this.statusMessage = 'Update checks are disabled by policy.';
      return this.getSnapshot();
    }

    this.updateStatus = 'checking';
    this.statusMessage = 'Checking for updates…';
    this.logger.log('info', `Checking updates from ${this.opts.feedUrl || this.opts.repoSlug}`);

    const feed = await fetchFeedWithFallback(this.opts.repoSlug, this.opts.feedUrl);
    this.lastCheckedAt = new Date().toISOString();
    if (!feed) {
      this.updateStatus = 'error';
      this.statusMessage = 'Could not reach the release feed. Verify network connectivity or inspect logs.';
      this.logger.log('warn', this.statusMessage);
      return this.getSnapshot();
    }

    this.latestVersion = feed.version;
    this.releaseNotesUrl =
      feed.releaseNotesUrl || `https://github.com/${this.opts.repoSlug}/releases/tag/v${feed.version}`;
    this.pendingArtifact = selectBestArtifact(feed.artifacts, this.osName, this.archName);

    if (!isNewerVersion(feed.version, this.opts.version)) {
      this.updateStatus = 'up_to_date';
      this.statusMessage = `Up to date (v${this.opts.version.replace(/^v/, '')}).`;
      this.logger.log('info', this.statusMessage);
      return this.getSnapshot();
    }

    if (this.installChannel !== 'direct') {
      const cmd = managedUpgradeCommand(this.installChannel, this.opts) || this.installChannel;
      this.updateStatus = 'managed_externally';
      this.statusMessage = `Version v${feed.version} is available. Upgrade via ${cmd}.`;
      this.logger.log('info', this.statusMessage);
      return this.getSnapshot();
    }

    this.updateStatus = 'update_available';
    this.statusMessage = this.pendingArtifact?.sha256
      ? `Version v${feed.version} is available (${this.pendingArtifact.name}).`
      : `Version v${feed.version} is available on GitHub Releases (no direct verified binary for ${this.triplet}).`;
    this.logger.log('info', this.statusMessage);
    return this.getSnapshot();
  }

  async installUpdate(requestQuit?: () => void): Promise<UpdatesDiagnosticsSnapshot> {
    if (!this.pendingArtifact || this.installChannel !== 'direct') {
      this.updateStatus = 'error';
      this.statusMessage = 'No verified direct-install update artifact is staged.';
      return this.getSnapshot();
    }

    const stagingDir = path.join(this.dirs.dataDir, 'updates', this.latestVersion || 'latest');
    try {
      this.updateStatus = 'downloading';
      this.statusMessage = `Downloading ${this.pendingArtifact.name}…`;
      this.stagedPath = await downloadAndVerifyArtifact(this.pendingArtifact, stagingDir);
      this.updateStatus = 'ready_to_apply';
      this.statusMessage = `Verified SHA-256 and staged ${this.pendingArtifact.name}. Restarting to apply…`;
      this.logger.log('info', this.statusMessage);

      if (this.opts.onBeforeApplyUpdate) {
        await this.opts.onBeforeApplyUpdate();
      }
      launchQuitFirstInstaller({
        stagedPath: this.stagedPath,
        targetExe: this.executablePath,
        currentPid: process.pid,
        stagingDir,
        relaunchAfterInstall: this.opts.relaunchAfterInstall,
        extraInstallerArgs: this.opts.quietInstallerArgs,
      });
      if (requestQuit) {
        setTimeout(() => requestQuit(), 150);
      }
    } catch (err) {
      this.updateStatus = 'error';
      this.statusMessage = `Update failed: ${err instanceof Error ? err.message : String(err)}`;
      this.logger.log('error', this.statusMessage);
    }
    return this.getSnapshot();
  }

  async setAutoCheck(enabled: boolean): Promise<UpdatesDiagnosticsSnapshot> {
    this.autoCheckEnabled = enabled;
    this.logger.log('info', `Automatic startup update check ${enabled ? 'enabled' : 'disabled'}`);
    return this.getSnapshot();
  }

  async setVerboseLogging(enabled: boolean): Promise<UpdatesDiagnosticsSnapshot> {
    this.logger.setVerbose(enabled);
    return this.getSnapshot();
  }

  async copyDebugInfo(): Promise<{ copied: boolean; report: string }> {
    const snap = await this.getSnapshot();
    const copied = copyTextToClipboardSync(snap.debugReportMarkdown);
    return { copied, report: snap.debugReportMarkdown };
  }

  async exportDebugDump(destinationPath?: string): Promise<{ path: string }> {
    const snap = await this.getSnapshot();
    const out = exportDebugDumpFile(
      this.dirs.logsDir,
      this.opts.appId,
      snap.debugReportMarkdown,
      destinationPath,
    );
    this.logger.log('info', `Exported redacted debug dump to ${out}`);
    return { path: out };
  }

  async openLogFile(): Promise<{ opened: boolean; path: string }> {
    const opened = openPathExternally(this.logger.logFilePath);
    return { opened, path: this.logger.logFilePath };
  }

  async openLogsFolder(): Promise<{ opened: boolean; path: string }> {
    const opened = openPathExternally(this.dirs.logsDir);
    return { opened, path: this.dirs.logsDir };
  }

  async readLogTail(maxLines = 30): Promise<string[]> {
    return this.logger.readTail(maxLines);
  }

  async logEvent(level: LogLevel, message: string): Promise<void> {
    this.logger.log(level, message);
  }
}
