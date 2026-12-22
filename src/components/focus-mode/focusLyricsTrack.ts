import type { Track } from '../../types';

// Shared with the one-time Windows font warm-up, without importing the AMLL runtime.
export const AMLL_FONT_FAMILY = '-apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Helvetica Neue", "PingFang SC", "Hiragino Sans GB", "Noto Sans CJK SC", sans-serif';

export function hasTrackLyrics(track: Track | null): boolean {
  return Boolean(track?.syncedLyrics?.some((line) => line.text.trim()) || track?.lyrics?.trim());
}
