import 'dart:async';

enum InstallChannel {
  direct,
  winget,
  msstore,
  homebrew,
  packageManager,
  store,
  dev,
}

enum UpdatePolicy {
  auto,
  notifyOnly,
  disabled,
}

enum UpdateStatus {
  idle,
  checking,
  upToDate,
  updateAvailable,
  managedExternally,
  disabledByPolicy,
  downloading,
  readyToApply,
  error,
}

class UpdateArtifact {
  final String os;
  final String arch;
  final String kind;
  final String name;
  final String url;
  final String sha256;

  const UpdateArtifact({
    required this.os,
    required this.arch,
    required this.kind,
    required this.name,
    required this.url,
    required this.sha256,
  });

  factory UpdateArtifact.fromJson(Map<String, dynamic> json) {
    return UpdateArtifact(
      os: (json['os'] as String? ?? '').toLowerCase(),
      arch: (json['arch'] as String? ?? '').toLowerCase(),
      kind: (json['kind'] as String? ?? '').toLowerCase(),
      name: json['name'] as String? ?? '',
      url: json['url'] as String? ?? '',
      sha256: (json['sha256'] as String? ?? '').toLowerCase(),
    );
  }
}

class UpdateFeed {
  final String version;
  final String channel;
  final String? releaseNotesUrl;
  final List<UpdateArtifact> artifacts;

  const UpdateFeed({
    required this.version,
    required this.channel,
    this.releaseNotesUrl,
    required this.artifacts,
  });
}

class AppEssentialsConfig {
  final String appId;
  final String appName;
  final String version;
  final String buildId;
  final String? commitSha;
  final String repoSlug;
  final String? feedUrl;
  final String? storeUrl;
  final String toolkit;
  final String? logsDir;
  final String? configDir;
  final String? dataDir;
  final String Function()? daemonStatusProvider;
  final Map<String, String> Function()? extraFieldsProvider;
  final FutureOr<void> Function()? onBeforeApplyUpdate;
  final FutureOr<void> Function(String url)? onOpenExternalUrl;
  final FutureOr<void> Function(String path)? onOpenPath;
  final bool relaunchAfterInstall;

  const AppEssentialsConfig({
    required this.appId,
    required this.appName,
    required this.version,
    this.buildId = '',
    this.commitSha,
    required this.repoSlug,
    this.feedUrl,
    this.storeUrl,
    this.toolkit = 'Flutter',
    this.logsDir,
    this.configDir,
    this.dataDir,
    this.daemonStatusProvider,
    this.extraFieldsProvider,
    this.onBeforeApplyUpdate,
    this.onOpenExternalUrl,
    this.onOpenPath,
    this.relaunchAfterInstall = true,
  });
}

class UpdatesDiagnosticsSnapshot {
  final String appId;
  final String appName;
  final String currentVersion;
  final String buildId;
  final String? commitSha;
  final String triplet;
  final String toolkit;
  final InstallChannel installChannel;
  final UpdatePolicy updatePolicy;
  final UpdateStatus updateStatus;
  final String statusMessage;
  final String? latestVersion;
  final String? lastCheckedAt;
  final String? releaseNotesUrl;
  final String? managedCommand;
  final bool canApply;
  final bool busy;
  final bool autoCheckEnabled;
  final bool verboseLogging;
  final String logFilePath;
  final String logsDir;
  final String configDir;
  final String dataDir;
  final String executablePath;
  final String osVersion;
  final String daemonStatus;
  final String debugReportMarkdown;
  final List<String> recentLogTail;

  const UpdatesDiagnosticsSnapshot({
    required this.appId,
    required this.appName,
    required this.currentVersion,
    required this.buildId,
    this.commitSha,
    required this.triplet,
    required this.toolkit,
    required this.installChannel,
    required this.updatePolicy,
    required this.updateStatus,
    required this.statusMessage,
    this.latestVersion,
    this.lastCheckedAt,
    this.releaseNotesUrl,
    this.managedCommand,
    required this.canApply,
    required this.busy,
    required this.autoCheckEnabled,
    required this.verboseLogging,
    required this.logFilePath,
    required this.logsDir,
    required this.configDir,
    required this.dataDir,
    required this.executablePath,
    required this.osVersion,
    required this.daemonStatus,
    required this.debugReportMarkdown,
    required this.recentLogTail,
  });
}
