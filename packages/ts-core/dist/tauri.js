export function createTauriAppEssentialsClient(invokeFn) {
    const call = invokeFn ||
        ((cmd, args) => {
            const g = globalThis;
            const fn = g.__TAURI__?.core?.invoke || g.__TAURI_INTERNALS__?.invoke;
            if (!fn) {
                return Promise.reject(new Error('Tauri invoke is not available in this window'));
            }
            return fn(cmd, args);
        });
    return {
        getSnapshot: () => call('app_essentials_get_snapshot'),
        checkForUpdates: () => call('app_essentials_check_for_updates'),
        installUpdate: () => call('app_essentials_install_update'),
        setAutoCheck: (enabled) => call('app_essentials_set_auto_check', { enabled }),
        setVerboseLogging: (enabled) => call('app_essentials_set_verbose_logging', { enabled }),
        copyDebugInfo: () => call('app_essentials_copy_debug_info'),
        exportDebugDump: (destinationPath) => call('app_essentials_export_debug_dump', { destinationPath }),
        openLogFile: () => call('app_essentials_open_log_file'),
        openLogsFolder: () => call('app_essentials_open_logs_folder'),
        readLogTail: (maxLines) => call('app_essentials_read_log_tail', { maxLines }),
        logEvent: (level, message) => call('app_essentials_log_client_event', { level, message }),
    };
}
