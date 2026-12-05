/**
 * Artist/title guessing from an audio file name. Shared by the WebDAV and
 * Google Drive cloud sources, which both fall back to the file name when the
 * container tags cannot be read.
 */

/** `Artist - Song`, `Artist – Song` or `Artist_Song`; the whole stem otherwise. */
export function parseArtistTitleFromFilename(filename: string): { artist: string; title: string } {
  const name = filename.replace(/\.[^/.]+$/, '');
  const patterns = [
    /^(.+?)\s*[-–—]\s*(.+)$/,
    /^(.+?)\s*_\s*(.+)$/,
  ];
  for (const p of patterns) {
    const match = name.match(p);
    if (match) {
      return { artist: match[1]!.trim(), title: match[2]!.trim() };
    }
  }
  return { artist: 'Unknown Artist', title: name };
}
