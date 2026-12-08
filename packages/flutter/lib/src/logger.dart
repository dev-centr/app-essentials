import 'dart:io';
import 'redaction.dart';

enum AppLogLevel { debug, info, warn, error }

class AppLogger {
  final String logsDir;
  final String logFilePath;
  final int maxBytes;
  final int maxBackups;
  final List<String> _breadcrumbs = <String>[];
  bool _verbose;

  AppLogger({
    required String appId,
    required String appName,
    required String version,
    required String buildId,
    required String triplet,
    required String channel,
    required this.logsDir,
    this.maxBytes = 5 * 1024 * 1024,
    this.maxBackups = 4,
    bool verbose = false,
  })  : logFilePath = '$logsDir${Platform.pathSeparator}$appId.log',
        _verbose = verbose {
    try {
      Directory(logsDir).createSync(recursive: true);
    } catch (_) {}
    final cleanVer = version.replaceFirst(RegExp(r'^v'), '');
    log(
      AppLogLevel.info,
      '=== $appName v$cleanVer (build=${buildId.isEmpty ? cleanVer : buildId}, target=$triplet, channel=$channel) ===',
    );
  }

  bool get verbose => _verbose;

  void setVerbose(bool enabled) {
    _verbose = enabled;
    log(AppLogLevel.info, enabled ? 'Verbose debug logging enabled' : 'Verbose debug logging disabled');
  }

  void log(AppLogLevel level, String message) {
    if (level == AppLogLevel.debug && !_verbose) return;
    final stamp = DateTime.now().toUtc().toIso8601String();
    final safe = redactText(message).replaceAll('\r\n', ' | ').replaceAll('\n', ' | ');
    final line = '$stamp [${level.name.toUpperCase()}] $safe';
    _breadcrumbs.add(line);
    if (_breadcrumbs.length > 40) {
      _breadcrumbs.removeAt(0);
    }
    try {
      _rotateIfNeeded();
      File(logFilePath).writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {}
  }

  List<String> readTail([int maxLines = 25]) {
    try {
      final f = File(logFilePath);
      if (f.existsSync()) {
        final lines = f.readAsLinesSync().where((l) => l.trim().isNotEmpty).map(redactText).toList();
        if (lines.length > maxLines) {
          return lines.sublist(lines.length - maxLines);
        }
        return lines;
      }
    } catch (_) {}
    if (_breadcrumbs.length > maxLines) {
      return _breadcrumbs.sublist(_breadcrumbs.length - maxLines);
    }
    return List<String>.from(_breadcrumbs);
  }

  void _rotateIfNeeded() {
    final f = File(logFilePath);
    if (!f.existsSync()) return;
    if (f.lengthSync() < maxBytes) return;
    final oldest = File('$logFilePath.$maxBackups');
    if (oldest.existsSync()) oldest.deleteSync();
    for (var i = maxBackups - 1; i >= 1; i--) {
      final src = File('$logFilePath.$i');
      if (src.existsSync()) {
        src.renameSync('$logFilePath.${i + 1}');
      }
    }
    f.renameSync('$logFilePath.1');
  }
}
