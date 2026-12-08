import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'logger.dart';
import 'models.dart';
import 'redaction.dart';
import 'updater.dart';

class AppEssentialsController extends ChangeNotifier {
  final AppEssentialsConfig config;
  late final AppLogger logger;
  late final InstallChannel installChannel;
  late final String osName;
  late final String archName;
  late final String triplet;
  late final String logsDir;
  late final String configDir;
  late final String dataDir;

  bool _autoCheckEnabled = true;
  bool _busy = false;
  UpdateStatus _status = UpdateStatus.idle;
  String _statusMessage = 'Click Check for updates to query the release feed.';
  String? _latestVersion;
  String? _lastCheckedAt;
  String? _releaseNotesUrl;

  AppEssentialsController(this.config, {bool startVerbose = false}) {
    osName = currentOsName();
    archName = currentArchName();
    triplet = '$osName-$archName';
    installChannel = detectInstallChannel();

    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? Directory.systemTemp.path;
    final dirName = config.appName.isNotEmpty ? config.appName : config.appId;
    if (Platform.isWindows) {
      final local = Platform.environment['LOCALAPPDATA'] ?? '$home\\AppData\\Local';
      final roaming = Platform.environment['APPDATA'] ?? '$home\\AppData\\Roaming';
      logsDir = config.logsDir ?? '$local\\$dirName\\logs';
      configDir = config.configDir ?? '$roaming\\$dirName';
      dataDir = config.dataDir ?? '$local\\$dirName';
    } else if (Platform.isAndroid || Platform.isIOS) {
      logsDir = config.logsDir ?? '${Directory.systemTemp.path}/${config.appId}/logs';
      configDir = config.configDir ?? '${Directory.systemTemp.path}/${config.appId}';
      dataDir = config.dataDir ?? '${Directory.systemTemp.path}/${config.appId}';
    } else {
      logsDir = config.logsDir ?? '$home/.local/state/${config.appId}/logs';
      configDir = config.configDir ?? '$home/.config/${config.appId}';
      dataDir = config.dataDir ?? '$home/.local/share/${config.appId}';
    }

    final cleanVer = config.version.replaceFirst(RegExp(r'^v'), '');
    final build = config.buildId.isNotEmpty ? config.buildId : cleanVer;
    logger = AppLogger(
      appId: config.appId,
      appName: config.appName,
      version: cleanVer,
      buildId: build,
      triplet: triplet,
      channel: installChannel.name,
      logsDir: logsDir,
      verbose: startVerbose,
    );

    final policy = readUpdatePolicy(config.appId);
    if (policy == UpdatePolicy.disabled) {
      _status = UpdateStatus.disabledByPolicy;
      _statusMessage = 'Automatic updates disabled by policy.';
    } else if (installChannel != InstallChannel.direct) {
      _status = UpdateStatus.managedExternally;
      _statusMessage = 'Managed via ${installChannel.name}. Check still reports newer releases.';
    }
  }

  UpdatesDiagnosticsSnapshot get snapshot {
    final policy = readUpdatePolicy(config.appId);
    final cleanVer = config.version.replaceFirst(RegExp(r'^v'), '');
    final build = config.buildId.isNotEmpty ? config.buildId : cleanVer;
    final daemon = config.daemonStatusProvider?.call() ?? 'standalone';
    final extra = config.extraFieldsProvider?.call() ?? const {};
    final tail = logger.readTail(25);
    final managedCmd = installChannel == InstallChannel.store
        ? (config.storeUrl ?? 'Update via App Store / Google Play')
        : (installChannel == InstallChannel.winget
            ? 'winget upgrade'
            : (installChannel == InstallChannel.direct ? null : 'Update via ${installChannel.name}'));

    final buf = StringBuffer()
      ..writeln('# ${config.appName} Diagnostics')
      ..writeln()
      ..writeln('- **App**: ${config.appName} (`${config.appId}`)')
      ..writeln('- **Version**: v$cleanVer (`$build`)')
      ..writeln('- **Platform**: ${Platform.operatingSystem} ${Platform.operatingSystemVersion} / `$triplet`')
      ..writeln('- **Toolkit**: ${config.toolkit}')
      ..writeln('- **Install Channel**: `${installChannel.name}` (policy: `${policy.name}`)')
      ..writeln('- **Executable**: `${redactText(Platform.resolvedExecutable)}`')
      ..writeln('- **Config Dir**: `${redactText(configDir)}`')
      ..writeln('- **Data Dir**: `${redactText(dataDir)}`')
      ..writeln('- **Log File**: `${redactText(logger.logFilePath)}`')
      ..writeln('- **Companion Daemon**: ${redactText(daemon)}');

    if (config.commitSha != null && config.commitSha!.isNotEmpty) {
      buf.writeln('- **Commit**: `${config.commitSha}`');
    }
    for (final e in extra.entries) {
      buf.writeln('- **${e.key}**: ${redactKeyValue(e.key, e.value)}');
    }
    if (tail.isNotEmpty) {
      buf.writeln('\n## Recent Log Tail\n\n```text');
      for (final line in tail) {
        buf.writeln(redactText(line));
      }
      buf.writeln('```');
    }

    return UpdatesDiagnosticsSnapshot(
      appId: config.appId,
      appName: config.appName,
      currentVersion: cleanVer,
      buildId: build,
      commitSha: config.commitSha,
      triplet: triplet,
      toolkit: config.toolkit,
      installChannel: installChannel,
      updatePolicy: policy,
      updateStatus: _status,
      statusMessage: _statusMessage,
      latestVersion: _latestVersion,
      lastCheckedAt: _lastCheckedAt,
      releaseNotesUrl: _releaseNotesUrl,
      managedCommand: managedCmd,
      canApply: false,
      busy: _busy,
      autoCheckEnabled: _autoCheckEnabled,
      verboseLogging: logger.verbose,
      logFilePath: logger.logFilePath,
      logsDir: logsDir,
      configDir: configDir,
      dataDir: dataDir,
      executablePath: Platform.resolvedExecutable,
      osVersion: '${Platform.operatingSystem} (${Platform.operatingSystemVersion})',
      daemonStatus: daemon,
      debugReportMarkdown: buf.toString(),
      recentLogTail: tail,
    );
  }

