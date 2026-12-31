import type { TFunction } from 'i18next';
import { describe, expect, it, vi } from 'vitest';
import { buildAppCommands, type AppCommandDeps } from '@/commands/buildAppCommands';
import { resolveCommandLevel, searchCommands } from '@/commands/searchCommands';
import type { PaletteCommand } from '@/types/paletteCommand';
import type { PlaylistInfo } from '@/services/online/onlineMusicProvider';

const t = ((key: string, options?: Record<string, unknown>) =>
  options ? `${key}(${Object.values(options).join(',')})` : key) as unknown as TFunction;

const playlist = (id: string, name: string): PlaylistInfo => ({ id, name, coverUrl: `cover://${id}.jpg`, songCount: 3, source: 'netease' });

function deps(overrides: Partial<AppCommandDeps> = {}): AppCommandDeps {
  return {
    trackCounts: { local: 12, online: 4 },
    switchSource: vi.fn(),
    cloudSources: [],
    switchCloudSource: vi.fn(),
    playlists: [
      { playlist: playlist('a', 'Road Trip'), hidden: false },
      { playlist: playlist('b', '深夜'), hidden: true },
    ],
    openPlaylist: vi.fn(),
    togglePlaylistHidden: vi.fn(),
    importFiles: vi.fn(),
    importDisabled: false,
    reloadFiles: vi.fn(),
    hasUnavailableTracks: false,
    lyricsAutoMatch: true,
    toggleLyricsAutoMatch: vi.fn(),
    playAll: vi.fn(),
    shuffleAll: vi.fn(),
    toggleFocusMode: vi.fn(),
    togglePlaybackMode: vi.fn(),
    toggleMute: vi.fn(),
    isDark: true,
    toggleColorMode: vi.fn(),
    languages: [{ value: 'zh', nativeLabel: '中文' }, { value: 'en', nativeLabel: 'English' }],
    currentLanguage: 'zh',
    setLanguage: vi.fn(),
    openSettings: vi.fn(),
    libraryLayout: 'wall',
    setLibraryLayout: vi.fn(),
    ...overrides,
  };
}

const byId = (commands: PaletteCommand[], id: string) => commands.find(command => command.id === id);

