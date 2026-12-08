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
export declare function initElectronAppEssentials(electron: ElectronLike, opts: AppEssentialsOptions): AppEssentialsManager;