  Future<void> checkForUpdates() async {
    if (_busy) return;
    final policy = readUpdatePolicy(config.appId);
    if (policy == UpdatePolicy.disabled) {
      _status = UpdateStatus.disabledByPolicy;
      _statusMessage = 'Update checks are disabled by policy.';
      notifyListeners();
      return;
    }

    _busy = true;
    _status = UpdateStatus.checking;
    _statusMessage = 'Checking for updates…';
    notifyListeners();

    final feed = await fetchUpdateFeed(config.repoSlug, config.feedUrl);
    _busy = false;
    _lastCheckedAt = DateTime.now().toUtc().toIso8601String();
    if (feed == null) {
      _status = UpdateStatus.error;
      _statusMessage = 'Could not reach release update feed.';
      logger.log(AppLogLevel.warn, _statusMessage);
      notifyListeners();
      return;
    }

    _latestVersion = feed.version;
    _releaseNotesUrl = feed.releaseNotesUrl ??
        (config.repoSlug.isNotEmpty
            ? 'https://github.com/${config.repoSlug}/releases/tag/v${feed.version}'
            : null);

    if (!isNewerVersion(feed.version, config.version)) {
      _status = UpdateStatus.upToDate;
      _statusMessage = 'Up to date (v${config.version.replaceFirst(RegExp(r'^v'), '')}).';
    } else if (installChannel != InstallChannel.direct) {
      _status = UpdateStatus.managedExternally;
      _statusMessage =
          'Version v${feed.version} is available. Open the release page or update via ${installChannel.name}.';
    } else {
      _status = UpdateStatus.updateAvailable;
      _statusMessage = 'Version v${feed.version} is available on GitHub Releases.';
    }
    logger.log(AppLogLevel.info, _statusMessage);
    notifyListeners();
  }

  void setAutoCheck(bool enabled) {
    _autoCheckEnabled = enabled;
    logger.log(AppLogLevel.info, enabled ? 'Auto-check enabled' : 'Auto-check disabled');
    notifyListeners();
  }

  void setVerboseLogging(bool enabled) {
    logger.setVerbose(enabled);
    notifyListeners();
  }

  Future<void> copyDebugInfo() async {
    await Clipboard.setData(ClipboardData(text: snapshot.debugReportMarkdown));
  }

  String exportDebugDump([String? destinationPath]) {
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
    final target = destinationPath ??
        '$logsDir${Platform.pathSeparator}dumps${Platform.pathSeparator}${config.appId}-debug-$stamp.txt';
    final f = File(target);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(snapshot.debugReportMarkdown);
    logger.log(AppLogLevel.info, 'Exported redacted debug dump to $target');
    return target;
  }

  Future<bool> openLogFile() => _openPath(logger.logFilePath);
  Future<bool> openLogsFolder() => _openPath(logsDir);

  Future<bool> _openPath(String target) async {
    if (config.onOpenPath != null) {
      await config.onOpenPath!(target);
      return true;
    }
    try {
      if (Platform.isWindows) {
        await Process.start('explorer.exe', [target], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isMacOS) {
        await Process.start('open', [target], mode: ProcessStartMode.detached);
        return true;
      }
      if (Platform.isLinux) {
        await Process.start('xdg-open', [target], mode: ProcessStartMode.detached);
        return true;
      }
    } catch (_) {}
    return false;
  }

  Future<void> openReleaseUrl() async {
    final url = _releaseNotesUrl ??
        config.storeUrl ??
        (config.repoSlug.isNotEmpty ? 'https://github.com/${config.repoSlug}/releases/latest' : null);
    if (url == null) return;
    if (config.onOpenExternalUrl != null) {
      await config.onOpenExternalUrl!(url);
      return;
    }
    await _openPath(url);
  }
}
