import { AppEssentialsManager } from './core.js';
import type { AppEssentialsOptions } from './types.js';

export interface ElectronLike {
  app: {
    getVersion?: () => string;
    getPath?: (name: string) => string;
    quit: () => void;
  };
  ipcMain: {
    handle: (channel: string, listener: (_event: unknown, ...args: unknown[]) => unknown) => void;
  };
  clipboard?: {
    writeText: (text: string) => void;
  };
  shell?: {
    openPath: (fullPath: string) => Promise<string>;
    openExternal?: (url: string) => Promise<void>;
  };
}

export function initElectronAppEssentials(
  electron: ElectronLike,
  opts: AppEssentialsOptions,
): AppEssentialsManager {
  const manager = new AppEssentialsManager({
    ...opts,
    version: opts.version || electron.app.getVersion?.() || '0.0.0',
    toolkit: opts.toolkit || `Electron / Node ${process.version}`,
  });

  const ipc = electron.ipcMain;
  ipc.handle('app-essentials:get-snapshot', () => manager.getSnapshot());
  ipc.handle('app-essentials:check-for-updates', () => manager.checkForUpdates());
  ipc.handle('app-essentials:install-update', () =>
    manager.installUpdate(() => electron.app.quit()),
  );
  ipc.handle('app-essentials:set-auto-check', (_e, enabled) =>
    manager.setAutoCheck(Boolean(enabled)),
  );
  ipc.handle('app-essentials:set-verbose-logging', (_e, enabled) =>
    manager.setVerboseLogging(Boolean(enabled)),
  );
  ipc.handle('app-essentials:copy-debug-info', async () => {
    const snap = await manager.getSnapshot();
    if (electron.clipboard) {
      electron.clipboard.writeText(snap.debugReportMarkdown);
      return { copied: true, report: snap.debugReportMarkdown };
    }
    return manager.copyDebugInfo();
  });
  ipc.handle('app-essentials:export-debug-dump', (_e, dest) =>
    manager.exportDebugDump(typeof dest === 'string' ? dest : undefined),
  );
  ipc.handle('app-essentials:open-log-file', async () => {
    if (electron.shell) {
      const err = await electron.shell.openPath(manager.logger.logFilePath);
      return { opened: err === '', path: manager.logger.logFilePath };
    }
    return manager.openLogFile();
  });
  ipc.handle('app-essentials:open-logs-folder', async () => {
    if (electron.shell) {
      const err = await electron.shell.openPath(manager.dirs.logsDir);
      return { opened: err === '', path: manager.dirs.logsDir };
    }
    return manager.openLogsFolder();
  });
  ipc.handle('app-essentials:open-external', async (_e, url) => {
    if (typeof url === 'string' && electron.shell?.openExternal) {
      await electron.shell.openExternal(url);
      return true;
    }
    return false;
  });
  ipc.handle('app-essentials:read-log-tail', (_e, maxLines) =>
    manager.readLogTail(typeof maxLines === 'number' ? maxLines : 30),
  );
  ipc.handle('app-essentials:log-event', (_e, level, message) =>
    manager.logEvent(
      level === 'debug' || level === 'warn' || level === 'error' ? level : 'info',
      String(message || ''),
    ),
  );

  return manager;
}
