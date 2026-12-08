export interface DebugReportInput {
    appId: string;
    appName: string;
    version: string;
    buildId: string;
    commitSha?: string;
    triplet: string;
    toolkit: string;
    installChannel: string;
    updatePolicy: string;
    executablePath: string;
    configDir: string;
    dataDir: string;
    logsDir: string;
    logFilePath: string;
    daemonStatus: string;
    extraFields?: Record<string, string>;
    recentLogTail?: string[];
}
export declare function osSummary(): string;
export declare function formatDebugReportMarkdown(input: DebugReportInput): string;
export declare function exportDebugDumpFile(logsDir: string, appId: string, reportMarkdown: string, destinationPath?: string): string;
export declare function copyTextToClipboardSync(text: string): boolean;
export declare function openPathExternally(targetPath: string): boolean;
