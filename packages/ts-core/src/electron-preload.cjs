const { contextBridge, ipcRenderer } = require('electron');

function createAppEssentialsPreloadApi() {
  return {
    getSnapshot: () => ipcRenderer.invoke('app-essentials:get-snapshot'),
    checkForUpdates: () => ipcRenderer.invoke('app-essentials:check-for-updates'),
    installUpdate: () => ipcRenderer.invoke('app-essentials:install-update'),
    setAutoCheck: (enabled) => ipcRenderer.invoke('app-essentials:set-auto-check', Boolean(enabled)),
    setVerboseLogging: (enabled) => ipcRenderer.invoke('app-essentials:set-verbose-logging', Boolean(enabled)),
    copyDebugInfo: () => ipcRenderer.invoke('app-essentials:copy-debug-info'),
    exportDebugDump: (destinationPath) => ipcRenderer.invoke('app-essentials:export-debug-dump', destinationPath),
    openLogFile: () => ipcRenderer.invoke('app-essentials:open-log-file'),
    openLogsFolder: () => ipcRenderer.invoke('app-essentials:open-logs-folder'),
    openExternal: (url) => ipcRenderer.invoke('app-essentials:open-external', url),
    readLogTail: (maxLines) => ipcRenderer.invoke('app-essentials:read-log-tail', maxLines),
    logEvent: (level, message) => ipcRenderer.invoke('app-essentials:log-event', level, message),
  };
}

function exposeAppEssentials(globalKey = 'appEssentials') {
  const api = createAppEssentialsPreloadApi();
  if (contextBridge && typeof contextBridge.exposeInMainWorld === 'function') {
    contextBridge.exposeInMainWorld(globalKey, api);
  }
  return api;
}

module.exports = {
  createAppEssentialsPreloadApi,
  exposeAppEssentials,
};
