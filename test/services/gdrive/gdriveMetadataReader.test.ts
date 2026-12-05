import { beforeEach, describe, expect, it, vi } from 'vitest';
import type { GDriveAudioFile } from '@/shared/gdrive';

const mocks = vi.hoisted(() => ({
  gdriveGetRange: vi.fn(),
  saveCoverThumbnail: vi.fn(),
  parseMetadataFromBuffer: vi.fn(),
  parseVorbisComment: vi.fn(),
  parseCoverFromRange: vi.fn(),
}));

vi.mock('@/services/desktopAdapter', () => ({
  getDesktopAPIAsync: async () => ({
    gdriveGetRange: mocks.gdriveGetRange,
    saveCoverThumbnail: mocks.saveCoverThumbnail,
  }),
}));

vi.mock('@/services/metadata/metadataService', () => ({
  parseMetadataFromBuffer: mocks.parseMetadataFromBuffer,
  parseVorbisComment: mocks.parseVorbisComment,
  parseCoverFromRange: mocks.parseCoverFromRange,
}));

vi.mock('@/services/webdav/coverStore', () => ({
  blobUrlToDataUrl: vi.fn(async () => ''),
}));

import { readGDriveMetadata } from '@/services/gdrive/gdriveMetadataReader';

const KB = 1024;
const INITIAL_BYTES = 256 * KB;
const FALLBACK_BYTES = 1024 * KB;

function makeFile(overrides: Partial<GDriveAudioFile> = {}): GDriveAudioFile {
  return {
    id: 'file-1',
    name: 'Song.mp3',
    mimeType: 'audio/mpeg',
    size: 5 * 1024 * 1024,
    modifiedTime: '2026-01-01T00:00:00Z',
    md5Checksum: 'abc',
    parentId: 'folder-1',
    ...overrides,
  };
}

/** Builds a buffer starting with an ID3v2.3 header encoding `tagSize` as synchsafe. */
function makeId3Buffer(length: number, tagSize: number, fillByte = 0x11): ArrayBuffer {
  const bytes = new Uint8Array(length);
  bytes.fill(fillByte);
  bytes[0] = 0x49; // 'I'
  bytes[1] = 0x44; // 'D'
  bytes[2] = 0x33; // '3'
  bytes[3] = 3;    // v2.3
  bytes[4] = 0;
  bytes[5] = 0;
  bytes[6] = (tagSize >> 21) & 0x7f;
  bytes[7] = (tagSize >> 14) & 0x7f;
  bytes[8] = (tagSize >> 7) & 0x7f;
  bytes[9] = tagSize & 0x7f;
  return bytes.buffer;
}

beforeEach(() => {
  vi.clearAllMocks();
});

