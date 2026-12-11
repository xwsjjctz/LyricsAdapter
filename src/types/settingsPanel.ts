export type SettingsSectionId = 'general' | 'plugins' | 'cloud' | 'focus' | 'shortcuts';

/**
 * A card inside the cloud settings section that a caller wants to land on.
 * `openSettings('cloud', 'gdrive')` scrolls the sheet to the Drive card.
 */
export type SettingsFocusBlock = 'gdrive' | 'webdav';
