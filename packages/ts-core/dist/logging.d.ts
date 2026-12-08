export type LogLevel = 'debug' | 'info' | 'warn' | 'error';
export interface RotatingLoggerOptions {
    appId: string;
    appName: string;
    version: string;
    buildId: string;
    triplet: string;
    installChannel: string;
    logsDir: string;
    maxBytes?: number;
    maxBackups?: number;
    maxBreadcrumbs?: number;
    verbose?: boolean;
}
export declare class RotatingLogger {
    readonly logFilePath: string;
    readonly logsDir: string;
    private verbose;
    private readonly maxBytes;
    private readonly maxBackups;
    private readonly maxBreadcrumbs;
    private readonly breadcrumbs;
    constructor(opts: RotatingLoggerOptions);
    isVerbose(): boolean;
    setVerbose(enabled: boolean): void;
    log(level: LogLevel, message: string): void;
    readTail(maxLines?: number): string[];
    getBreadcrumbs(): string[];
    private rotateIfNeeded;
}
