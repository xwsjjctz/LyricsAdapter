import { useCallback, useEffect, useRef, useState } from 'react';
import { ViewMode } from '../types';
import type { SettingsFocusBlock, SettingsSectionId } from '../types/settingsPanel';
import { useFloatingPanel } from './useFloatingPanel';
import { useGsapButtonBounce } from './useGsapButtonBounce';
import { useGsapPageTransition } from './useGsapPageTransition';
import { commandPalette } from './useCommandPalette';
import { useWindowFocus } from './useWindowFocus';
import { settingsManager, type LibraryMode } from '../services/storage/settingsManager';

export function useAppUI() {
  useGsapButtonBounce();

  // The poster wall is the home page; other pages open from the command palette.
  const [viewMode, setViewMode] = useState<ViewMode>(ViewMode.WALL);
  const [isFocusMode, setIsFocusMode] = useState(false);
  // Settings float over the current wall instead of replacing it.
  const [settingsSection, setSettingsSection] = useState<SettingsSectionId | null>(null);
  // Optional card inside the cloud section to scroll to (Drive vs WebDAV).
  const [settingsBlock, setSettingsBlock] = useState<SettingsFocusBlock | null>(null);
  const [autoLocateToken, setAutoLocateToken] = useState(0);
  // Pending "locate now playing" for the wall; cleared once the wall has scrolled.
  const [locateRequest, setLocateRequest] = useState<number | null>(null);
  const locateTokenRef = useRef(0);
  const isWindowFocused = useWindowFocus();
  const floatingPanel = useFloatingPanel();
  const { containerRef: pageContentRef, navigate: transitionToView } = useGsapPageTransition(
    viewMode,
    setViewMode,
  );

  // Library page presentation: the poster wall (default) or the classic list.
  // Only an explicit switch persists it; page navigation never does.
  const [libraryLayout, setLibraryLayoutState] = useState<LibraryMode>(() => settingsManager.getLibraryMode());
  useEffect(() => {
    const sync = () => setLibraryLayoutState(settingsManager.getLibraryMode());
    void settingsManager.ensureLoaded?.().then(sync);
    return settingsManager.subscribe(sync);
  }, []);
  const setLibraryLayout = useCallback((layout: LibraryMode) => {
    setLibraryLayoutState(layout);
    void settingsManager.setLibraryMode(layout);
  }, []);

  const markTrackSwitch = useCallback(() => {
    setAutoLocateToken(prev => prev + 1);
  }, []);
  const requestLocate = useCallback(() => {
    setLocateRequest(++locateTokenRef.current);
  }, []);
  const handleLocateRequestHandled = useCallback((token: number) => {
    setLocateRequest(current => (current === token ? null : current));
  }, []);

  const handleNavigate = useCallback((mode: ViewMode) => {
    transitionToView(mode);
    setIsFocusMode(false);
    setSettingsSection(null);
    setSettingsBlock(null);
  }, [transitionToView]);

  // Settings and the command palette replace each other: opening either one
  // closes the other, whichever shortcut or command asked for it.
  const openSettings = useCallback((section: SettingsSectionId = 'general', block?: SettingsFocusBlock) => {
    commandPalette.close();
    setSettingsSection(section);
    setSettingsBlock(block ?? null);
    setIsFocusMode(false);
  }, []);
  const closeSettings = useCallback(() => {
    setSettingsSection(null);
    setSettingsBlock(null);
  }, []);
  // Focus Mode and settings replace each other too: entering Focus Mode from anywhere
  // (control bar cover, title bar, menu, shortcut) closes the sheet or native panel.
  useEffect(() => { if (isFocusMode) setSettingsSection(null); }, [isFocusMode]);
  /** The settings shortcut: opens the sheet, or closes it when already open. */
  const toggleSettings = useCallback(() => {
    commandPalette.close();
    setSettingsSection(current => (current ? null : 'general'));
    setSettingsBlock(null);
    setIsFocusMode(false);
  }, []);

  return {
    viewMode,
    setViewMode,
    transitionToView,
    pageContentRef,
    isFocusMode,
    setIsFocusMode,
    autoLocateToken,
    markTrackSwitch,
    libraryLayout,
    setLibraryLayout,
    locateRequest,
    requestLocate,
    handleLocateRequestHandled,
    isWindowFocused,
    floatingPanel,
    handleNavigate,
    settingsSection,
    settingsBlock,
    openSettings,
    closeSettings,
    toggleSettings,
  };
}
