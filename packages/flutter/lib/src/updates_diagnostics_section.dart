import 'package:flutter/material.dart';
import 'controller.dart';

/// Standardized 3-card Settings section: Version & Updates, Debug Information, Application Logs.
class UpdatesAndDiagnosticsSection extends StatefulWidget {
  final AppEssentialsController controller;

  const UpdatesAndDiagnosticsSection({
    super.key,
    required this.controller,
  });

  @override
  State<UpdatesAndDiagnosticsSection> createState() => _UpdatesAndDiagnosticsSectionState();
}

class _UpdatesAndDiagnosticsSectionState extends State<UpdatesAndDiagnosticsSection> {
  String? _feedback;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant UpdatesAndDiagnosticsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _flash(String msg) {
    setState(() => _feedback = msg);
    Future<void>.delayed(const Duration(seconds: 3), () {
      if (mounted && _feedback == msg) {
        setState(() => _feedback = null);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final snap = widget.controller.snapshot;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_feedback != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Material(
              color: cs.primaryContainer,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(_feedback!, style: TextStyle(color: cs.onPrimaryContainer)),
              ),
            ),
          ),
        // Band 1: Version & Updates
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Version & Updates', style: theme.textTheme.titleMedium),
                    Chip(label: Text('v${snap.currentVersion}')),
                    Chip(label: Text('build ${snap.buildId}')),
                    Chip(label: Text(snap.installChannel.name)),
                  ],
                ),
                const SizedBox(height: 8),
                Text(snap.statusMessage, style: theme.textTheme.bodyMedium),
                if (snap.managedCommand != null) ...[
                  const SizedBox(height: 6),
                  SelectableText(
                    snap.managedCommand!,
                    style: theme.textTheme.bodySmall?.copyWith(fontFamily: 'monospace'),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: snap.busy ? null : widget.controller.checkForUpdates,
                      icon: const Icon(Icons.system_update_alt, size: 18),
                      label: Text(snap.busy ? 'Checking…' : 'Check for updates'),
                    ),
                    if (snap.releaseNotesUrl != null || widget.controller.config.storeUrl != null)
                      OutlinedButton.icon(
                        onPressed: widget.controller.openReleaseUrl,
                        icon: const Icon(Icons.open_in_new, size: 18),
                        label: const Text('View release'),
                      ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Check automatically on startup'),
                  value: snap.autoCheckEnabled,
                  onChanged: widget.controller.setAutoCheck,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Band 2: Debug Information
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Debug Information', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                _kvRow('OS / Arch', snap.osVersion),
                _kvRow('Toolkit', snap.toolkit),
                _kvRow('Channel / Policy', '${snap.installChannel.name} / ${snap.updatePolicy.name}'),
                _kvRow('Companion Daemon', snap.daemonStatus),
                _kvRow('Config Dir', snap.configDir),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () async {
                        await widget.controller.copyDebugInfo();
                        _flash('Copied redacted debug information to clipboard.');
                      },
                      icon: const Icon(Icons.copy, size: 18),
                      label: const Text('Copy debug info'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () {
                        final path = widget.controller.exportDebugDump();
                        _flash('Exported debug dump to $path');
                      },
                      icon: const Icon(Icons.download, size: 18),
                      label: const Text('Export debug dump…'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        // Band 3: Application Logs
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Application Logs', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                _kvRow('Active Log File', snap.logFilePath),
                _kvRow('Logs Folder', snap.logsDir),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        final ok = await widget.controller.openLogFile();
                        _flash(ok ? 'Opened log file.' : 'Log path copied below.');
                      },
                      icon: const Icon(Icons.description_outlined, size: 18),
                      label: const Text('Open log file'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final ok = await widget.controller.openLogsFolder();
                        _flash(ok ? 'Opened logs folder.' : 'Folder path: ${snap.logsDir}');
                      },
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: const Text('Open logs folder'),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Debug logging (verbose)'),
                  value: snap.verboseLogging,
                  onChanged: widget.controller.setVerboseLogging,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _kvRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 140,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