describe('buildAppCommands', () => {
  it('offers the orientation shortcut only with desktop window controls', () => {
    expect(byId(buildAppCommands(deps(), t), 'navigation.orientation')).toBeUndefined();
    const toggleWindowOrientation = vi.fn();
    const command = byId(buildAppCommands(deps({ toggleWindowOrientation }), t), 'navigation.orientation');
    expect(command?.shortcut).toBe('toggleWindowOrientation');
    command?.run?.();
    expect(toggleWindowOrientation).toHaveBeenCalledOnce();
  });

  it('covers every migrated entry point', () => {
    const ids = buildAppCommands(deps(), t).map(command => command.id);
    expect(ids).toEqual(expect.arrayContaining([
      'navigation.layout', 'source.local', 'source.online', 'playlist.open', 'playlist.manage',
      'library.import', 'playback.playAll', 'playback.shuffleAll', 'playback.focusMode', 'playback.mode',
      'playback.mute', 'appearance.colorMode', 'appearance.language', 'settings.open', 'settings.general',
      'settings.plugins', 'settings.cloud', 'settings.focus', 'settings.shortcuts', 'settings.about',
    ]));
    expect(ids).not.toContain('source.cloud');
  });

  it('lists configured cloud providers as separate source commands', () => {
    const switchCloudSource = vi.fn();
    const commands = buildAppCommands(deps({
      cloudSources: [
        { id: 'webdav', title: '123Pan', trackCount: 5, keywords: ['cloud', 'webdav', '123pan'] },
        { id: 'gdrive', title: 'Google Drive', trackCount: 8, keywords: ['cloud', 'gdrive', 'google drive'] },
      ],
      switchCloudSource,
    }), t);
    expect(byId(commands, 'source.cloud.webdav')?.detail).toBe('5');
    expect(byId(commands, 'source.cloud.gdrive')?.detail).toBe('8');
    void byId(commands, 'source.cloud.gdrive')?.run?.();
    expect(switchCloudSource).toHaveBeenCalledWith('gdrive');
  });

  it('offers multi-select and cloud refresh only when the shown list supports them', () => {
    expect(buildAppCommands(deps(), t).map(command => command.id)).not.toEqual(
      expect.arrayContaining(['library.select']),
    );
    const selectTracks = vi.fn();
    const refreshCloud = vi.fn();
    const commands = buildAppCommands(deps({ selectTracks, refreshCloud }), t);
    void byId(commands, 'library.select')?.run?.();
    void byId(commands, 'library.refreshCloud')?.run?.();
    expect(selectTracks).toHaveBeenCalled();
    expect(refreshCloud).toHaveBeenCalled();
  });

  it('offers one layout command that switches to the other layout', () => {
    const setLibraryLayout = vi.fn();
    const onWall = buildAppCommands(deps({ setLibraryLayout }), t);
    expect(onWall.filter(command => command.group === 'navigation')).toHaveLength(1);
    expect(byId(onWall, 'navigation.layout')?.shortcut).toBe('toggleLibraryLayout');
    expect(byId(onWall, 'navigation.layout')?.title).toBe('palette.command.useListLayout');
    void byId(onWall, 'navigation.layout')?.run?.();
    expect(setLibraryLayout).toHaveBeenLastCalledWith('list');

    const onList = buildAppCommands(deps({ libraryLayout: 'list', setLibraryLayout }), t);
    expect(onList.filter(command => command.group === 'navigation')).toHaveLength(1);
    expect(byId(onList, 'navigation.layout')?.title).toBe('palette.command.useWallLayout');
    void byId(onList, 'navigation.layout')?.run?.();
    expect(setLibraryLayout).toHaveBeenLastCalledWith('wall');
  });

  it('offers "locate now playing" only while a track is playing', () => {
    expect(byId(buildAppCommands(deps(), t), 'playback.locate')).toBeUndefined();
    const locateCurrentTrack = vi.fn();
    const command = byId(buildAppCommands(deps({ locateCurrentTrack }), t), 'playback.locate');
    expect(command?.title).toBe('library.locateToCurrent');
    void command?.run?.();
    expect(locateCurrentTrack).toHaveBeenCalledTimes(1);
  });

  it('offers folder import only where a folder can be imported', () => {
    expect(byId(buildAppCommands(deps(), t), 'library.importFolder')).toBeUndefined();
    const importFolder = vi.fn();
    const command = byId(buildAppCommands(deps({ importFolder }), t), 'library.importFolder');
    expect(command?.title).toBe('sidebar.importFolder');
    void command?.run?.();
    expect(importFolder).toHaveBeenCalledTimes(1);
    expect(byId(buildAppCommands(deps({ importFolder, importDisabled: true }), t), 'library.importFolder')).toBeUndefined();
  });

  it('shows whether lyrics are looked up automatically and toggles it in place', () => {
    const toggleLyricsAutoMatch = vi.fn();
    const on = byId(buildAppCommands(deps({ toggleLyricsAutoMatch }), t), 'library.lyricsAutoMatch');
    expect(on).toMatchObject({ detail: 'palette.state.on', keepOpen: true });
    void on?.run?.();
    expect(toggleLyricsAutoMatch).toHaveBeenCalledTimes(1);
    expect(byId(buildAppCommands(deps({ lyricsAutoMatch: false }), t), 'library.lyricsAutoMatch')?.detail).toBe('palette.state.off');
  });

  it('omits commands that cannot run right now', () => {
    const ids = buildAppCommands(deps({ importDisabled: true, playAll: undefined, shuffleAll: undefined }), t)
      .map(command => command.id);
    expect(ids).not.toContain('library.import');
    expect(ids).not.toContain('playback.playAll');
    expect(ids).not.toContain('library.reload');
    expect(buildAppCommands(deps({ hasUnavailableTracks: true }), t).map(command => command.id)).toContain('library.reload');
  });

  it('routes sources, settings sections and nested lists to their handlers', () => {
    const handlers = deps();
    const commands = buildAppCommands(handlers, t);
    void byId(commands, 'source.online')!.run!();
    void byId(commands, 'settings.cloud')!.run!();
    expect(handlers.switchSource).toHaveBeenCalledWith('online');
    expect(handlers.openSettings).toHaveBeenCalledWith('cloud');
    expect(byId(commands, 'source.local')!.detail).toBe('12');

    const openable = byId(commands, 'playlist.open')!.children!();
    expect(openable.map(command => command.title)).toEqual(['Road Trip']);
    expect(openable[0]!.coverUrl).toBe('cover://a.jpg');
    void openable[0]!.run!();
    expect(handlers.openPlaylist).toHaveBeenCalledWith(handlers.playlists[0]!.playlist);

    const manageable = byId(commands, 'playlist.manage')!.children!();
    expect(manageable.map(command => command.detail)).toEqual(['palette.state.shown', 'palette.state.hidden']);
    expect(manageable.every(command => command.keepOpen)).toBe(true);

    const languages = byId(commands, 'appearance.language')!.children!();
    void languages[1]!.run!();
    expect(handlers.setLanguage).toHaveBeenCalledWith('en');
  });
});

describe('searchCommands', () => {
  const commands = buildAppCommands(deps(), t);

  it('lists the level unchanged for an empty query', () => {
    expect(searchCommands(commands, '  ').map(hit => hit.command.id)).toEqual(commands.map(command => command.id));
  });

  it('ranks title prefixes first and falls back to keywords', () => {
    const ids = searchCommands(commands, 'settings.title').map(hit => hit.command.id);
    expect(ids[0]).toBe('settings.open');
    expect(searchCommands(commands, 'webdav').map(hit => hit.command.id)).toEqual(
      expect.arrayContaining(['settings.cloud']),
    );
  });

  it('finds nested entries with their parent path', () => {
    const hit = searchCommands(commands, 'English').find(entry => entry.command.id === 'appearance.language.en');
    expect(hit?.path).toEqual(['settings.language']);
    const pinyin = searchCommands(commands, 'sy').find(entry => entry.command.title === '深夜');
    expect(pinyin?.path).toEqual(['palette.command.managePlaylists']);
  });

  it('resolves nested levels from ids and stops at a vanished parent', () => {
    expect(resolveCommandLevel(commands, ['appearance.language'])).toMatchObject({
      trail: ['settings.language'],
      commands: [expect.objectContaining({ title: '中文' }), expect.objectContaining({ title: 'English' })],
    });
    expect(resolveCommandLevel(commands, ['missing']).trail).toEqual([]);
  });
});
