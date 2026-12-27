// SPDX-License-Identifier: GPL-3.0-only
// Windows, .NET 10 and ffmpeg.exe on PATH (fixture generation only).
// dotnet run --project native/winui3/Tests/M4A -- --preview
using System.Buffers.Binary;
using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using LyricsAdapter.Core;
using Windows.Media.Core;
using Windows.Media.Playback;

static void Check(bool ok, string message)
{
    if (!ok) throw new InvalidOperationException(message);
}

// Preview keeps Core from writing artwork or logs to the application profile.
Check(Paths.Preview, "Pass --preview to protect the local profile.");
var temp = Directory.CreateTempSubdirectory("LyricsAdapter-M4A-");
try
{
    foreach (string codec in new[] { "aac", "alac" })
    {
        string path = Path.Combine(temp.FullName, codec + ".M4A");
        var process = new ProcessStartInfo("ffmpeg.exe") { UseShellExecute = false, CreateNoWindow = true };
        string[] options = ["-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
            "anoisesrc=color=pink:amplitude=0.001:duration=6:r=44100", "-f", "lavfi", "-i",
            "color=red:size=90x90:duration=0.04", "-ac", "2", "-c:a", codec, "-c:v", "png",
            "-disposition:v", "attached_pic", "-metadata", "title=Test 标题", "-metadata", "artist=Artist",
            "-metadata", "album=Album", "-metadata", "track=2/3", "-metadata",
            "lyrics=[00:02.00]<00:02.00>A <00:02.50>B\n[00:03.00]<00:03.00>C<00:03.50>\n[00:04.00]<00:04.00>D", path];
        foreach (string arg in options) process.ArgumentList.Add(arg);
        using var ffmpeg = Process.Start(process)!;
        await ffmpeg.WaitForExitAsync();
        Check(ffmpeg.ExitCode == 0, "Failed to generate " + codec);
        var original = File.ReadAllBytes(path);
        var song = Metadata.Scan([path, path], [], default).Single();
        Check(song is { Title: "Test 标题", Artist: "Artist", Album: "Album" }
            && Math.Abs(song.Duration - 6) < .1, "Metadata");
        Check(song.Audio is { SampleRate: 44100, Channels: 2 } audio &&
            audio.Quality(true) == (codec == "aac" ? "AAC" : "Lossless") &&
            audio.Tags["TRACK"] == "2/3" && audio.Tags["TITLE"] == song.Title, "M4A codec and iTunes tags");
        using (var store = new Store(Path.Combine(temp.FullName, codec)))
        {
            var library = store.Load(seedLocal: false);
            library.Local.Songs.Add(song);
            library.Update(song);
            store.Save(library);
            var restored = store.Load(seedLocal: false).Local.Songs.Single();
            Check(restored.Audio?.Codec == codec.ToUpperInvariant() && restored.Audio.Tags["TRACK"] == "2/3"
                && Metadata.Read(path, restored) == restored, "Stored M4A metadata and idempotent repair");
        }
        var tag = new ATL.Track(path);
        Check(tag.TrackNumber == 2 && tag.EmbeddedPictures.First().PictureData.Length > 100, "Track number / cover");
        var repaired = Metadata.Read(path, song with { Title = "User", Artist = "未知歌手", Album = "",
            AddedAt = "2026-01-02", LastPlayed = "2026-01-03", PlayCount = 4, AdvanceMs = 100 });
        Check(repaired is { Title: "User", Artist: "Artist", Album: "Album", AddedAt: "2026-01-02",
            LastPlayed: "2026-01-03", PlayCount: 4, AdvanceMs: 100 } && repaired.Id == song.Id, "Repair");
        var lines = Lyrics.Load(song, false).Lines;
        Check(lines.SelectMany(l => l.Words).SequenceEqual([new Word(2000, 2500, "A "), new(2500, 3000, "B"),
            new(3000, 3500, "C"), new(4000, 6000, "D")]), "Enhanced LRC timing and whitespace");
        Check(!Metadata.CanExport(song), "M4A tags must stay read-only");
        string copy = Path.Combine(temp.FullName, "copy.m4a");
        try { await Metadata.ExportAsync(song, copy, "Copy", "", ""); throw new Exception("Unexpected export"); }
        catch (IOException) { }
        Check(!File.Exists(copy) && original.SequenceEqual(File.ReadAllBytes(path)), "Read-only source");
        await Play(path, streamed: false);
        await Play(path, streamed: true);
        if (codec == "alac") await CheckRemote(original, ranges: false);
        Console.WriteLine($"{codec} passed metadata, artwork, lyrics, read-only export, playback and seek.");
    }
    Check(Metadata.Scan([temp.FullName], [], default).Count == 2, "Directory import");
    Check(CloudFiles.Songs([new("id", "audio.M4A")], Origin.Drive).Single().Title == "audio"
        && RemoteHttp.Mime("audio.m4a") == "audio/mp4", "Cloud import");
    await CheckFreeform(temp.FullName);
}
finally
{
    if (temp.Parent?.FullName == Path.TrimEndingDirectorySeparator(Path.GetTempPath()) &&
        temp.Name.StartsWith("LyricsAdapter-M4A-", StringComparison.Ordinal)) temp.Delete(recursive: true);
}

