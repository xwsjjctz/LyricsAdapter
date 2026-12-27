// SPDX-License-Identifier: GPL-3.0-only
// Windows, .NET 10 and ffmpeg.exe on PATH (fixture generation only).
// dotnet run --project native/winui3/Tests/M4A -- --preview
using System.Buffers.Binary;
using System.Diagnostics;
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
        Console.WriteLine($"{codec} passed metadata, artwork, lyrics, read-only export, playback and seek.");
    }
    Check(Metadata.Scan([temp.FullName], [], default).Count == 2, "Directory import");
    Check(CloudFiles.Songs([new("id", "audio.M4A")], Origin.Drive).Single().Title == "audio"
        && RemoteHttp.Mime("audio.m4a") == "audio/mp4", "Cloud import");
    CheckFreeform(temp.FullName);
}
finally
{
    if (temp.Parent?.FullName == Path.TrimEndingDirectorySeparator(Path.GetTempPath()) &&
        temp.Name.StartsWith("LyricsAdapter-M4A-", StringComparison.Ordinal)) temp.Delete(recursive: true);
}

static void CheckFreeform(string folder)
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
