import { cleanup, render, screen } from '@testing-library/react';
import { afterEach, describe, expect, it, vi } from 'vitest';
import GDriveSection from '@/components/settings/sections/GDriveSection';
import type { GDriveSettingsModel } from '@/components/settings/hooks/useGDriveSettings';
import type { SettingsTheme } from '@/components/settings/shared';
import type { GDriveStatus } from '@/shared/gdrive';

vi.mock('react-i18next', () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) => (options ? `${key} ${JSON.stringify(options)}` : key),
  }),
}));

const theme = {
  colors: {
    backgroundCard: '#111', borderLight: '#333', textSecondary: '#aaa', textMuted: '#888', textPrimary: '#fff',
  },
  isBrutalistTheme: false,
  rangeClassName: '',
  rangeStyle: () => ({}),
  inputStyle: {},
  inputFocus: () => {},
  inputBlur: () => {},
} as unknown as SettingsTheme;

const status = (patch: Partial<GDriveStatus> = {}): GDriveStatus => ({
  configured: true,
  hasClientSecret: true,
  authorized: true,
  accountEmail: 'owner@example.com',
  clientId: 'client.apps.googleusercontent.com',
  folderId: null,
  folderName: null,
  ...patch,
});

function model(overrides: Partial<GDriveSettingsModel> = {}): GDriveSettingsModel {
  return {
    available: true,
    status: status(),
    clientId: 'client.apps.googleusercontent.com',
    clientSecret: '',
    hasStoredSecret: true,
    clearStoredSecret: false,
    folderId: null,
    folderName: null,
    currentFolderId: 'folder-2',
    currentFolderSelected: false,
    crumbs: [{ id: 'root', name: 'My Drive' }, { id: 'folder-2', name: 'LyricsAdapterPOC' }],
    folders: [],
    folderError: null,
    syncState: { status: 'idle', message: '', errorCode: null, loaded: 0, total: 0, summary: null, lastSyncAt: null },
    isSaving: false,
    isAuthorizing: false,
    isBrowsing: false,
    isSyncing: false,
    isDirty: false,
    syncError: '',
    message: null,
    setClientId: vi.fn(),
    setClientSecret: vi.fn(),
    toggleClearStoredSecret: vi.fn(),
    saveCredentials: vi.fn(),
    authorize: vi.fn(),
    disconnect: vi.fn(),
    enterFolder: vi.fn(),
    goToParent: vi.fn(),
    refreshFolders: vi.fn(),
    selectCurrentFolder: vi.fn(),
    syncNow: vi.fn(),
    ...overrides,
  };
}

/** A button by (part of) its translated label; the leading icon glyph is part of its name. */
const button = (key: string) => screen.getByRole('button', { name: new RegExp(key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')) });

afterEach(cleanup);

describe('GDriveSection sync gate', () => {
  it('disables sync until a music folder is selected and says what is missing', () => {
    render(<GDriveSection theme={theme} gdrive={model()} />);
    expect(button('settingsDialog.gdriveSync')).toBeDisabled();
    expect(button('settingsDialog.gdriveUseFolder')).toBeEnabled();
    expect(screen.getByText('settingsDialog.gdriveSyncNeedsFolder')).toBeInTheDocument();
  });

  it('enables sync once a folder is selected', () => {
    render(<GDriveSection theme={theme} gdrive={model({
      folderId: 'folder-2',
      folderName: 'LyricsAdapterPOC',
      currentFolderSelected: true,
      status: status({ folderId: 'folder-2', folderName: 'LyricsAdapterPOC' }),
    })} />);
    expect(button('settingsDialog.gdriveSync')).toBeEnabled();
    expect(button('settingsDialog.gdriveUseFolder')).toBeDisabled();
    expect(screen.queryByText('settingsDialog.gdriveSyncNeedsFolder')).not.toBeInTheDocument();
  });
});

describe('GDriveSection failures', () => {
  it('shows a failed sync once, even while the sync state holds its technical detail', () => {
    render(<GDriveSection theme={theme} gdrive={model({
      folderId: 'folder-2',
      syncError: 'settingsDialog.gdriveErrorNoFolder',
      syncState: { status: 'error', message: 'No Google Drive music folder is selected', errorCode: 'no-folder', loaded: 0, total: 0, summary: null, lastSyncAt: null },
    })} />);
    expect(screen.getAllByRole('alert')).toHaveLength(1);
    expect(screen.getByRole('alert')).toHaveTextContent('settingsDialog.gdriveErrorNoFolder');
    expect(screen.queryByText('No Google Drive music folder is selected')).not.toBeInTheDocument();
  });

  it('labels the sign-in as reauthorization while connected', () => {
    render(<GDriveSection theme={theme} gdrive={model()} />);
    expect(button('settingsDialog.gdriveReauthorize')).toBeEnabled();
  });

  it('labels a folder saved without a name by its id, like the sync gate', () => {
    render(<GDriveSection theme={theme} gdrive={model({
      folderId: 'folder-2',
      folderName: null,
      currentFolderSelected: true,
      status: status({ folderId: 'folder-2', folderName: null }),
    })} />);
    expect(screen.getByText('settingsDialog.gdriveCurrentFolder {"name":"folder-2"}')).toBeInTheDocument();
    expect(button('settingsDialog.gdriveSync')).toBeEnabled();
  });
});
