export type InstallChannel = 'direct' | 'winget' | 'msstore' | 'homebrew' | 'package_manager' | 'scoop' | 'cargo' | 'npm' | 'dev';
export type UpdatePolicy = 'auto' | 'notify_only' | 'disabled';
export type UpdateStatus = 'idle' | 'checking' | 'up_to_date' | 'update_available' | 'managed_externally' | 'disabled_by_policy' | 'downloading' | 'ready_to_apply' | 'error';
export interface UpdateArtifact {
    os: 'windows' | 'macos' | 'linux' | string;
    arch: 'x64' | 'arm64' | 'x86' | 'universal' | string;
    kind: string;
    name: string;
    url: string;
    sha256: string;
    size?: number;
}
export interface UpdateFeed {
    schema?: string;
    app?: string;
    channel?: string;
    version: string;
    buildId?: string;
    publishedAt?: string;
    releaseNotesUrl?: string;
    notes?: string;
    artifacts: UpdateArtifact[];
}
export interface AppEssentialsOptions {
    appId: string;
    appName: string;
    version: string;
    buildId?: string;
    commitSha?: string;
    repoSlug: string;
    feedUrl?: string;
    channel?: string;
    toolkit?: string;
    executablePath?: string;
    logsDir?: string;
    configDir?: string;
    dataDir?: string;
    wingetId?: string;
    msStoreUrl?: string;
    homebrewCask?: string;
    daemonStatusProvider?: () => string;
    extraDebugFieldsProvider?: () => Record<string, string>;
    onBeforeApplyUpdate?: () => Promise<void> | void;
    quietInstallerArgs?: string[];
    relaunchAfterInstall?: boolean;
}
export interface UpdatesDiagnosticsSnapshot {
    appId: string;
    appName: string;
    currentVersion: string;
    buildId: string;
    commitSha?: string;
    triplet: string;
    toolkit: string;
    installChannel: InstallChannel;
    updatePolicy: UpdatePolicy;
    updateStatus: UpdateStatus;
    statusMessage: string;
    latestVersion?: string;
    lastCheckedAt?: string;
    releaseNotesUrl?: string;
    managedCommand?: string;
    canApply: boolean;
    autoCheckEnabled: boolean;
    verboseLogging: boolean;
    downloadProgress?: number;
    logFilePath: string;
    logsDir: string;
    configDir: string;
    dataDir: string;
    executablePath: string;
    osVersion: string;
    daemonStatus: string;
    debugReportMarkdown: string;
    recentLogTail: string[];
}
export interface AppEssentialsBridge {
    getSnapshot(): Promise<UpdatesDiagnosticsSnapshot>;
    checkForUpdates(): Promise<UpdatesDiagnosticsSnapshot>;
    installUpdate(): Promise<UpdatesDiagnosticsSnapshot>;
    setAutoCheck(enabled: boolean): Promise<UpdatesDiagnosticsSnapshot>;
    setVerboseLogging(enabled: boolean): Promise<UpdatesDiagnosticsSnapshot>;
    copyDebugInfo(): Promise<{
        copied: boolean;
        report: string;
    }>;
    exportDebugDump(destinationPath?: string): Promise<{
        path: string;
    }>;
    openLogFile(): Promise<{
        opened: boolean;
        path: string;
    }>;
    openLogsFolder(): Promise<{
        opened: boolean;
        path: string;
    }>;
    readLogTail(maxLines?: number): Promise<string[]>;
    logEvent(level: 'info' | 'warn' | 'error' | 'debug', message: string): Promise<void>;
}