static async Task CheckFreeform(string folder)
{
    static byte[] Box(string type, params byte[][] parts)
    {
        byte[] bytes = [0, 0, 0, 0, .. Encoding.Latin1.GetBytes(type), .. parts.SelectMany(x => x)];
        BinaryPrimitives.WriteInt32BigEndian(bytes, bytes.Length);
        return bytes;
    }
    var freeform = Box("----", Box("mean", new byte[4], "com.apple.iTunes"u8.ToArray()),
        Box("name", new byte[4], "LYRICS"u8.ToArray()),
        Box("data", [0, 0, 0, 2, 0, 0, 0, 0], Encoding.BigEndianUnicode.GetBytes("[00:01.00]<00:01.00>甲<00:02.00>乙")));
    string path = Path.Combine(folder, "freeform.m4a");
    File.WriteAllBytes(path, Box("moov", Box("udta", Box("meta", new byte[4], Box("ilst", freeform)))));
    var line = Lyrics.Load(new Song("test", path, "", "", "", 6), false).Lines.Single();
    Check(line.Text == "甲乙" && line.Words.Length == 2 && line.Words[1] == new Word(2000, 6000, "乙"),
        "UTF-16BE freeform lyrics");
    Console.WriteLine("Directory, cloud discovery and freeform lyrics passed.");

    static byte[] Value(int type, byte[] payload) => Box("data", [0, 0, 0, (byte)type, 0, 0, 0, 0], payload);
    static byte[] Tag(string key, string text) => Box("----", Box("mean", new byte[4], "com.apple.iTunes"u8.ToArray()),
        Box("name", new byte[4], Encoding.UTF8.GetBytes(key)), Value(1, Encoding.UTF8.GetBytes(text)));
    const string xml = """
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata" xmlns:itunes="http://music.apple.com/lyric-ttml-internal" itunes:timing="Word">
        <body><div><p begin="00:01.000" end="00:03.000"><span begin="00:01.000" end="00:01.500">A</span><span begin="00:02.000" end="00:03.000">B</span></p></div></body></tt>
        """;
    var tags = Box("ilst", Box("cnID", Value(21, [0x80,0,0,1])), Box("plID", Value(21, [0,0,0,1,0,0,0,1])),
        Box("atID", Value(21, [0,0,0,42])), Box("disk", Value(0, [0,0,0,1,0,2])),
        Tag("ISRC", "TEST00000001"), Tag("com.apple.iTunes.TTML", xml), Box("©lyr", Value(1, "plain"u8.ToArray())));
    var cookie = new byte[24];
    cookie[5] = 24; cookie[9] = 2;
    BinaryPrimitives.WriteInt32BigEndian(cookie.AsSpan(20), 96000);
    var sample = Box("alac", new byte[28], Box("alac", new byte[4], cookie));
    var track = Box("trak", Box("mdia", Box("minf", Box("stbl", Box("stsd", new byte[8], sample)))));
    var movie = Box("moov", track, Box("udta", Box("meta", new byte[4], tags)));
    byte[] fixture = [.. Box("ftyp", "M4A "u8.ToArray()), .. Box("mdat", new byte[1024 * 1024]), .. movie];
    var parsed = M4AMetadata.Read(new MemoryStream(fixture), 6);
    Check(parsed.Audio is { Codec: "ALAC", BitDepth: 24, SampleRate: 96000, Channels: 2 }
        && parsed.Audio.Quality(true) == "Hi-Res Lossless", "High resolution ALAC");
    var fields = parsed.Audio.Tags;
    Check(fields["CNID"] == "2147483649" && fields["PLID"] == "4294967297" && fields["ATID"] == "42"
        && fields["DISC"] == "1/2" && fields["ISRC"] == "TEST00000001", "Apple IDs");
    Check(parsed.Captions.Lines.Single().Words.SequenceEqual([new Word(1000,1500,"A"), new(2000,3000,"B")]),
        "Apple TTML word timing and gaps");
    await CheckRemote(fixture, ranges: true);
}

