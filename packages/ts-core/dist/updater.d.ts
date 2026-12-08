import type { InstallChannel, UpdateArtifact, UpdateFeed } from './types.js';
export declare function parseSha256Sums(content: string): Map<string, string>;
export declare function parseUpdateFeedPayload(payload: unknown): UpdateFeed | null;
export declare function selectBestArtifact(artifacts: UpdateArtifact[], targetOs: string, targetArch: string): UpdateArtifact | undefined;
export declare function managedUpgradeCommand(channel: InstallChannel, opts: {
    wingetId?: string;
    msStoreUrl?: string;
    homebrewCask?: string;
    repoSlug: string;
}): string | undefined;
export declare function fetchFeedWithFallback(repoSlug: string, explicitFeedUrl?: string): Promise<UpdateFeed | null>;
export declare function downloadAndVerifyArtifact(artifact: UpdateArtifact, stagingDir: string): Promise<string>;
export declare function launchQuitFirstInstaller(opts: {
    stagedPath: string;
    targetExe: string;
    currentPid: number;
    stagingDir: string;
    relaunchAfterInstall?: boolean;
    extraInstallerArgs?: string[];
}): void;
export declare function isNewerVersion(candidate: string, current: string): boolean;
export declare function verifyLocalFileSha256(filePath: string, expectedHex: string): boolean;
