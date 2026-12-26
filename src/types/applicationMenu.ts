import type { ShortcutAction } from '../constants/shortcuts';

export type ApplicationMenuAction = Extract<ShortcutAction,
  'importMusic' | 'focusSearch' | 'toggleFocusMode' | 'toggleWindowOrientation' | 'toggleCommandPalette' | 'cyclePlaylists' | 'gotoSettings'
> | 'showShortcuts';
