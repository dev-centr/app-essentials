import type { AppEssentialsBridge } from './types.js';
export type TauriInvokeFn = <T>(cmd: string, args?: Record<string, unknown>) => Promise<T>;
export declare function createTauriAppEssentialsClient(invokeFn?: TauriInvokeFn): AppEssentialsBridge;