describe('readGDriveMetadata adaptive Range fetching', () => {
  it('fetches only the initial 256 KB range when tags and duration are complete', async () => {
    const file = makeFile({ id: 'flac-1', name: 'Normal.flac', size: 20 * 1024 * 1024 });
    const firstChunk = new Uint8Array(INITIAL_BYTES).buffer;

    mocks.gdriveGetRange.mockResolvedValueOnce({ success: true, data: firstChunk });
    mocks.parseMetadataFromBuffer.mockReturnValueOnce({
      title: 'Normal Song',
      artist: 'Artist',
      album: 'Album',
      duration: 215,
    });

    const meta = await readGDriveMetadata(file);

    expect(mocks.gdriveGetRange).toHaveBeenCalledTimes(1);
    expect(mocks.gdriveGetRange).toHaveBeenCalledWith('flac-1', 0, INITIAL_BYTES - 1);
    expect(meta).toMatchObject({ title: 'Normal Song', artist: 'Artist', duration: 215 });
  });

  it('caps the initial range to file.size for small files', async () => {
    const file = makeFile({ id: 'tiny-1', name: 'Tiny.mp3', size: 64 * KB });
    mocks.gdriveGetRange.mockResolvedValueOnce({ success: true, data: new ArrayBuffer(64 * KB) });
    mocks.parseMetadataFromBuffer.mockReturnValueOnce({ title: 'Tiny', duration: 12 });

    await readGDriveMetadata(file);

    expect(mocks.gdriveGetRange).toHaveBeenCalledTimes(1);
    expect(mocks.gdriveGetRange).toHaveBeenCalledWith('tiny-1', 0, 64 * KB - 1);
  });

  it('incrementally reads [256KB, targetEnd) and concatenates without re-downloading for large-ID3 MP3', async () => {
    // ID3v2 tag size = 1.4 MB -> targetEnd = 10 + 1.4MB + 16KB (clamped <= 2MB)
    const tagSize = 1400 * KB;
    const expectedTargetEnd = 10 + tagSize + 16 * KB;
    const file = makeFile({ id: 'big-mp3', name: 'BigCover.mp3', size: 8 * 1024 * 1024 });

    const firstChunk = makeId3Buffer(INITIAL_BYTES, tagSize, 0xaa);
    const secondLen = expectedTargetEnd - INITIAL_BYTES;
    const secondBytes = new Uint8Array(secondLen);
    secondBytes.fill(0xbb);

    mocks.gdriveGetRange
      .mockResolvedValueOnce({ success: true, data: firstChunk })
      .mockResolvedValueOnce({ success: true, data: secondBytes.buffer });

    mocks.parseMetadataFromBuffer
      .mockReturnValueOnce({ title: '', duration: 0 })
      .mockImplementationOnce((combined: ArrayBuffer) => {
        const view = new Uint8Array(combined);
        // Verify exact concatenation of first 256 KB + incremental slice.
        expect(combined.byteLength).toBe(expectedTargetEnd);
        expect(view[0]).toBe(0x49); // 'I' from firstChunk
        expect(view[INITIAL_BYTES - 1]).toBe(0xaa);
        expect(view[INITIAL_BYTES]).toBe(0xbb);
        expect(view[combined.byteLength - 1]).toBe(0xbb);
        return { title: 'Big Cover Track', artist: 'Band', duration: 302 };
      });

    const meta = await readGDriveMetadata(file);

    expect(mocks.gdriveGetRange).toHaveBeenCalledTimes(2);
    expect(mocks.gdriveGetRange).toHaveBeenNthCalledWith(1, 'big-mp3', 0, INITIAL_BYTES - 1);
    expect(mocks.gdriveGetRange).toHaveBeenNthCalledWith(2, 'big-mp3', INITIAL_BYTES, expectedTargetEnd - 1);
    expect(meta).toMatchObject({ title: 'Big Cover Track', artist: 'Band', duration: 302 });
  });

  it('probes the tail 256 KB range for non-faststart M4A files when head lacks duration', async () => {
    const fileSize = 4 * 1024 * 1024;
    const file = makeFile({ id: 'm4a-1', name: 'TailMoov.m4a', mimeType: 'audio/mp4', size: fileSize });

    const firstChunk = new ArrayBuffer(INITIAL_BYTES);
    const expandedChunk = new ArrayBuffer(FALLBACK_BYTES - INITIAL_BYTES);
    const tailChunk = new ArrayBuffer(256 * KB);

    mocks.gdriveGetRange
      .mockResolvedValueOnce({ success: true, data: firstChunk })
      .mockResolvedValueOnce({ success: true, data: expandedChunk })
      .mockResolvedValueOnce({ success: true, data: tailChunk });

    mocks.parseMetadataFromBuffer
      .mockReturnValueOnce({ title: '', duration: 0 })       // initial 256 KB
      .mockReturnValueOnce({ title: '', duration: 0 })       // expanded 1 MB
      .mockReturnValueOnce({ title: 'Tail Title', artist: 'M4A Artist', duration: 198 }); // tail 256 KB

    const meta = await readGDriveMetadata(file);

    expect(mocks.gdriveGetRange).toHaveBeenCalledTimes(3);
    expect(mocks.gdriveGetRange).toHaveBeenNthCalledWith(1, 'm4a-1', 0, INITIAL_BYTES - 1);
    expect(mocks.gdriveGetRange).toHaveBeenNthCalledWith(2, 'm4a-1', INITIAL_BYTES, FALLBACK_BYTES - 1);
    expect(mocks.gdriveGetRange).toHaveBeenNthCalledWith(3, 'm4a-1', fileSize - 256 * KB, fileSize - 1);
    expect(meta).toMatchObject({ title: 'Tail Title', artist: 'M4A Artist', duration: 198 });
  });
});
