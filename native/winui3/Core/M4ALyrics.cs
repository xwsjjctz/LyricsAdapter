// SPDX-License-Identifier: GPL-3.0-only
using System.Buffers.Binary;
using System.Text;

namespace LyricsAdapter.Core;

// ATL handles the track, duration and artwork. Read just the original iTunes
// lyric text here: ATL's synchronized phrases trim separators between beats
// and some UTF-16 freeform fields are absent from AdditionalFields.
internal static class M4ALyrics
{
    private readonly record struct Atom(string Type, long Start, long End);

    private sealed class Reader(Stream file)
    {
        private readonly byte[] header = new byte[16];
        private int remainingAtoms = 4096;
        private int remainingBytes = 2 * Lyrics.Limit;

        // Walk only known container paths. Seek over mdat, pictures and all
        // unrequested fields, even in a file with an extended 64-bit size.
        public IEnumerable<Atom> Children(Atom parent)
        {
            long at = parent.Start + (parent.Type == "meta" ? 4 : 0);
            while (parent.End - at >= 8 && remainingAtoms-- > 0)
            {
                file.Position = at;
                file.ReadExactly(header, 0, 8);
                string type = Encoding.Latin1.GetString(header, 4, 4);
                ulong size = BinaryPrimitives.ReadUInt32BigEndian(header);
                int skip = size == 1 ? 16 : 8;
                if (parent.End - at < skip) yield break;
                if (size == 1)
                {
                    file.ReadExactly(header, 0, 8);
                    size = BinaryPrimitives.ReadUInt64BigEndian(header);
                }
                else if (size == 0) size = (ulong)(parent.End - at);
                if (size < (ulong)skip || size > (ulong)(parent.End - at)) yield break;
                yield return new(type, at + skip, at + (long)size);
                at += (long)size;
            }
        }

        public string? Text(Atom field)
        {
            bool name = field.Type == "name";
            int skip = name ? 4 : 8;
            long count = field.End - field.Start - skip;
            if (count <= 0 || count > remainingBytes || count > (name ? 256 : Lyrics.Limit)) return null;
            file.Position = field.Start;
            file.ReadExactly(header, 0, skip);
            uint type = name ? 1 : BinaryPrimitives.ReadUInt32BigEndian(header);
            if (type is not (1 or 2)) return null;
            remainingBytes -= (int)count;
            var bytes = new byte[(int)count];
            file.ReadExactly(bytes);
            return (type == 1 ? Encoding.UTF8 : Encoding.BigEndianUnicode).GetString(bytes).TrimEnd('\0');
        }
    }

    public static Captions? Read(Song song)
    {
        using var file = File.OpenRead(song.FilePath);
        var reader = new Reader(file);
        IEnumerable<Atom> lists = [new("", 0, file.Length)];
        foreach (string type in new[] { "moov", "udta", "meta", "ilst" })
            lists = lists.SelectMany(reader.Children).Where(a => a.Type == type);

        var fields = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in lists.SelectMany(reader.Children))
        {
            if (item.Type is not ("©lyr" or "----")) continue;
            string? key = item.Type == "©lyr" ? "LYRICS" : null;
            Atom? data = null;
            foreach (var child in reader.Children(item))
            {
                if (item.Type == "----" && child.Type == "name") key = reader.Text(child)?.Trim();
                else if (child.Type == "data") data = child;
            }
            if (key == null || data == null) continue;
            const string prefix = "com.apple.iTunes.";
            if (key.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) key = key[prefix.Length..];
            key = key.ToUpperInvariant();
            if (key is not ("TTML" or "QRC" or "YRC" or "LRC" or "LYRICS" or "LYRIC" or "UNSYNCEDLYRICS")) continue;
            if (reader.Text(data.Value) is { Length: > 0 } text) fields[key] = text;
        }

        Captions? fallback = null;
        foreach (string key in new[] { "TTML", "QRC", "YRC", "LRC", "LYRICS", "LYRIC", "UNSYNCEDLYRICS" })
        {
            if (!fields.TryGetValue(key, out var text)) continue;
            var lines = Lyrics.Parse(text, key, song.Duration);
            if (lines.Length == 0) continue;
            if (lines.Any(l => l.Words.Length > 0)) return new(key, lines);
            if (fallback == null || fallback.Lines[0].Estimated) fallback = new(key, lines);
        }
        return fallback;
    }
}
