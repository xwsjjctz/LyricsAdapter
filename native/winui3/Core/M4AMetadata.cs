// SPDX-License-Identifier: GPL-3.0-only
using System.Buffers.Binary;
using System.Text;

namespace LyricsAdapter.Core;

public sealed record AudioInfo(string Codec, int SampleRate, int BitDepth, int Channels,
    Dictionary<string, string> Tags)
{
    public string Quality(bool english)
    {
        if (Codec == "AAC") return "AAC";
        if (Codec != "ALAC") return "";
        return SampleRate > 48000 ? (english ? "Hi-Res Lossless" : "高解析度无损")
            : (english ? "Lossless" : "无损");
    }
    public string Format()
    {
        var parts = new List<string> { Codec };
        if (BitDepth > 0) parts.Add($"{BitDepth} bit");
        if (SampleRate > 0) parts.Add($"{SampleRate / 1000d:0.###} kHz");
        if (Channels > 0) parts.Add($"{Channels} ch");
        return string.Join(" · ", parts);
    }
}

// Only small, allowlisted fields belong in the library. Artwork and lyric bodies
// are transient. Never use the extension or the requested quality as a codec.
public sealed record M4AMetadata(AudioInfo Audio, Captions Captions, byte[]? Cover)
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
            long at = parent.Start + (parent.Type switch { "meta" => 4, "stsd" => 8, _ => 0 });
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

        public byte[]? Bytes(Atom field, int skip, int max)
        {
            long count = field.End - field.Start - skip;
            if (count <= 0 || count > max) return null;
            file.Position = field.Start + skip;
            var bytes = new byte[(int)count];
            file.ReadExactly(bytes);
            return bytes;
        }

        public string? Text(Atom field, string key = "", int limit = 4096)
        {
            bool name = field.Type == "name";
            int skip = name ? 4 : 8;
            long count = field.End - field.Start - skip;
            if (count <= 0 || count > remainingBytes || count > (name ? 256 : limit)) return null;
            file.Position = field.Start;
            file.ReadExactly(header, 0, skip);
            uint type = name ? 1 : BinaryPrimitives.ReadUInt32BigEndian(header);
            remainingBytes -= (int)count;
            var bytes = new byte[(int)count];
            file.ReadExactly(bytes);
            if (key is "trkn" or "disk" && bytes.Length >= 6)
            {
                int number = BinaryPrimitives.ReadUInt16BigEndian(bytes.AsSpan(2));
                int total = BinaryPrimitives.ReadUInt16BigEndian(bytes.AsSpan(4));
                return total > 0 ? $"{number}/{total}" : number.ToString();
            }
            if (type is 0 or 21 or 22 && count <= 8)
            {
                ulong id = 0;
                foreach (byte b in bytes) id = (id << 8) | b;
                return id.ToString(System.Globalization.CultureInfo.InvariantCulture);
            }
            if (type is not (1 or 2)) return null;
            var encoding = type == 1 ? Encoding.UTF8 : bytes.AsSpan().StartsWith([byte.MaxValue, (byte)254])
                ? Encoding.Unicode : Encoding.BigEndianUnicode;
            return encoding.GetString(bytes).TrimStart('\uFEFF').TrimEnd('\0');
        }
    }

    private static readonly Dictionary<string, string> Names = new()
    {
        ["©nam"] = "TITLE", ["©ART"] = "ARTIST", ["©alb"] = "ALBUM", ["aART"] = "ALBUMARTIST",
        ["©day"] = "DATE", ["©gen"] = "GENRE", ["©wrt"] = "COMPOSER", ["©lyr"] = "LYRICS",
        ["cprt"] = "COPYRIGHT", ["trkn"] = "TRACK", ["disk"] = "DISC", ["tmpo"] = "BPM",
        ["cnID"] = "CNID", ["atID"] = "ATID", ["plID"] = "PLID", ["sfID"] = "SFID",
        ["geID"] = "GEID", ["cmID"] = "CMID", ["ISRC"] = "ISRC"
    };
    private static readonly string[] LyricKeys =
        ["TTML", "QRC", "YRC", "LRC", "SYNCEDLYRICS", "LYRICS", "LYRIC", "UNSYNCEDLYRICS"];

    public static M4AMetadata Read(Stream file, double duration, bool lyrics = true, bool artwork = false)
    {
        var reader = new Reader(file);
        IEnumerable<Atom> Find(Atom root, params string[] path)
        {
            IEnumerable<Atom> group = [root];
            foreach (string type in path) group = group.SelectMany(reader.Children).Where(a => a.Type == type);
            return group;
        }
        var movie = Find(new("", 0, file.Length), "moov").FirstOrDefault();
        var tags = new Dictionary<string, string>();
        var audio = new AudioInfo("", 0, 0, 0, tags);
        foreach (var sample in Find(movie, "trak", "mdia", "minf", "stbl", "stsd").SelectMany(reader.Children))
        {
            if (sample.Type is not ("mp4a" or "alac") || sample.End - sample.Start < 28) continue;
            var entry = reader.Bytes(sample with { End = sample.Start + 28 }, 0, 28)!;
            int rate = BinaryPrimitives.ReadUInt16BigEndian(entry.AsSpan(24));
            int channels = BinaryPrimitives.ReadUInt16BigEndian(entry.AsSpan(16));
            int bits = 0;
            if (sample.Type == "alac")
            {
                // AudioSampleEntry stores a 16.16 rate, which cannot represent
                // 96/192 kHz. Prefer the 32-bit rate in ALACSpecificConfig.
                int skip = entry[9] switch { 1 => 44, 2 => 64, _ => 28 };
                var children = sample with { Start = sample.Start + skip };
                var config = Find(children, "alac").Concat(Find(children, "wave", "alac")).FirstOrDefault();
                if (reader.Bytes(config, 4, 1024) is { Length: >= 24 } cookie)
                {
                    bits = cookie[5]; channels = cookie[9];
                    rate = BinaryPrimitives.ReadInt32BigEndian(cookie.AsSpan(20));
                }
            }
            audio = new(sample.Type == "alac" ? "ALAC" : "AAC", rate is >= 8000 and <= 768000 ? rate : 0,
                bits is 16 or 20 or 24 or 32 ? bits : 0, channels is > 0 and <= 32 ? channels : 0, tags);
            break;
        }

        var fields = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        byte[]? cover = null;
        var lists = Find(movie, "udta", "meta", "ilst").Concat(Find(movie, "meta", "ilst"));
        foreach (var item in lists.SelectMany(reader.Children))
        {
            string? key = Names.GetValueOrDefault(item.Type);
            if (item.Type == "covr" && artwork && cover == null)
            {
                var pic = reader.Bytes(Find(item, "data").FirstOrDefault(), 8, 4 * 1024 * 1024);
                if (pic is [0xff, 0xd8, 0xff, ..] or [0x89, 0x50, 0x4e, 0x47, ..]) cover = pic;
                continue;
            }
            if (item.Type != "----" && key == null) continue;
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
            if (key is "APPLE MUSIC TTML" or "APPLE_MUSIC_TTML" or "TTMLLYRICS") key = "TTML";
            if (key is "SYNCHRONIZEDLYRICS") key = "SYNCEDLYRICS";
            if (key is "UNSYNCHRONIZEDLYRICS") key = "UNSYNCEDLYRICS";
            if (LyricKeys.Contains(key))
            {
                if (lyrics && reader.Text(data.Value, key, Lyrics.Limit) is { Length: > 0 } text) fields[key] = text;
            }
            else if (Names.ContainsValue(key) && reader.Text(data.Value, item.Type) is { Length: > 0 } value)
                tags[key] = value;
        }

        Captions? fallback = null;
        foreach (string key in LyricKeys)
        {
            if (!fields.TryGetValue(key, out var text)) continue;
            var format = text.TrimStart().StartsWith('<') && text.Contains("<tt", StringComparison.OrdinalIgnoreCase) ? "TTML" : key;
            var lines = Lyrics.Parse(text, format, duration);
            if (lines.Length == 0) continue;
            if (lines.Any(l => l.Words.Length > 0)) return new(audio, new(format, lines), cover);
            if (fallback == null || fallback.Lines[0].Estimated) fallback = new(format, lines);
        }
        return new(audio, fallback ?? Captions.Empty, cover);
    }
}
