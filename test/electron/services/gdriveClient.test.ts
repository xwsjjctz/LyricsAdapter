import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

const authMock = vi.hoisted(() => ({
  getValidAccessToken: vi.fn(async () => 'test-access-token'),
}));

vi.mock('../../../electron/services/gdriveAuth', () => ({
  gdriveAuth: authMock,
}));

import {
  RecursiveFolderDiscoveryStrategy,
  checkFolderChanges,
} from '../../../electron/services/gdriveClient';

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

describe('electron/services/gdriveClient changes.list incremental discovery', () => {
  const fetchMock = vi.fn();

  beforeEach(() => {
    vi.clearAllMocks();
    vi.stubGlobal('fetch', fetchMock);
  });

  afterEach(() => {
    vi.unstubAllGlobals();
  });

  it('captures startPageToken BEFORE walking folders and records visitedFolderIds & hasShortcuts', async () => {
    const callUrls: string[] = [];
    fetchMock.mockImplementation(async (url: string) => {
      callUrls.push(url);
      if (url.includes('/changes/startPageToken')) {
        return jsonResponse({ startPageToken: 'tok-start-42' });
      }
      if (url.includes('/files/root-folder?')) {
        return jsonResponse({
          id: 'root-folder',
          name: 'Music',
          mimeType: 'application/vnd.google-apps.folder',
        });
      }
      if (url.includes('/files?') && url.includes('root-folder')) {
        return jsonResponse({
          files: [
            {
              id: 'sub-folder',
              name: 'Album',
              mimeType: 'application/vnd.google-apps.folder',
              parents: ['root-folder'],
            },
            {
              id: 'song-1',
              name: 'Track.flac',
              mimeType: 'audio/flac',
              size: '1234',
              modifiedTime: '2026-01-01T00:00:00Z',
              md5Checksum: 'm1',
              parents: ['root-folder'],
            },
          ],
        });
      }
      if (url.includes('/files?') && url.includes('sub-folder')) {
        return jsonResponse({ files: [] });
      }
      throw new Error(`Unexpected fetch URL: ${url}`);
    });

    const strategy = new RecursiveFolderDiscoveryStrategy();
    const result = await strategy.scanAudioFiles('root-folder');

    expect(callUrls[0]).toContain('/drive/v3/changes/startPageToken');
    expect(callUrls[0]).toContain('supportsAllDrives=true');
    expect(callUrls[0]).toContain('includeItemsFromAllDrives=true');
    expect(result.startPageToken).toBe('tok-start-42');
    expect(result.visitedFolderIds).toEqual(['root-folder', 'sub-folder']);
    expect(result.hasShortcuts).toBe(false);
    expect(result.files).toHaveLength(1);
  });

  it('marks hasShortcuts=true when a shortcut is encountered during scan', async () => {
    fetchMock.mockImplementation(async (url: string) => {
      if (url.includes('/changes/startPageToken')) {
        return jsonResponse({ startPageToken: 'tok-99' });
      }
      if (url.includes('/files/root-folder?')) {
        return jsonResponse({
          id: 'root-folder',
          name: 'Music',
          mimeType: 'application/vnd.google-apps.folder',
        });
      }
      if (url.includes('/files?') && url.includes('root-folder')) {
        return jsonResponse({
          files: [
            {
              id: 'shortcut-1',
              name: 'Shared Link',
              mimeType: 'application/vnd.google-apps.shortcut',
              shortcutDetails: {
                targetId: 'target-folder',
                targetMimeType: 'application/vnd.google-apps.folder',
              },
            },
          ],
        });
      }
      if (url.includes('/files?') && url.includes('target-folder')) {
        return jsonResponse({ files: [] });
      }
      throw new Error(`Unexpected fetch URL: ${url}`);
    });

    const strategy = new RecursiveFolderDiscoveryStrategy();
    const result = await strategy.scanAudioFiles('root-folder');

    expect(result.hasShortcuts).toBe(true);
    expect(result.visitedFolderIds).toEqual(['root-folder', 'target-folder']);
  });

  it('returns unchanged when there are no changes or only unrelated Drive changes', async () => {
    fetchMock.mockResolvedValueOnce(jsonResponse({
      newStartPageToken: 'tok-200',
      changes: [
        {
          fileId: 'unrelated-doc',
          removed: false,
          file: { id: 'unrelated-doc', parents: ['other-folder'], trashed: false, mimeType: 'application/pdf' },
        },
      ],
    }));

    const result = await checkFolderChanges({
      pageToken: 'tok-100',
      knownFolderIds: ['music-root', 'album-1'],
      knownFileIds: ['song-1'],
    });

    expect(result).toEqual({ status: 'unchanged', newStartPageToken: 'tok-200' });
  });

  it('returns changed when a known file is removed or a new file is added under a known folder', async () => {
    // Case 1: known file removed
    fetchMock.mockResolvedValueOnce(jsonResponse({
      newStartPageToken: 'tok-201',
      changes: [{ fileId: 'song-1', removed: true }],
    }));

    const removedRes = await checkFolderChanges({
      pageToken: 'tok-100',
      knownFolderIds: ['music-root'],
      knownFileIds: ['song-1'],
    });
    expect(removedRes).toEqual({ status: 'changed', newStartPageToken: 'tok-201' });

    // Case 2: new file added with parent in knownFolderIds
    fetchMock.mockResolvedValueOnce(jsonResponse({
      newStartPageToken: 'tok-202',
      changes: [
        {
          fileId: 'new-song',
          removed: false,
          file: { id: 'new-song', parents: ['album-1'], trashed: false, mimeType: 'audio/mpeg' },
        },
      ],
    }));

    const addedRes = await checkFolderChanges({
      pageToken: 'tok-201',
      knownFolderIds: ['music-root', 'album-1'],
      knownFileIds: ['song-1'],
    });
    expect(addedRes).toEqual({ status: 'changed', newStartPageToken: 'tok-202' });
  });

  it('returns rescan-required on HTTP 410 or 400 (expired/invalid pageToken)', async () => {
    fetchMock.mockResolvedValueOnce(jsonResponse({ error: { message: 'Gone' } }, 410));
    const goneRes = await checkFolderChanges({
      pageToken: 'expired-token',
      knownFolderIds: ['music-root'],
      knownFileIds: [],
    });
    expect(goneRes).toEqual({ status: 'rescan-required' });

    fetchMock.mockResolvedValueOnce(jsonResponse({ error: { message: 'Invalid Value' } }, 400));
    const badRes = await checkFolderChanges({
      pageToken: 'bad-token',
      knownFolderIds: ['music-root'],
      knownFileIds: [],
    });
    expect(badRes).toEqual({ status: 'rescan-required' });
  });

  it('returns rescan-required when changes exceed 5 pages', async () => {
    for (let page = 1; page <= 5; page++) {
      fetchMock.mockResolvedValueOnce(jsonResponse({
        nextPageToken: `page-${page + 1}`,
        changes: [
          {
            fileId: `other-${page}`,
            file: { id: `other-${page}`, parents: ['unrelated'] },
          },
        ],
      }));
    }

    const res = await checkFolderChanges({
      pageToken: 'page-1',
      knownFolderIds: ['music-root'],
      knownFileIds: ['song-1'],
    });

    expect(fetchMock).toHaveBeenCalledTimes(5);
    expect(res).toEqual({ status: 'rescan-required' });
  });
});
