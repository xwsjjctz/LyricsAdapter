import type { TFunction } from 'i18next';
import type { SettingsSectionId } from '../types/settingsPanel';
import type { PlaylistInfo } from '../services/online/onlineMusicProvider';
import type { Language } from '../i18n';
import type { PaletteCommand } from '../types/paletteCommand';
import type { CloudSourceId } from '../shared/cloudSources';

export type PaletteSourceSlot = 'local' | 'online';

export interface CloudSourceEntry {
  id: CloudSourceId;
  title: string;
  trackCount: number;
  keywords: string[];
  coverUrl?: string;
}

export interface PlaylistEntry {
  playlist: PlaylistInfo;
  hidden: boolean;
}

/** Everything the feature commands can do; the shell supplies live callbacks. */
export interface AppCommandDeps {
  trackCounts: Record<PaletteSourceSlot, number>;
  switchSource: (slot: PaletteSourceSlot) => void;
  cloudSources: readonly CloudSourceEntry[];
  switchCloudSource: (source: CloudSourceId) => void;
  playlists: readonly PlaylistEntry[];
  openPlaylist: (playlist: PlaylistInfo) => void;
  togglePlaylistHidden: (playlist: PlaylistInfo) => void;
  importFiles: () => void;
  /** Present only where a folder can be imported: the desktop app, outside the cloud source. */
  importFolder?: (() => void) | undefined;
  importDisabled: boolean;
  reloadFiles: () => void;
  hasUnavailableTracks: boolean;
  /** Whether lyrics are looked up for local songs that have none. */
  lyricsAutoMatch: boolean;
  toggleLyricsAutoMatch: () => void;
  /** Present only while the shown list can be multi-selected. */
  selectTracks?: (() => void) | undefined;
  /** Present only while the cloud source is shown. */
  refreshCloud?: (() => void) | undefined;
  /** Present only while the shown list has tracks to play. */
  playAll?: (() => void) | undefined;
  shuffleAll?: (() => void) | undefined;
  /** Present only while a track is playing: scroll (or switch source) to it. */
  locateCurrentTrack?: (() => void) | undefined;
  toggleFocusMode: () => void;
  toggleWindowOrientation?: (() => void) | undefined;
  togglePlaybackMode: () => void;
  toggleMute: () => void;
  isDark: boolean;
  toggleColorMode: () => void;
  languages: readonly { value: Language; nativeLabel: string }[];
  currentLanguage: string;
  setLanguage: (language: Language) => void;
  openSettings: (section: SettingsSectionId) => void;
  libraryLayout: 'wall' | 'list';
  setLibraryLayout: (layout: 'wall' | 'list') => void;
}

const SETTINGS_SECTIONS: { id: SettingsSectionId; icon: string; titleKey: string; keywords: string[] }[] = [
  { id: 'general', icon: 'tune', titleKey: 'settings.nav.general', keywords: ['general', 'settings', 'download', 'folder', '下载'] },
  { id: 'plugins', icon: 'extension', titleKey: 'settings.nav.plugins', keywords: ['plugin', 'plugins', 'extension', 'install', 'update', 'online', 'qq', 'netease', 'login', 'cookie', '插件', '安装', '更新', '登录'] },
  { id: 'cloud', icon: 'cloud', titleKey: 'settings.nav.cloud', keywords: ['webdav', '123pan', 'gdrive', 'google drive', 'cloud', '云端'] },
  { id: 'focus', icon: 'science', titleKey: 'settings.nav.experimental', keywords: ['experimental', 'focus', 'lyrics'] },
  { id: 'shortcuts', icon: 'keyboard', titleKey: 'settings.shortcuts.title', keywords: ['shortcuts', 'keyboard', 'hotkey'] },
];

function sourceCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  const localCommand: PaletteCommand = {
    id: 'source.local',
    title: t('palette.command.switchSource', { source: t('sidebar.local') }),
    icon: 'hard_drive',
    group: 'library',
    keywords: ['local', 'library'],
    detail: String(deps.trackCounts.local),
    run: () => deps.switchSource('local'),
  };
  const cloudCommands: PaletteCommand[] = deps.cloudSources.map(entry => ({
    id: `source.cloud.${entry.id}`,
    title: t('palette.command.switchSource', { source: entry.title }),
    icon: 'cloud',
    ...(entry.coverUrl ? { coverUrl: entry.coverUrl } : {}),
    group: 'library',
    keywords: entry.keywords,
    detail: String(entry.trackCount),
    run: () => deps.switchCloudSource(entry.id),
  }));
  const onlineCommand: PaletteCommand = {
    id: 'source.online',
    title: t('palette.command.switchSource', { source: t('sidebar.online') }),
    icon: 'history',
    group: 'library',
    keywords: ['online', 'recent'],
    detail: String(deps.trackCounts.online),
    run: () => deps.switchSource('online'),
  };
  return [localCommand, ...cloudCommands, onlineCommand];
}

function playlistCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  const visible = deps.playlists.filter(entry => !entry.hidden);
  return [
    {
      id: 'playlist.open',
      title: t('palette.command.openPlaylist'),
      icon: 'queue_music',
      group: 'library',
      keywords: ['playlist'],
      detail: String(visible.length),
      children: () => visible.map(({ playlist }) => ({
        id: `playlist.open.${playlist.source}.${playlist.id}`,
        title: playlist.name,
        icon: 'queue_music',
        coverUrl: playlist.coverUrl,
        group: 'library',
        detail: String(playlist.songCount),
        run: () => deps.openPlaylist(playlist),
      })),
    },
    {
      id: 'playlist.manage',
      title: t('palette.command.managePlaylists'),
      icon: 'visibility',
      group: 'library',
      keywords: ['playlist', 'hide', 'show'],
      children: () => deps.playlists.map(({ playlist, hidden }) => ({
        id: `playlist.toggle.${playlist.source}.${playlist.id}`,
        title: playlist.name,
        icon: hidden ? 'visibility_off' : 'visibility',
        group: 'library',
        detail: hidden ? t('palette.state.hidden') : t('palette.state.shown'),
        keepOpen: true,
        run: () => deps.togglePlaylistHidden(playlist),
      })),
    },
  ];
}

function libraryCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  const commands: PaletteCommand[] = [];
  if (!deps.importDisabled) {
    commands.push({
      id: 'library.import', title: t('sidebar.importFiles'), icon: 'library_add', group: 'library',
      keywords: ['import', 'add', 'files'], shortcut: 'importMusic', run: deps.importFiles,
    });
  }
  if (!deps.importDisabled && deps.importFolder) {
    commands.push({
      id: 'library.importFolder', title: t('sidebar.importFolder'), icon: 'create_new_folder', group: 'library',
      keywords: ['import', 'add', 'folder', 'directory', 'scan', '文件夹', '目录'], run: deps.importFolder,
    });
  }
  if (deps.selectTracks) {
    commands.push({
      id: 'library.select', title: t('library.selectMultiple'), icon: 'checklist', group: 'library',
      keywords: ['select', 'multiple', 'remove', 'batch'], run: deps.selectTracks,
    });
  }
  if (deps.refreshCloud) {
    commands.push({
      id: 'library.refreshCloud', title: t('palette.command.refreshCloud'), icon: 'sync', group: 'library',
      keywords: ['refresh', 'sync', 'cloud', 'webdav'], run: deps.refreshCloud,
    });
  }
  commands.push({
    id: 'library.lyricsAutoMatch', title: t('palette.command.lyricsAutoMatch'), icon: 'lyrics', group: 'library',
    keywords: ['lyrics', 'lrc', 'match', 'find', 'auto', 'online', '歌词', '匹配'],
    detail: t(deps.lyricsAutoMatch ? 'palette.state.on' : 'palette.state.off'),
    keepOpen: true, run: deps.toggleLyricsAutoMatch,
  });
  if (deps.hasUnavailableTracks) {
    commands.push({
      id: 'library.reload', title: t('sidebar.reloadFiles'), icon: 'refresh', group: 'library',
      keywords: ['reload', 'refresh', 'missing'], run: deps.reloadFiles,
    });
  }
  return commands;
}

function playbackCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  const commands: PaletteCommand[] = [];
  if (deps.playAll) {
    commands.push({ id: 'playback.playAll', title: t('library.playAll'), icon: 'play_arrow', group: 'playback', keywords: ['play all'], run: deps.playAll });
  }
  if (deps.shuffleAll) {
    commands.push({ id: 'playback.shuffleAll', title: t('library.shuffleAll'), icon: 'shuffle', group: 'playback', keywords: ['shuffle'], run: deps.shuffleAll });
  }
  if (deps.locateCurrentTrack) {
    commands.push({
      id: 'playback.locate', title: t('library.locateToCurrent'), icon: 'my_location', group: 'playback',
      keywords: ['locate', 'now playing', 'current', 'scroll'], run: deps.locateCurrentTrack,
    });
  }
  commands.push(
    {
      id: 'playback.focusMode', title: t('titleBar.enterFocusMode'), icon: 'fullscreen', group: 'playback',
      keywords: ['focus', 'lyrics', 'immersive'], shortcut: 'toggleFocusMode', run: deps.toggleFocusMode,
    },
    {
      id: 'playback.mode', title: t('shortcut.togglePlaybackMode'), icon: 'repeat', group: 'playback',
      keywords: ['repeat', 'shuffle', 'mode'], shortcut: 'togglePlaybackMode', keepOpen: true, run: deps.togglePlaybackMode,
    },
    {
      id: 'playback.mute', title: t('shortcut.toggleMute'), icon: 'volume_off', group: 'playback',
      keywords: ['mute', 'volume'], shortcut: 'toggleMute', keepOpen: true, run: deps.toggleMute,
    },
  );
  return commands;
}

function appearanceCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  return [
    {
      id: 'appearance.colorMode', title: t('palette.command.toggleColorMode'),
      icon: deps.isDark ? 'light_mode' : 'dark_mode', group: 'appearance',
      keywords: ['dark', 'light', 'theme', 'night', 'day', '黑白', '深色', '浅色', '夜间', '白天'],
      detail: t(deps.isDark ? 'palette.state.dark' : 'palette.state.light'),
      keepOpen: true, run: deps.toggleColorMode,
    },
    {
      id: 'appearance.language', title: t('settings.language'), icon: 'translate', group: 'appearance',
      keywords: ['language', 'locale'],
      detail: deps.languages.find(option => option.value === deps.currentLanguage)?.nativeLabel,
      children: () => deps.languages.map(option => ({
        id: `appearance.language.${option.value}`,
        title: option.nativeLabel,
        icon: option.value === deps.currentLanguage ? 'check' : 'translate',
        group: 'appearance',
        run: () => deps.setLanguage(option.value),
      })),
    },
  ];
}

function settingsCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  return [
    {
      id: 'settings.open', title: t('settings.title'), icon: 'settings', group: 'settings',
      keywords: ['settings', 'preferences'], shortcut: 'gotoSettings', run: () => deps.openSettings('general'),
    },
    ...SETTINGS_SECTIONS.map(section => ({
      id: `settings.${section.id}`,
      title: `${t('settings.title')} › ${t(section.titleKey)}`,
      icon: section.icon,
      group: 'settings' as const,
      keywords: section.keywords,
      run: () => deps.openSettings(section.id),
    })),
    {
      id: 'settings.about', title: t('settings.about'), icon: 'info', group: 'settings',
      keywords: ['about', 'version', 'update'], run: () => deps.openSettings('general'),
    },
  ];
}

function navigationCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  const onList = deps.libraryLayout === 'list';
  const commands: PaletteCommand[] = [
    {
      id: 'navigation.layout', title: t(onList ? 'palette.command.useWallLayout' : 'palette.command.useListLayout'),
      icon: onList ? 'auto_awesome_mosaic' : 'view_list', group: 'navigation', shortcut: 'toggleLibraryLayout',
      keywords: ['wall', 'list', 'poster', 'cover', 'grid', 'classic', 'legacy', 'traditional', 'rows', 'layout', 'home', 'library', 'back', '瀑布流', '列表视图', '布局', 'classic list'],
      run: () => deps.setLibraryLayout(onList ? 'wall' : 'list'),
    },
  ];
  if (deps.toggleWindowOrientation) {
    commands.push({
      id: 'navigation.orientation', title: t('shortcut.toggleWindowOrientation'), icon: 'screen_rotation',
      group: 'navigation', shortcut: 'toggleWindowOrientation',
      keywords: ['portrait', 'landscape', 'orientation', 'window', '横屏', '竖屏', '窗口'],
      run: deps.toggleWindowOrientation,
    });
  }
  return commands;
}

/** The full feature list, ordered by group as the palette shows it. */
export function buildAppCommands(deps: AppCommandDeps, t: TFunction): PaletteCommand[] {
  return [
    ...navigationCommands(deps, t),
    ...sourceCommands(deps, t),
    ...playlistCommands(deps, t),
    ...libraryCommands(deps, t),
    ...playbackCommands(deps, t),
    ...appearanceCommands(deps, t),
    ...settingsCommands(deps, t),
  ];
}
