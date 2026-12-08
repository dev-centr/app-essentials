import { RotatingLogger, type LogLevel } from './logging.js';
import type { AppEssentialsBridge, AppEssentialsOptions, InstallChannel, UpdatesDiagnosticsSnapshot } from './types.js';
export declare class AppEssentialsManager implements AppEssentialsBridge {
    readonly opts: AppEssentialsOptions;
    readonly logger: RotatingLogger;
    readonly dirs: {
        logsDir: string;
        configDir: string;
        dataDir: string;
    };
    readonly executablePath: string;
    readonly installChannel: InstallChannel;
    readonly triplet: string;
    readonly osName: 'windows' | 'macos' | 'linux';
    readonly archName: 'x64' | 'arm64' | 'x86';
    private autoCheckEnabled;
    private updateStatus;
    private statusMessage;
    private latestVersion?;
    private lastCheckedAt?;
    private releaseNotesUrl?;
    private pendingArtifact?;
    private stagedPath?;
    constructor(opts: AppEssentialsOptions);
    getSnapshot(): Promise<UpdatesDiagnosticsSnapshot>;
    checkForUpdates(): Promise<UpdatesDiagnosticsSnapshot>;
    installUpdate(requestQuit?: () => void): Promise<UpdatesDiagnosticsSnapshot>;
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
    logEvent(level: LogLevel, message: string): Promise<void>;
}
