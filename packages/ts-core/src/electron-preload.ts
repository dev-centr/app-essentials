import type { AppEssentialsBridge } from './types.js';

export function exposeAppEssentials(): AppEssentialsBridge {
  throw new Error('Use @devcentr/app-essentials/electron/preload from Electron preload context');
}
