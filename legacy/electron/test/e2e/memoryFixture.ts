import { copyFile, mkdir, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import type { Page } from '@playwright/test';
import { STORAGE } from '../../src/constants/config.ts';

const repoRoot = fileURLToPath(new URL('../../../../', import.meta.url));

export function silentWav(seconds: number): Buffer {
  const sampleRate = 8_000;
  const dataBytes = seconds * sampleRate * 2;
  const result = Buffer.alloc(44 + dataBytes);
  result.write('RIFF', 0);
  result.writeUInt32LE(36 + dataBytes, 4);
  result.write('WAVEfmt ', 8);
  result.writeUInt32LE(16, 16);
  result.writeUInt16LE(1, 20);
  result.writeUInt16LE(1, 22);
  result.writeUInt32LE(sampleRate, 24);
  result.writeUInt32LE(sampleRate * 2, 28);
  result.writeUInt16LE(2, 32);
  result.writeUInt16LE(16, 34);
  result.write('data', 36);
  result.writeUInt32LE(dataBytes, 40);
  return result;
}

/** Keep the original paused Focus fixture. Only the playback profile needs real audio. */
export async function seedMemoryLibrary(
  userData: string, lyricLineCount: number, trackCount: number, playable: boolean,
): Promise<void> {
  const trackId = 'memory-benchmark-track';
  const covers = path.join(userData, 'covers');
  await mkdir(covers, { recursive: true });
  await copyFile(path.join(repoRoot, 'assets', 'app-icon', 'icon.png'), path.join(covers, `${trackId}.png`));
  const duration = Math.max(playable ? 360 : 180, lyricLineCount * 3);
  const filePath = path.join(userData, 'memory.wav');
  if (playable) await writeFile(filePath, silentWav(duration));
  const current = {
    id: trackId,
    title: 'Memory Benchmark Track',
    artist: 'LyricsAdapter',
    album: 'Cross-platform benchmark',
    duration,
    lyrics: 'Memory benchmark lyric\nExercises AMLL mount and cleanup\nAcross repeated focus cycles',
    syncedLyrics: lyricLineCount === 3 ? [
      {
        time: 0,
        text: 'Memory benchmark lyric',
        words: [
          { time: 0, duration: 1.5, text: 'Memory benchmark ' },
          { time: 1.5, duration: 1.5, text: 'lyric' },
        ],
      },
      { time: 3, text: 'Exercises AMLL mount and cleanup' },
      { time: 6, text: 'Across repeated focus cycles' },
    ] : Array.from({ length: lyricLineCount }, (_, index) => ({
      time: index * 3,
      text: `Line ${index + 1} 在夜色中听见远方的声音`,
      words: [`Line ${index + 1} `, '在', '夜', '色', '中', '听', '见', '远', '方', '的', '声', '音'].map((text, wordIndex) => ({
        time: index * 3 + wordIndex * 0.25, duration: 0.25, text,
      })),
    })),
    coverUrl: `cover://${trackId}.png`,
    source: 'local',
    available: playable,
    ...(playable ? { filePath, fileName: 'memory.wav' } : {}),
  };

  // Only the current song is played. Populate the rest with indexed, pathless
  // records so a large library doesn't turn into a disk scan or a 100 GB fixture.
  const albums = Math.min(128, trackCount - 1);
  for (let i = 0; i < albums; i++) {
    await copyFile(path.join(repoRoot, 'assets', 'player', 'default-cover.jpg'), path.join(covers, `album-${i}.jpg`));
  }
  const others = Array.from({ length: trackCount - 1 }, (_, i) => ({
    id: `memory-${i}`, title: `Song ${i}`, artist: `Artist ${i % 32}`, album: `Album ${i % albums}`,
    duration: 180, source: 'local', available: false, coverUrl: `cover://album-${i % albums}.jpg`,
    syncedLyrics: Array.from({ length: 30 }, (_, line) => ({ time: line * 3, text: `Song ${i} line ${line}` })),
  }));
  await writeFile(path.join(userData, 'library-index.json'), JSON.stringify({
    songs: [current, ...others],
    settings: {
      activeSlotId: 'local',
      localSlot: {
        currentTrackIndex: 0, currentTime: 0, volume: 0.5, playbackMode: 'order',
        scrollPosition: 0, filterType: 'default', categorySelection: null,
      },
    },
  }));
}

/** Seed a warm cache in an unmeasured process. Only the isolated profile survives its exit. */
export async function seedMemoryMetadata(page: Page, count: number): Promise<void> {
  await page.evaluate(async ({ database, count }) => {
    const db = await new Promise<IDBDatabase>((resolve, reject) => {
      const request = indexedDB.open(database);
      request.onsuccess = () => resolve(request.result);
      request.onerror = () => reject(request.error);
    });
    try {
      const text = '十个字的模拟逐字歌词';
      const syncedLyrics = Array.from({ length: 40 }, (_, line) => ({
        time: line * 3, text,
        words: Array.from(text, (word, i) => ({ time: line * 3 + i * 0.2, duration: 0.2, text: word })),
      }));
      const tx = db.transaction('metadata', 'readwrite');
      const store = tx.objectStore('metadata');
      for (let i = 0; i < count; i++) {
        store.put({
          key: i === count - 1 ? 'memory-benchmark-track' : `memory-${i}`,
          title: `Song ${i}`, artist: 'Singer', album: 'Album', duration: 360,
          fileName: 'memory.wav', fileSize: 0, lastModified: 0, lyrics: '', syncedLyrics,
        });
      }
      await new Promise<void>((resolve, reject) => {
        tx.oncomplete = () => resolve();
        tx.onabort = () => reject(tx.error);
      });
    } finally {
      db.close();
    }
  }, { database: STORAGE.DB_NAME, count });
}