static async Task CheckRemote(byte[] bytes, bool ranges)
{
    using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
    var ct = timeout.Token;
    using var listener = new TcpListener(IPAddress.Loopback, 0);
    listener.Start();
    var url = new Uri($"http://{listener.LocalEndpoint}/stream");
    async Task Serve()
    {
        int sent = 0;
        for (int i = 0; i < (ranges ? 6 : 1); i++)
        {
            using var client = await listener.AcceptTcpClientAsync(ct);
            using var socket = client.GetStream();
            using var input = new StreamReader(socket, Encoding.ASCII);
            string? range = null;
            bool auth = false;
            while (await input.ReadLineAsync(ct) is { Length: > 0 } line)
            {
                if (line.StartsWith("Range: bytes=")) range = line[13..];
                if (line == "Authorization: Bearer fixture") auth = true;
            }
            Check(auth && range != null, "Missing source headers");
            int start = 0, end = bytes.Length - 1;
            string status = "200 OK";
            if (ranges)
            {
                var pair = range!.Split('-');
                start = int.Parse(pair[0]);
                end = Math.Min(Math.Min(end, int.Parse(pair[1])), start + 65535);
                status = $"206 Partial Content\r\nContent-Range: bytes {start}-{end}/{bytes.Length}";
            }
            int count = end - start + 1;
            sent += count;
            string header = $"HTTP/1.1 {status}\r\nContent-Type: audio/mpeg\r\nETag: \"v1\"\r\nContent-Length: {count}\r\nConnection: close\r\n\r\n";
            await socket.WriteAsync(Encoding.ASCII.GetBytes(header), ct);
            await socket.WriteAsync(bytes.AsMemory(start, count), ct);
        }
        Check(!ranges || sent < 270000, "Read audio body for metadata");
    }
    var server = Serve();
    var (data, mime) = await MediaStream.Open(new(url, "audio/mpeg", GetBearer: (_, _) => Task.FromResult("fixture")), ct);
    using (data)
    {
        var movie = await MediaStream.Inspect(data, 6, ct);
        Check(mime == "audio/mp4" && data.Position == 0 && movie?.Audio.Codec == "ALAC"
            && movie.Captions.Lines[0].Words.Length == 2, "Remote M4A, cursor and captions");
        if (!ranges) Check(movie!.Cover is { Length: > 100 }, "Remote artwork");
    }
    await server;
    Console.WriteLine($"Remote {(ranges ? "range" : "spool")} probe passed.");
}

static async Task Play(string path, bool streamed)
{
    using var player = new MediaPlayer { AutoPlay = false, IsMuted = true, Volume = 0 };
    using var stream = streamed ? File.OpenRead(path).AsRandomAccessStream() : null;
    using var source = stream == null ? MediaSource.CreateFromUri(new Uri(path)) :
        MediaSource.CreateFromStream(stream, RemoteHttp.Mime(path));
    var error = new TaskCompletionSource<string>();
    player.MediaFailed += (_, e) => error.TrySetResult(e.Error + " " + e.ErrorMessage);
    player.Source = new MediaPlaybackItem(source);
    player.Play();
    var session = player.PlaybackSession;
    var timer = Stopwatch.StartNew();
    async Task WaitFor(double target)
    {
        while (session.PlaybackState != MediaPlaybackState.Playing || session.Position.TotalSeconds < target)
        {
            if (error.Task.IsCompleted) throw new Exception(await error.Task);
            Check(timer.Elapsed.TotalSeconds < 10, $"Playback stalled at {session.Position}");
            await Task.Delay(50);
        }
    }
    await WaitFor(.15);
    Check(session.CanSeek && Math.Abs(session.NaturalDuration.TotalSeconds - 6) < .1, "Media duration / seek");
    timer.Restart();
    session.Position = TimeSpan.FromSeconds(4);
    await WaitFor(4.2);
    Check(timer.Elapsed.TotalSeconds < 3, "Playback did not jump to 4s");
    player.Pause();
    player.Source = null;
}
