import type { AppEssentialsBridge, UpdatesDiagnosticsSnapshot } from './types.js';

export type TauriInvokeFn = <T>(cmd: string, args?: Record<string, unknown>) => Promise<T>;

export function createTauriAppEssentialsClient(invokeFn?: TauriInvokeFn): AppEssentialsBridge {
  const call: TauriInvokeFn =
    invokeFn ||
    ((cmd, args) => {
      const g = globalThis as unknown as {
        __TAURI_INTERNALS__?: { invoke?: TauriInvokeFn };
        __TAURI__?: { core?: { invoke?: TauriInvokeFn } };
      };
      const fn = g.__TAURI__?.core?.invoke || g.__TAURI_INTERNALS__?.invoke;
      if (!fn) {
        return Promise.reject(new Error('Tauri invoke is not available in this window'));
      }
      return fn(cmd, args);
    });

  return {
    getSnapshot: () => call<UpdatesDiagnosticsSnapshot>('app_essentials_get_snapshot'),
    checkForUpdates: () => call<UpdatesDiagnosticsSnapshot>('app_essentials_check_for_updates'),
    installUpdate: () => call<UpdatesDiagnosticsSnapshot>('app_essentials_install_update'),
    setAutoCheck: (enabled) =>
      call<UpdatesDiagnosticsSnapshot>('app_essentials_set_auto_check', { enabled }),
    setVerboseLogging: (enabled) =>
      call<UpdatesDiagnosticsSnapshot>('app_essentials_set_verbose_logging', { enabled }),
    copyDebugInfo: () => call<{ copied: boolean; report: string }>('app_essentials_copy_debug_info'),
    exportDebugDump: (destinationPath) =>
      call<{ path: string }>('app_essentials_export_debug_dump', { destinationPath }),
    openLogFile: () => call<{ opened: boolean; path: string }>('app_essentials_open_log_file'),
    openLogsFolder: () => call<{ opened: boolean; path: string }>('app_essentials_open_logs_folder'),
    readLogTail: (maxLines) => call<string[]>('app_essentials_read_log_tail', { maxLines }),
    logEvent: (level, message) => call<void>('app_essentials_log_client_event', { level, message }),
  };
}
