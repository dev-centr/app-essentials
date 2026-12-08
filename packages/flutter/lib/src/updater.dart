import 'dart:convert';
import 'dart:io';
import 'models.dart';

int compareSemver(String aRaw, String bRaw) {
  List<int>? parseCore(String raw) {
    final s = raw.trim().replaceFirst(RegExp(r'^[vV]'), '').split('+').first.split('-').first;
    final parts = s.split('.');
    if (parts.length != 3) return null;
    final nums = parts.map(int.tryParse).toList();
    if (nums.any((n) => n == null)) return null;
    return nums.cast<int>();
  }

  final a = parseCore(aRaw);
  final b = parseCore(bRaw);
  if (a == null || b == null) return aRaw.compareTo(bRaw);
  for (var i = 0; i < 3; i++) {
    if (a[i] != b[i]) return a[i].compareTo(b[i]);
  }
  final aPre = aRaw.contains('-');
  final bPre = bRaw.contains('-');
  if (!aPre && bPre) return 1;
  if (aPre && !bPre) return -1;
  return 0;
}

bool isNewerVersion(String candidate, String current) => compareSemver(candidate, current) > 0;

String currentOsName() {
  if (Platform.isWindows) return 'windows';
  if (Platform.isMacOS) return 'macos';
  if (Platform.isLinux) return 'linux';
  if (Platform.isAndroid) return 'android';
  if (Platform.isIOS) return 'ios';
  return Platform.operatingSystem;
}

String currentArchName() {
  final ver = Platform.version.toLowerCase();
  if (ver.contains('arm64') || ver.contains('aarch64')) return 'arm64';
  if (ver.contains('ia32') || ver.contains('x86 ')) return 'x86';
  return 'x64';
}

InstallChannel detectInstallChannel([String? exePath]) {
  final override = Platform.environment['DEVCENTR_INSTALL_CHANNEL']?.trim().toLowerCase();
  if (override != null) {
    for (final c in InstallChannel.values) {
      if (c.name.toLowerCase() == override ||
          (override == 'package_manager' && c == InstallChannel.packageManager)) {
        return c;
      }
    }
  }
  if (Platform.isAndroid || Platform.isIOS) {
    return InstallChannel.store;
  }
  final lower = (exePath ?? Platform.resolvedExecutable).toLowerCase().replaceAll('\\', '/');
  if (lower.contains('/windowsapps/')) return InstallChannel.msstore;
  if (lower.contains('/winget/packages/') || lower.contains('/microsoft/winget/')) {
    return InstallChannel.winget;
  }
  if (lower.contains('/opt/homebrew/') || lower.contains('/usr/local/cellar/')) {
    return InstallChannel.homebrew;
  }
  if (lower.startsWith('/usr/bin/') || lower.contains('/flatpak/') || lower.contains('/snap/')) {
    return InstallChannel.packageManager;
  }
  if (lower.contains('/build/') || lower.contains('/flutter_tester')) {
    return InstallChannel.dev;
  }
  return InstallChannel.direct;
}

UpdatePolicy readUpdatePolicy(String appId) {
  final prefix = appId.replaceAll(RegExp(r'[^a-zA-Z0-9]+'), '_').toUpperCase();
  final val = Platform.environment['${prefix}_UPDATE_POLICY'] ??
      Platform.environment['DEVCENTR_UPDATE_POLICY'] ??
      '';
  switch (val.trim().toLowerCase()) {
    case 'disabled':
    case 'off':
      return UpdatePolicy.disabled;
    case 'notify_only':
    case 'manual':
      return UpdatePolicy.notifyOnly;
    default:
      return UpdatePolicy.auto;
  }
}

UpdateFeed? parseUpdateFeedJson(Map<String, dynamic> json) {
  if (json['version'] is String && json['artifacts'] != null) {
    final rawVersion = (json['version'] as String).replaceFirst(RegExp(r'^v'), '');
    final artifacts = <UpdateArtifact>[];
    final rawArts = json['artifacts'];
    if (rawArts is List) {
      for (final item in rawArts) {
        if (item is Map<String, dynamic>) {
          artifacts.add(UpdateArtifact.fromJson(item));
        }
      }
    }
    return UpdateFeed(
      version: rawVersion,
      channel: json['channel'] as String? ?? 'stable',
      releaseNotesUrl: json['releaseNotesUrl'] as String?,
      artifacts: artifacts,
    );
  }
  if (json['tag_name'] is String && json['assets'] is List) {
    final ver = (json['tag_name'] as String).replaceFirst(RegExp(r'^v'), '');
    final artifacts = <UpdateArtifact>[];
    for (final a in json['assets'] as List) {
      if (a is! Map<String, dynamic>) continue;
      final name = a['name'] as String? ?? '';
      final url = a['browser_download_url'] as String? ?? '';
      if (name.isEmpty || url.isEmpty || name == 'latest.json' || name.startsWith('SHA256SUMS')) {
        continue;
      }
      final lower = name.toLowerCase();
      final os = lower.contains('win') || lower.endsWith('.exe') || lower.endsWith('.msi')
          ? 'windows'
          : (lower.contains('mac') || lower.endsWith('.dmg') ? 'macos' : 'linux');
      final arch = lower.contains('arm64') || lower.contains('aarch64') ? 'arm64' : 'x64';
      final kind = lower.endsWith('.msi')
          ? 'msi'
          : (lower.contains('setup') && lower.endsWith('.exe'))
              ? 'nsis'
              : (lower.endsWith('.zip') ? 'zip' : 'portable');
      artifacts.add(UpdateArtifact(os: os, arch: arch, kind: kind, name: name, url: url, sha256: ''));
    }
    return UpdateFeed(
      version: ver,
      channel: 'stable',
      releaseNotesUrl: json['html_url'] as String?,
      artifacts: artifacts,
    );
  }
  return null;
}

Future<UpdateFeed?> fetchUpdateFeed(String repoSlug, [String? explicitFeedUrl]) async {
  final urls = <String>[
    if (explicitFeedUrl != null && explicitFeedUrl.isNotEmpty) explicitFeedUrl,
    if (repoSlug.isNotEmpty) 'https://github.com/$repoSlug/releases/latest/download/latest.json',
    if (repoSlug.isNotEmpty) 'https://api.github.com/repos/$repoSlug/releases/latest',
  ];
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 12);
  try {
    for (final rawUrl in urls) {
      try {
        final req = await client.getUrl(Uri.parse(rawUrl));
        req.headers.set('Accept', 'application/json');
        req.headers.set('User-Agent', 'devcentr-app-essentials/0.1.0');
        final res = await req.close().timeout(const Duration(seconds: 12));
        if (res.statusCode < 200 || res.statusCode >= 300) continue;
        final body = await utf8.decodeStream(res);
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) {
          final parsed = parseUpdateFeedJson(decoded);
          if (parsed != null) return parsed;
        }
      } catch (_) {}
    }
  } finally {
    client.close(force: true);
  }
  return null;
}
