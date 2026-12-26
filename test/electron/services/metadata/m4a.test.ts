// @vitest-environment node
import { mkdtempSync, rmSync, statSync, existsSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { clearM4APlaybackCache, m4aPlaybackPath } from '../../../../electron/services/m4aPlayback';
import { isAppleLossless, readM4ATags } from '../../../../electron/services/metadata/m4a';
import { readAudioMetadata } from '../../../../electron/services/metadata/audioMetadataService';
import { parseLRCLyrics } from '../../../../src/shared/lrcParser';

vi.mock('electron', () => ({ app: { getPath: vi.fn() } }));

const dirs: string[] = [];
afterEach(() => {
  clearM4APlaybackCache();
  for (const dir of dirs.splice(0)) rmSync(dir, { recursive: true, force: true });
});

function fixture(bytes: Buffer) {
  const dir = mkdtempSync(path.join(tmpdir(), 'la-m4a-test-'));
  dirs.push(dir);
  const file = path.join(dir, 'test.M4A');
  writeFileSync(file, bytes);
  return file;
}

function box(type: string, ...parts: Buffer[]) {
  const bytes = Buffer.concat([Buffer.alloc(8), ...parts]);
  bytes.writeUInt32BE(bytes.length);
  bytes.write(type, 4, 'latin1');
  return bytes;
}

describe('M4A metadata', () => {
  it('checks the sample entry rather than matching codec names inside arbitrary data', async () => {
    for (const codec of ['alac', 'mp4a']) {
      const sample = box('stsd', Buffer.alloc(8), box(codec));
      const track = box('trak', box('mdia', box('minf', box('stbl', sample))));
      const file = fixture(Buffer.concat([box('mdat', box('alac')), box('moov', track)]));
      expect(await isAppleLossless(file)).toBe(codec === 'alac');
      if (codec === 'mp4a') {
        expect(await m4aPlaybackPath(file, statSync(file))).toBe(file);
        clearM4APlaybackCache();
        expect(existsSync(file)).toBe(true);
      }
    }
    expect(await isAppleLossless(fixture(Buffer.from([0, 0, 0, 1, 109, 111, 111, 118])))).toBe(false);
  });

  it('reads text, freeform tags and track totals without loading cover bytes into tags', async () => {
    const text = (s: string) => box('data', Buffer.from([0, 0, 0, 1, 0, 0, 0, 0]), Buffer.from(s));
    const list = box('ilst', box('©nam', text('测试')), box('covr', text('ignore')),
      box('trkn', box('data', Buffer.alloc(8), Buffer.from([0, 0, 0, 5, 0, 14]))),
      box('----', box('name', Buffer.alloc(4), Buffer.from('ISRC')), text('example')));
    const file = fixture(box('moov', box('udta', box('meta', Buffer.alloc(4), list))));
    expect(await readM4ATags(file)).toEqual({ TITLE: '测试', TRACKNUMBER: '5', TRACKTOTAL: '14', ISRC: 'example' });
  });

  it('preserves separators, final word onsets and explicit ends in enhanced LRC', () => {
    const parsed = parseLRCLyrics('[00:02.00]<00:02.00>A <00:02.50>B\n[00:03.00]<00:03.00>C<00:03.50>\n[00:04.00]<00:04.00>D', 6000);
    expect(parsed.plainText).toBe('A B\nC\nD');
    expect(parsed.syncedLyrics?.flatMap(line => line.words)).toEqual([
      { time: 2, duration: 0.5, text: 'A ' }, { time: 2.5, duration: 0.5, text: 'B' },
      { time: 3, duration: 0.5, text: 'C' }, { time: 4, duration: 2, text: 'D' },
    ]);
    expect(parseLRCLyrics('[00:02.00]plain').syncedLyrics?.[0]?.words).toBeUndefined();
  });

  const sample = process.env['LYRICSADAPTER_TAGGED_M4A'];
  it.skipIf(!sample)('reads an opt-in local M4A with artwork and enhanced LRC', async () => {
    const result = await readAudioMetadata(sample!);
    expect(result.coverData?.length).toBeGreaterThan(100);
    expect(result.tags?.['TITLE']).toBe(result.title);
    expect(result.tags?.['TRACKNUMBER']).toBeTruthy();
    expect(result.lyrics).not.toMatch(/<\d+:\d+/);
    const words = result.syncedLyrics?.flatMap(line => line.words ?? []) ?? [];
    expect(words.length).toBeGreaterThan(0);
    expect(words.every(word => word.duration > 0)).toBe(true);
    const stat = statSync(sample!);
    const [initial, seek] = await Promise.all([m4aPlaybackPath(sample!, stat), m4aPlaybackPath(sample!, stat)]);
    expect(initial).toBe(seek);
    expect(statSync(initial).size).toBeGreaterThan(0);
    if (await isAppleLossless(sample!)) {
      expect(initial).not.toBe(sample);
      clearM4APlaybackCache();
      expect(existsSync(initial)).toBe(false);
      expect(existsSync(sample!)).toBe(true);
    }
    console.log('M4A', Object.keys(result.tags ?? {}).length, result.syncedLyrics?.length, words.length, result.duration);
  });
});
