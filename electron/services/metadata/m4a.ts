import { open, type FileHandle } from 'node:fs/promises';

interface Box { type: string; start: number; end: number }

const names: Record<string, string> = {
  '©nam': 'TITLE', '©ART': 'ARTIST', '©alb': 'ALBUM', aART: 'ALBUMARTIST',
  '©day': 'DATE', '©gen': 'GENRE', '©wrt': 'COMPOSER', '©lyr': 'LYRICS',
  '©cmt': 'COMMENT', '©pub': 'PUBLISHER', cprt: 'COPYRIGHT', '©too': 'ENCODER',
  sonm: 'TITLESORT', soar: 'ARTISTSORT', soal: 'ALBUMSORT',
  soaa: 'ALBUMARTISTSORT', soco: 'COMPOSERSORT', tmpo: 'BPM',
};

// music-tag-native handles the primary tags and pictures but doesn't expose
// the codec, store IDs or freeform iTunes fields. Seek past mdat and covr.
class Boxes {
  private remainingBoxes = 4096;
  private remainingBytes = 4 * 1024 * 1024;

  constructor(private readonly file: FileHandle) {}

  private async read(offset: number, length: number) {
    const data = Buffer.alloc(length);
    if ((await this.file.read(data, 0, length, offset)).bytesRead !== length) throw new Error('Incomplete MP4 box');
    return data;
  }

  async *children(parent: Box, skip = 0): AsyncGenerator<Box> {
    let offset = parent.start + skip;
    while (offset + 8 <= parent.end && this.remainingBoxes-- > 0) {
      const header = await this.read(offset, 8);
      const size = header.readUInt32BE(0);
      const start = offset + (size === 1 ? 16 : 8);
      if (start > parent.end) return;
      const length = size === 1 ? Number((await this.read(offset + 8, 8)).readBigUInt64BE()) : size;
      const end = size === 0 ? parent.end : offset + length;
      if (end < start || end > parent.end) return;
      yield { type: header.toString('latin1', 4), start, end };
      offset = end;
    }
  }

  async *path(parent: Box, ...parts: string[]): AsyncGenerator<Box> {
    for await (const box of this.children(parent, parent.type === 'meta' ? 4 : 0)) {
      if (box.type !== parts[0]) continue;
      if (parts.length === 1) yield box;
      else yield* this.path(box, ...parts.slice(1));
    }
  }

  async payload(box: Box) {
    const length = box.end - box.start;
    if (length > this.remainingBytes || length > 2_097_152 + 8) return undefined;
    this.remainingBytes -= length;
    return this.read(box.start, length);
  }
}

async function withBoxes<T>(filePath: string, read: (boxes: Boxes, root: Box) => Promise<T>) {
  const file = await open(filePath, 'r');
  try {
    return await read(new Boxes(file), { type: '', start: 0, end: (await file.stat()).size });
  } finally {
    await file.close();
  }
}

export function isAppleLossless(filePath: string): Promise<boolean> {
  return withBoxes(filePath, async (boxes, root) => {
    for await (const stsd of boxes.path(root, 'moov', 'trak', 'mdia', 'minf', 'stbl', 'stsd')) {
      for await (const entry of boxes.children(stsd, 8)) {
        if (entry.type === 'alac') return true;
      }
    }
    return false;
  });
}

function addValue(tags: Record<string, string>, key: string, data: Buffer) {
  if (!key || data.length <= 8) return;
  const type = data.readUInt32BE();
  const value = data.subarray(8);
  if ((key === 'trkn' || key === 'disk') && value.length >= 6) {
    const prefix = key === 'trkn' ? 'TRACK' : 'DISC';
    if (value.readUInt16BE(2)) tags[prefix + 'NUMBER'] = String(value.readUInt16BE(2));
    if (value.readUInt16BE(4)) tags[prefix + 'TOTAL'] = String(value.readUInt16BE(4));
    return;
  }
  const name = Object.hasOwn(names, key) ? names[key]! : key.toUpperCase();
  if (type === 1 || type === 2) {
    tags[name] = new TextDecoder(type === 1 ? 'utf-8' : 'utf-16be').decode(value);
  } else if ((type === 21 || type === 22 || type === 0) && value.length <= 8) {
    const number = BigInt('0x' + value.toString('hex'));
    tags[name] = String(type === 21 ? BigInt.asIntN(value.length * 8, number) : number);
  }
}

export function readM4ATags(filePath: string): Promise<Record<string, string>> {
  return withBoxes(filePath, async (boxes, root) => {
    const tags: Record<string, string> = Object.create(null);
    for await (const list of boxes.path(root, 'moov', 'udta', 'meta', 'ilst')) {
      for await (const item of boxes.children(list)) {
        if (item.type === 'covr') continue;
        let key = item.type;
        let data: Buffer | undefined;
        for await (const child of boxes.children(item)) {
          if (child.type === 'name' && item.type === '----') {
            key = (await boxes.payload(child))?.toString('utf8', 4) ?? '';
          }
          if (child.type === 'data') data = await boxes.payload(child);
        }
        if (data) addValue(tags, key, data);
      }
    }
    // ISO user-data software field, outside the iTunes list.
    for await (const swre of boxes.path(root, 'moov', 'udta', 'swre')) {
      const payload = await boxes.payload(swre);
      if (payload && payload.length > 6) tags['SWRE'] = payload.toString('utf8', 6).replace(/\0+$/, '');
    }
    return tags;
  });
}
