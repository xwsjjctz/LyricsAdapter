import { useEffect, useCallback, useRef } from 'react';
import { logger } from '../services/logger';
import { shortcutManager, ShortcutAction } from '../services/shortcuts';
import { getDesktopAPI } from '../services/desktopAdapter';

interface UseShortcutsProps {
  isFocusMode: boolean;
  isPlaying: boolean;
  setIsFocusMode: (value: boolean) => void;
  openSettings: () => void;
  importMusic?: () => void;
  showShortcuts?: () => void;
  togglePlay: () => void;
  skipForward: () => void;
  skipBackward: () => void;
  handleSeek: (time: number) => void;
  volume: number;
  setVolume: (volume: number) => void;
  handleToggleMute: () => void;
  handleTogglePlaybackMode: () => void;
  toggleLibraryLayoutRef?: React.RefObject<(() => void) | null>;
  searchInputRef?: React.RefObject<HTMLInputElement | null>;
  /** Cmd+K toggles the command palette; Cmd+F opens it on the music search. */
  toggleCommandPalette?: () => void;
  openMusicSearch?: () => void;
  currentTime: number;
  duration: number;
}

export const useShortcuts = ({
  isFocusMode,
  isPlaying: _isPlaying,
  setIsFocusMode,
  openSettings,
  importMusic,
  showShortcuts,
  togglePlay,
  skipForward,
  skipBackward,
  handleSeek,
  volume,
  setVolume,
  handleToggleMute,
  handleTogglePlaybackMode,
  searchInputRef: _searchInputRef,
  toggleLibraryLayoutRef,
  toggleCommandPalette,
  openMusicSearch,
  currentTime,
  duration
}: UseShortcutsProps) => {
  const shortcutsRef = useRef(shortcutManager.getAllShortcuts());
  
  // Use refs to avoid stale closures for all values and callbacks
  const currentTimeRef = useRef(currentTime);
  const durationRef = useRef(duration);
  const volumeRef = useRef(volume);
  const isFocusModeRef = useRef(isFocusMode);
  const togglePlayRef = useRef(togglePlay);
  const skipForwardRef = useRef(skipForward);
  const skipBackwardRef = useRef(skipBackward);
  const handleSeekRef = useRef(handleSeek);
  const setVolumeRef = useRef(setVolume);
  const handleToggleMuteRef = useRef(handleToggleMute);
  const handleTogglePlaybackModeRef = useRef(handleTogglePlaybackMode);
  const setIsFocusModeRef = useRef(setIsFocusMode);
  const openSettingsRef = useRef(openSettings);
  const toggleCommandPaletteRef = useRef(toggleCommandPalette);
  const openMusicSearchRef = useRef(openMusicSearch);
  const importMusicRef = useRef(importMusic);
  const showShortcutsRef = useRef(showShortcuts);
  importMusicRef.current = importMusic;
  showShortcutsRef.current = showShortcuts;
  toggleCommandPaletteRef.current = toggleCommandPalette;
  openMusicSearchRef.current = openMusicSearch;
  
  // Update refs when values change
  useEffect(() => { currentTimeRef.current = currentTime; }, [currentTime]);
  useEffect(() => { durationRef.current = duration; }, [duration]);
  useEffect(() => { volumeRef.current = volume; }, [volume]);
  useEffect(() => { isFocusModeRef.current = isFocusMode; }, [isFocusMode]);
  useEffect(() => { togglePlayRef.current = togglePlay; }, [togglePlay]);
  useEffect(() => { skipForwardRef.current = skipForward; }, [skipForward]);
  useEffect(() => { skipBackwardRef.current = skipBackward; }, [skipBackward]);
  useEffect(() => { handleSeekRef.current = handleSeek; }, [handleSeek]);
  useEffect(() => { setVolumeRef.current = setVolume; }, [setVolume]);
  useEffect(() => { handleToggleMuteRef.current = handleToggleMute; }, [handleToggleMute]);
  useEffect(() => { handleTogglePlaybackModeRef.current = handleTogglePlaybackMode; }, [handleTogglePlaybackMode]);
  useEffect(() => { setIsFocusModeRef.current = setIsFocusMode; }, [setIsFocusMode]);
  useEffect(() => { openSettingsRef.current = openSettings; }, [openSettings]);

  // Keep shortcuts up to date
  useEffect(() => {
    const unsubscribe = shortcutManager.subscribe(() => {
      shortcutsRef.current = shortcutManager.getAllShortcuts();
    });
    return unsubscribe;
  }, []);

  const handleShortcut = useCallback((event: KeyboardEvent) => {
    // Debug log
    logger.debug('[Shortcuts] Key pressed:', event.key, 'code:', event.code, 'ctrl:', event.ctrlKey, 'meta:', event.metaKey, 'alt:', event.altKey);
    
    // In text-editing fields, only skip shortcuts without modifier keys.
    // Non-text controls such as sliders should still allow player shortcuts;
    // otherwise Space scrolls the settings page after dragging a range input.
    // Modifier-key combos (Cmd/Ctrl/Alt) are application-level and should still fire
    const target = event.target as HTMLElement;
    const isTypingInput = target instanceof HTMLInputElement
      ? ![
          'button',
          'checkbox',
          'color',
          'file',
          'image',
          'radio',
          'range',
          'reset',
          'submit',
        ].includes(target.type)
      : false;
    const isInputElement =
      isTypingInput ||
      target.tagName === 'TEXTAREA' ||
      target.isContentEditable;
    if (
      isInputElement &&
      !event.metaKey &&
      !event.ctrlKey &&
      !event.altKey
    ) {
      logger.debug('[Shortcuts] Input focused without modifier, ignoring shortcut');
      return;
    }

    // Get current shortcuts config
    const shortcuts = shortcutsRef.current;

    // Check each shortcut
    for (const [action, _config] of Object.entries(shortcuts)) {
      if (shortcutManager.matchesShortcut(action as ShortcutAction, event)) {
        if (action === 'toggleWindowOrientation' && (!getDesktopAPI()?.toggleWindowOrientation || event.repeat)) return;
        logger.debug('[Shortcuts] Matched action:', action);
        event.preventDefault();
        if (action === 'toggleLibraryLayout' && event.repeat) return;
        handleAction(action as ShortcutAction);
        return;
      }
    }
  }, []);

  const handleAction = useCallback((action: ShortcutAction) => {
    logger.debug('[Shortcuts] Action triggered:', action);
    
    // Get current values and callbacks from refs to avoid stale closures
    const currentTime = currentTimeRef.current;
    const duration = durationRef.current;
    const volume = volumeRef.current;
    const isFocusMode = isFocusModeRef.current;
    const togglePlay = togglePlayRef.current;
    const skipForward = skipForwardRef.current;
    const skipBackward = skipBackwardRef.current;
    const handleSeek = handleSeekRef.current;
    const setVolume = setVolumeRef.current;
    const handleToggleMute = handleToggleMuteRef.current;
    const handleTogglePlaybackMode = handleTogglePlaybackModeRef.current;
    const setIsFocusMode = setIsFocusModeRef.current;


    switch (action) {
      case 'importMusic':
        importMusicRef.current?.();
        break;
      case 'playPause':
        togglePlay();
        break;

      case 'skipForward':
        skipForward();
        break;

      case 'skipBackward':
        skipBackward();
        break;

      case 'seekForward5s':
        handleSeek(Math.min(currentTime + 5, duration || Infinity));
        break;

      case 'seekBackward5s':
        handleSeek(Math.max(currentTime - 5, 0));
        break;

      case 'seekForward30s':
        handleSeek(Math.min(currentTime + 30, duration || Infinity));
        break;

      case 'seekBackward30s':
        handleSeek(Math.max(currentTime - 30, 0));
        break;

      case 'volumeUp':
        setVolume(Math.min(volume + 0.01, 1));
        break;

      case 'volumeDown':
        setVolume(Math.max(volume - 0.01, 0));
        break;

      case 'volumeUp10':
        setVolume(Math.min(volume + 0.1, 1));
        break;

      case 'volumeDown10':
        setVolume(Math.max(volume - 0.1, 0));
        break;

      case 'toggleMute':
        handleToggleMute();
        break;

      case 'togglePlaybackMode':
        handleTogglePlaybackMode();
        break;

      case 'toggleFocusMode':
        setIsFocusMode(!isFocusMode);
        break;

      case 'toggleLibraryLayout':
        toggleLibraryLayoutRef?.current?.();
        break;

      case 'toggleWindowOrientation':
        void getDesktopAPI()?.toggleWindowOrientation?.();
        break;

      case 'toggleCommandPalette':
        toggleCommandPaletteRef.current?.();
        break;

      case 'focusSearch':
        openMusicSearchRef.current?.();
        break;

      case 'gotoSettings':
        openSettingsRef.current();
        break;
    }
  }, []);

  useEffect(() => getDesktopAPI()?.ipc?.applicationMenu?.onAction(action => {
    if (action === 'showShortcuts') showShortcutsRef.current?.();
    else if (action !== 'cyclePlaylists') handleAction(action);
  }), [handleAction]);

  // Subscribe to keyboard events
  useEffect(() => {
    // Use native keyboard events for both browser and desktop mode
    // This is more reliable than IPC for handling all keyboard shortcuts
    window.addEventListener('keydown', handleShortcut);
    return () => window.removeEventListener('keydown', handleShortcut);
  }, [handleShortcut]);

  return { handleShortcut };
};
