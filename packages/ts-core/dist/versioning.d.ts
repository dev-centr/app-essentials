import type { InstallChannel, UpdatePolicy } from './types.js';
export interface ParsedSemver {
    major: number;
    minor: number;
    patch: number;
    prerelease: string;
}
export declare function parseSemver(raw: string): ParsedSemver | null;
export declare function compareSemver(aRaw: string, bRaw: string): number;
export declare function normalizeEnvPrefix(appId: string): string;
export declare function readUpdatePolicy(appId: string, configPolicy?: string): UpdatePolicy;
export declare function currentTriplet(): {
    os: 'windows' | 'macos' | 'linux';
    arch: 'x64' | 'arm64' | 'x86';
    triplet: string;
};
export declare function detectInstallChannel(exePath?: string, env?: NodeJS.ProcessEnv): InstallChannel;
export declare function defaultAppDirs(appId: string, appName: string): {
    logsDir: string;
    configDir: string;
    dataDir: string;
};
