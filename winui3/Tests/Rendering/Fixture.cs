// SPDX-License-Identifier: GPL-3.0-only
// Included only for -p:RenderBenchmark=true. Run with --preview --render-stats.
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Text;
using Microsoft.UI.Composition;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml.Hosting;
using System.Diagnostics;
using System.Globalization;
using Windows.Foundation;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private static Library RenderFixture()
    {
        var fixture = new Library();
        fixture.Options.List = true;
        fixture.Options.Flow = false;
        fixture.Options.WordSync = !Flag("--lines");
        string file = Path.Combine(AppContext.BaseDirectory, "render-fixture.m4a");
        var audio = Flag("--m4a") ? Metadata.Read(file).Audio : null;
        int[] starts = [0, 400, 800, 1400, 2500, 5700, 6150, 6600, 7500, 8900, 10000];
        bool cadence = Flag("--cadence");
        bool accents = Flag("--accents");
        var captions = Enumerable.Range(0, cadence ? 120 : 40).Select(i =>
        {
            if (accents)
            {
                int t = i / 4 * 20000;
                return (i % 4) switch
                {
                    0 => new Line(t, t + 4000, "逐字预览 Light", [
                        new(t, t + 400, "逐字"), new(t + 400, t + 800, "预览 "),
                        new(t + 800, t + 1600, "Li"), new(t + 1600, t + 4000, "ght")], Translation: "Short syllables and sustain"),
                    1 => new Line(t + 4000, t + 8000, "字形测试  长音", [
                        new(t + 4000, t + 4800, "字形测试  "), new(t + 4800, t + 5400, "长"),
                        new(t + 5400, t + 8000, "音")], Translation: "Last note"),
                    2 => new Line(t + 8000, t + 12000, "换行预览 office cafe\u0301 descenders gyp", [
                        new(t + 8000, t + 8800, "换行预览 "), new(t + 8800, t + 10200, "office "),
                        new(t + 10200, t + 10800, "cafe\u0301 "), new(t + 10800, t + 12000, "descenders gyp")]),
                    _ => new Line(t + 18000, t + 20000, "时钟   间隔", [
                        new(t + 18000, t + 18400, "时钟   "), new(t + 19500, t + 20000, "间隔")])
                };
            }
            if (cadence)
            {
                int j = i % 10, at = i / 10 * 10000 + starts[j];
                int length = j == 4 ? 900 : starts[j + 1] - starts[j];
                return new Line(at, at + length, $"逐行测试 {i + 1:D2}", [],
                    Translation: j % 3 == 2 ? null : $"{at / 1000d:F2} s");
            }
            int ms = i * 3000;
            if (Flag("--duet"))
            {
                ms = i / 2 * 6000;
                if (i % 2 == 1)
                    return new Line(ms + 1500, ms + 4500, "مرحبا بكم",
                        [new(ms + 1500, ms + 2600, "مرحبا "), new(ms + 2600, ms + 4500, "بكم")],
                        Right: true, Backing: true, Translation: "Backing voice");
                return new Line(ms, ms + 4000, "换行和长音 测试 Alternate layout",
                    [new(ms, ms + 1100, "换行和长音 "), new(ms + 1100, ms + 2600, "测试 "),
                        new(ms + 2600, ms + 4000, "Alternate layout")], Translation: $"Lead voice {i / 2 + 1:D2}");
            }
            string[] words = ["播放 ", "进度 ", "测试 ", $"{i + 1:D2}"];
            return new Line(ms, ms + 3000, string.Concat(words), Flag("--lines") ? [] :
                words.Select((w, j) => new Word(ms + j * 750, ms + (j + 1) * 750, w)).ToArray(),
                Translation: $"Timing sample {i + 1:D2}");
        }).ToArray();
        for (int i = 0; i < 80; i++)
        {
            string title = Flag("--long-title") ? $"Long scrolling title {i:D2} · ABCDEFGHIJKLMNOPQRSTUVWXYZ" : $"Title {i:D2}";
            fixture.Local.Songs.Add(new($"test-{i}", file, title, "Artist", $"Album {i / 10}", 120,
                Artwork.Asset(i % 2 == 0 ? "default.webp" : "wall-background.jpg")) { CachedLyrics = captions, Audio = audio });
        }
        fixture.Select(fixture.Local, fixture.Local.Songs[4]);
        // A fixed caption clock makes screenshots reproducible, including in
        // the middle of overlapping lifts. This switch is preview-only.
        var sample = Environment.GetCommandLineArgs().FirstOrDefault(x => x.StartsWith("--at-ms=", StringComparison.Ordinal));
        if (Flag("--paused") && sample != null && int.TryParse(sample.AsSpan(8), out int ms))
            fixture.Active.Position = Math.Clamp(ms, 0, 119999) / 1000d;
        return fixture;
    }

    private async void RunFixture()
    {
        string? playbackError = null;
        player.Error += message => playbackError = message;
        if (!Flag("--paused")) player.Resume();
        if (Flag("--interactive")) return;
        if (Flag("--exercise"))
        {
            try
            {
                await Exercise();
                if (legacy) throw new InvalidOperationException("Unexpected fallback");
            }
            catch (Exception ex)
            {
                File.WriteAllText(Path.Combine(AppContext.BaseDirectory, "exercise-error.log"), ex.ToString());
                Environment.ExitCode = 3;
            }
            if (!closed) Close();
            return;
        }
        // Media opening and the initial Win2D device setup can vary by
        // several seconds. Keep that variability out of the steady sample.
        double until = Now + 10;
        bool Ready() => scene?.StartupOpacity == 0 && player.Captions.Lines.Length > 0 &&
            (Flag("--paused") || player.Rate > 0);
        while (!closed && !Ready() && Now < until) await Task.Delay(40);
        if (closed) return;
        if (!Ready())
        {
            File.WriteAllText(Path.Combine(AppContext.BaseDirectory, $"startup-{Environment.ProcessId}.log"),
                $"startup={scene?.StartupOpacity} lines={player.Captions.Lines.Length} pending={player.Pending} " +
                $"playing={player.Playing} rate={player.Rate} position={player.Position} error={playbackError}");
            Environment.ExitCode = 4;
            Close();
            return;
        }
        using var process = Process.GetCurrentProcess();
        string marker = $"ready-{process.Id}-{process.StartTime.ToFileTimeUtc()}.txt";
        File.WriteAllText(Path.Combine(AppContext.BaseDirectory, marker), Now.ToString("F3", CultureInfo.InvariantCulture));
        await Task.Delay(15_000);
        if (!closed)
        {
            if (!Flag("--paused") && (!player.Playing || player.Position < 10) ||
                legacy != Flag("--legacy-render") || hidden) Environment.ExitCode = 2;
            Close();
        }
    }

    private async Task CheckNativeMotion()
    {
        // Compare an actual stopped compositor property to the curve used
        // for pointer hits, and interrupt a second spring as a seek would.
        var rootVisual = (ContainerVisual)ElementCompositionPreview.GetElementChildVisual(layers);
        var motion = new LyricMotion(11.6f, .91f, 0);
        using var step = motion.Spring(rootVisual.Compositor, 0);
        using var following = rootVisual.Compositor.CreateContainerVisual();
        using var seeking = rootVisual.Compositor.CreateContainerVisual();
        rootVisual.Children.InsertAtTop(following);
        rootVisual.Children.InsertAtTop(seeking);
        try
        {
            step.FinalValue = new System.Numerics.Vector3(0, 100, 0);
            following.StartAnimation(nameof(Visual.Offset), step);
            seeking.StartAnimation(nameof(Visual.Offset), step);
            double started = Now;
            await Task.Delay(300);
            double elapsed = Now - started;
            following.StopAnimation(nameof(Visual.Offset));
            LyricMotion.Snap(seeking, nameof(Visual.Offset), new(0, 140, 0));
            await Task.Delay(200);
            float expected = 100 + motion.At(elapsed, -100, 0).Offset;
            if (Math.Abs(following.Offset.Y - expected) > 12 || Math.Abs(seeking.Offset.Y - 140) > .01)
                throw new InvalidOperationException($"Spring after {elapsed:F3}s: {following.Offset.Y:F1}/{expected:F1}, seek {seeking.Offset.Y:F1}/140");
        }
        finally
        {
            rootVisual.Children.Remove(following);
            rootVisual.Children.Remove(seeking);
        }
    }

    private static void CheckWordRendering()
    {
        var device = CanvasDevice.GetSharedDevice();
        using var surface = new CanvasRenderTarget(device, 280, 230, 144);
        using var format = new CanvasTextFormat { FontFamily = "Calibri", FontSize = 38 };
        var line = new Line(0, 6500, "office 音 مرحبا", [
            new(0, 250, " of"), new(250, 500, "f"), new(500, 750, "ice "),
            new(3000, 5000, "音 "), new(5500, 6500, "مرحبا")]);
        using var layout = new CanvasTextLayout(surface, line.Text, format, 164, 0);
        using var sweep = WordSweep.Create(surface, line, layout, 38) ?? throw new InvalidOperationException("No glyphs");
        if (layout.LineCount < 2 || sweep.Front(225) >= sweep.Front(375) ||
            sweep.Front(375) >= sweep.Front(525) || sweep.Front(800) != sweep.Front(2800))
            throw new InvalidOperationException("Wrapped and joined syllable sweep");

        int due = int.MaxValue;
        if (sweep.Sample(2100, false, ref due, out var moving) != 1500 || moving || due != 2600)
            throw new InvalidOperationException("Idle interval before long-note lift");
        due = int.MaxValue;
        if (sweep.Sample(2700, true, ref due, out moving) != 750 || moving || due != 3000)
            throw new InvalidOperationException("Reduced motion anticipated a word");
        byte[] Paint(int time, bool reduced)
        {
            using (var draw = surface.CreateDrawingSession())
            {
                draw.Clear(Microsoft.UI.Colors.Transparent);
                sweep.Draw(draw, time, reduced);
            }
            return surface.GetPixelBytes();
        }
        var mid = Paint(4020, false);
        var flat = Paint(4020, true);
        var rtl = Paint(6070, false);
        if (!mid.Any(b => b != 0) || mid.SequenceEqual(flat) || mid.SequenceEqual(rtl) ||
            !mid.SequenceEqual(Paint(4020, false)))
            throw new InvalidOperationException("Repeatable long-note and RTL rendering after seek");
    }

    private async Task Exercise()
    {
        static void Check(bool pass, string step)
        {
            if (!pass) throw new InvalidOperationException(step);
        }
        async Task WaitFor(Func<bool> ready, string step, double seconds = 4)
        {
            var until = Now + seconds;
            while (!closed && !ready() && Now < until) await Task.Delay(40);
            Check(!closed && ready(), step);
        }
        var sync = new PlaybackClock();
        CheckWordRendering();
        var wall = new Wall();
        foreach (int width in new[] { 385, 749, 750, 900, 1200, 1500 })
        foreach (int count in Enumerable.Range(1, 16))
        {
            wall.Arrange(width, count, -1, 0, false);
            double height = wall.Height;
            var original = Enumerable.Range(0, count).Select(i => wall[i]).ToArray();
            Check(wall.Gap == (width < 750 ? 3 : 5), "Poster breakpoint");
            for (int active = 0; active < count; active++)
            {
                wall.Arrange(width, count, active, 0, false);
                Check(wall.Height == height, "Expanded panel moved the next band");
                for (int i = 0; i < count; i++)
                {
                    var tile = wall[i];
                    var (first, end) = wall.VisibleRange(tile.Top, tile.Height);
                    Check(first <= i && i < end && tile.Left >= 0 && tile.Top >= 0 &&
                        tile.Right <= width && tile.Bottom <= height, "Poster bounds or culling");
                    if (width == 1200 && (original[i].Left < 600) != (original[active].Left < 600))
                        Check(tile == original[i], "Expansion crossed panel edge");
                    for (int j = 0; j < i; j++)
                    {
                        var other = wall[j];
                        Check(tile.Left >= other.Right || tile.Right <= other.Left ||
                            tile.Top >= other.Bottom || tile.Bottom <= other.Top, "Overlapping posters");
                    }
                }
            }
        }
        wall.Arrange(900, 8, -1, 0, false);
        wall.Arrange(900, 8, 2, 0, true);
        wall.Arrange(900, 8, 2, .28, true);
        var halfway = wall[2];
        Check(wall.Moving && Math.Abs(halfway.Height - 245) < .01, "Poster side strip missed midpoint");
        wall.Arrange(900, 8, 1, .28, true);
        Check(wall[2] == halfway, "Interrupted poster movement jumped");
        wall.Arrange(900, 8, 1, .3, false);
        Check(!wall.Moving && wall[1].Width == 395 && wall[1].Height == 395, "Reduced poster motion");
        foreach (var (width, target) in new[] { (385, 1200), (1200, 385) })
        {
            wall.Arrange(width, 120, 3, 0, false);
            var resize = new WallResize(wall, 120, width, 800, 0, target, 800, 90);
            var firstFrame = resize.At(width, 800);
            var lastFrame = resize.At(target, 800);
            Check(firstFrame.Moving < 0 && firstFrame.OutgoingDetails == 1 && firstFrame.Blend == 0 &&
                lastFrame.Moving < 0 && lastFrame.IncomingDetails == 1 && lastFrame.Blend == 1, "Preset endpoints");
            var middle = resize.At(792.5f, 800);
            Check(middle.Moving == 3 && middle.Blend == .5f && middle.OutgoingDetails == 0 &&
                middle.IncomingDetails == 0 && middle.Cover.Width > 0, "Single moving poster");
            wall.Arrange(width, 120, 100, 0, false);
            var offscreen = new WallResize(wall, 120, width, 800, 0, target, 800, 90);
            Check(offscreen.At(792.5f, 800).Moving < 0 && offscreen.Anchor == null, "Offscreen poster moved");
        }
        Check(Scene.PosterPulse(float.NaN) == 0 && Scene.PosterPulse(0) == 0 &&
            Scene.PosterPulse(.01f) == 0 && Scene.PosterPulse(.25f) > 0 &&
            Scene.PosterPulse(.25f) < Scene.PosterPulse(.75f) && Scene.PosterPulse(2) == 1,
            "Poster glow must follow measured audio and stay dark without a signal");
        Check(sync.Calibrate(0, 1, 1, 0) && !sync.Calibrate(.6, 1.62, 1, 0) &&
            sync.Calibrate(1.2, 2, 1, 0), "Clock drift");
        Check(sync.Calibrate(1.3, 2, 0, 0) && !sync.Calibrate(2.3, 2, 0, 0) &&
            sync.Calibrate(2.5, 2, 1, 0) && sync.Calibrate(2.51, 3, 1, 1), "Buffer, resume and seek");
        Check(sync.Calibrate(3, 3, 0, 2) && sync.Calibrate(3.1, 45, 0, 2) &&
            !sync.Calibrate(4, 45, 0, 2), "Asynchronous paused seek");
        Check(sync.Calibrate(4.1, 45, 2, 2) && !sync.Calibrate(4.8, 46.4, 2, 2) &&
            sync.Calibrate(5, 46.8, .75, 2) && !sync.Calibrate(6, 47.55, .75, 2), "Playback rate");
        Line[] cues = [
            new(0, 400, "A", []), new(400, 800, "B", []), new(800, 1400, "C", []),
            new(4000, 4600, "D", []), new(4000, 6600, "E", []),
            new(5300, 7300, "Harmony", [], Backing: true), new(8000, 9000, "F", [])
        ];
        var cuesByTime = new LyricTimeline(cues);
        Check(cuesByTime.Index(-100) == -1 && cuesByTime.Index(3399) == 2 && cuesByTime.Index(3400) == 3 &&
            cuesByTime.Index(4500) == 5 && cuesByTime[5].First == 4, "Silence and paired vocals");
        Check(cuesByTime.Focus(0, 5, 4500, true) == (3, 7300) &&
            cuesByTime.Focus(0, 5, 4600, true) == (4, 7300) &&
            cuesByTime.Focus(2, 5, 7000, false) == (3, 7300) &&
            cuesByTime.Focus(2, 6, 8000, false) == (6, 9000), "Overlapping groups and seek");
        var breaks = new LyricTimeline([new(0, 1000, "Short", []), new(8000, 10000, "Long", [])]);
        Check(breaks.Interlude(0, 1000, 999) == default && breaks.Interlude(0, 1000, 4000) == (1000, 7150) &&
            breaks.Interlude(0, 1000, 7150) == default && breaks.Interlude(1, 10000, 10500) == default, "Interludes");
        var dots = new LyricInterlude.Dots(36, 590, 810);
        Check(Math.Abs(dots.Height - 58.3f) < .01f && dots.Point(1).Y == 9 &&
            dots.Point(2).X - dots.Point(1).X == 31 && dots.HalfWidth == 69, "Interlude padding and pitch");
        var quick = cuesByTime.Follow(1);
        var rest = cuesByTime.Follow(3);
        Check(quick.Omega > rest.Omega && rest.Delay(2, -2) == 0 &&
            rest.Delay(2, 0) == .1 && rest.Delay(2, 1) > rest.Delay(2, 0) &&
            rest.Delay(2, 2) < .2 && LyricMotion.Browse.Delay(5, 5) == 0, "Line cadence");
        var shortWord = new WordMotion(0, 200);
        Check(shortWord.Last == 1000 && shortWord.At(600, false, false).Y < shortWord.At(200, false, false).Y &&
            shortWord.At(1000, false, false).Y == -.05f, "Lift outlasts short sweep");
        var accent = shortWord.Emphasize(1000, 3000, true, 0, 4);
        var tail = accent with { Index = 3 };
        Check(accent.First == 0 && accent.At(800, false, false).Y < -.05f &&
            accent.At(2200, false, false).Scale > tail.At(2200, false, false).Scale &&
            accent.At(2200, false, false).Glow > 0 && tail.Last > accent.Last &&
            accent.At(2200, false, true) == new WordPose(0, 0, 1, 0), "Stagger and reduced motion");
        string sample = "春风 e\u0301 𠀀";
        var parts = Syllable.Split(new Line(0, 1200, sample, [new(0, 1200, sample)]));
        Check(parts.Length == 4 && parts[0].End == 300 && parts[1].End == 600 && parts[2].To - parts[2].From == 2 &&
            parts[3].To == sample.Length && parts[3].End == 1200, "Graphemes and spaces");
        Check(quick.At(0, 120, -10) == (120, -10) &&
            quick.At(.2, 120, 0).Offset < rest.At(.2, 120, 0).Offset &&
            Math.Abs(quick.At(.4, 120, 0).Offset) < 6 && rest.At(rest.SettleTime, 120, 0) == default, "Spring");
        await WaitFor(() => scene?.StartupOpacity == 0 && player.Rate > 0 && player.Captions.Lines.Length > 0,
            "Playback and startup", 10);
        await Task.Delay(500);
        player.Pause();
        await WaitFor(() => player.Rate == 0, "Pause");
        var stage = scene!;
        var stats = RenderStats.Current ?? throw new InvalidOperationException("Missing renderer counters");
        if (!stage.Reduced) await CheckNativeMotion();
        async Task Hover(Point point)
        {
            stage.Pointer = point;
            Request(RenderDirty.Pointer);
            await Task.Delay(110);
        }
        int painted = stats.LibraryDraws;
        await Hover(new(Layout.Width * .6, Layout.RowsTop + 28));
        await Hover(new(Layout.Width * .6, Layout.RowsTop + 82));
        Check(stats.LibraryDraws == painted, "List hover repainted library");
        var glass = stats.GlassDraws;
        await Hover(new(Layout.Bar.X + 12, Layout.Bar.Y + 20));
        int masks = stats.RimMasks;
        await Hover(new(Layout.Bar.Right - 60, Layout.Bar.Y + 8));
        Check(stats.GlassDraws == glass && stats.RimMasks == masks, "Pointer rebuilt glass");
        Check(stage.Reduced || stage.Opaque || masks > 0, "Missing retained highlight");
        await Hover(new(-100, -100));
        var bar = stage.SeekTrack;
        stage.BeginSlider(false, Now);
        stage.PreviewSeek(new Point(bar.X + .4 * bar.Width, bar.Y));
        Check(Math.Abs(stage.Preview!.Value - player.Duration * .4) < .01, "Preview");
        player.Seek(stage.Preview.Value);
        stage.EndSlider(Now);
        await Task.Delay(350);
        Check(Math.Abs(player.Position - 48) < .3 && stage.Preview == null, "Seek while paused");
        ToggleFocus();
        Point Anchor() => new(Layout.Lyrics.X + Layout.Lyrics.Width / 2,
            Layout.Lyrics.Y + Layout.LyricAnchor + (Layout.Portrait ? 10 : 0));
        await WaitFor(() => stage.Focus.Fraction(Now) == 1 && stage.LyricAt(Anchor(), Now) == 48000, "Line anchor");
        await Task.Delay(250);
        int framesBeforeLoss = stats.Frames;
        RestoreSurfaces(this, EventArgs.Empty);
        await WaitFor(() => stats.Frames >= framesBeforeLoss + 2 && stage.LyricAt(Anchor(), Now) == 48000,
            "Rebuild retained surfaces while paused");
        stage.ScrollLyrics(Anchor(), 270, Now);
        Invalidate();
        await Task.Delay(600);
        Check(stage.LyricAt(Anchor(), Now) > 48000, "Manual lyrics browsing");
        await WaitFor(() => stage.LyricAt(Anchor(), Now) == 48000, "Auto-follow");
        // Interrupt the return animation before its tail has settled.
        stage.ResetLyrics();
        player.Seek(57);
        await WaitFor(() => stage.LyricAt(Anchor(), Now) == 57000, "Seek during spring");
        await Task.Delay(400);
        Check(stage.LyricAt(Anchor(), Now) == 57000, "Stale anchor after seek");
        Point AtLine(int ms) => Enumerable.Range(0, (int)Layout.Lyrics.Height / 4)
            .Select(i => new Point(Anchor().X, Layout.Lyrics.Y + 4 * i))
            .First(p => stage.LyricAt(p, Now) == ms);
        Click(AtLine(63000));
        Check(Math.Abs(player.Position - 63) < .1, "Lyric click did not seek immediately");
        if (!stage.Reduced)
            await WaitFor(() => stage.LyricAt(Anchor(), Now) == 60000, "Missing intermediate lyric during click seek");
        await WaitFor(() => stage.LyricAt(Anchor(), Now) == 63000 && player.Position > 63.3, "Click seek and resume");
        Click(AtLine(57000));
        if (!stage.Reduced)
            await WaitFor(() => stage.LyricAt(Anchor(), Now) == 60000, "Missing reverse lyric animation");
        await WaitFor(() => stage.LyricAt(Anchor(), Now) == 57000 && player.Position < 58, "Reverse click seek");
        int changes = stats.BackgroundTransitions;
        player.Step(1);
        await WaitFor(() => player.Rate > 0 && lib.Current?.Id == "test-5" &&
            (stage.Reduced || stats.BackgroundTransitions > changes), "Artwork crossfade");
        await Task.Delay(250);
        int draws = stats.BackgroundDraws;
        await Task.Delay(300);
        Check(stats.BackgroundDraws - draws < 3, "Static crossfade repainted backdrop");
        player.Step(-1);
        await WaitFor(() => player.Rate > 0 && lib.Current?.Id == "test-4" &&
            (stage.Reduced || stats.BackgroundTransitions > changes + 1), "Interrupt crossfade");
        Pref.Flow = true;
        Invalidate();
        Palette(false);
        await WaitFor(() => PanelOpen && stage.PanelOpacity == 1, "Palette");
        ClosePanel();
        Settings(Section.Labs);
        await WaitFor(() => PanelOpen && stage.PanelOpacity == 1, "Settings");
        stage.PanelPointer = new(stage.Panel.Left + 18, stage.Panel.Top + 50);
        Request(RenderDirty.Overlay);
        await Task.Delay(150);
        ClosePanel();
        int originalWidth = AppWindow.Size.Width;
        ToggleWindowOrientation();
        if (!stage.Reduced)
        {
            await WaitFor(() => windowTransition != null && AppWindow.Size.Width < originalWidth, "Missing window transition");
            ToggleWindowOrientation();
            await WaitFor(() => windowTransition == null && !Layout.Portrait, "Interrupt window transition");
            ToggleWindowOrientation();
        }
        await WaitFor(() => windowTransition == null && Layout.Portrait && !PanelOpen, "Rotate");
        Wake();
        await WaitFor(() => stage.ControlOpacity > .95 && stage.Buttons().Count() == 5, "Portrait controls");
        stage.BeginSlider(true, Now);
        stage.AnimateIcon("mute", true, Now);
        Request(RenderDirty.Transport);
        await Task.Delay(100);
        stage.EndSlider(Now);
        stage.AnimateIcon("mute", false, Now);
        Request(RenderDirty.Transport);
        await Task.Delay(500);
        Check(!stage.EditingVolume && stage.ControlOpacity > 0, "Portrait slider and icon release");
        player.Pause();
        Pref.Flow = false;
        Hold(true, keyboard: true);
        Invalidate();
        await WaitFor(() => player.Rate == 0 && stage.ControlOpacity == 1, "Hold portrait controls");
        await Task.Delay(700);
        int beforePress = stats.Frames;
        stage.AnimateIcon("mode", null, Now);
        Request(RenderDirty.Transport);
        await Task.Delay(520);
        Check(stats.Frames - beforePress is >= 1 and <= 4, "Icon animation redrew transport every frame");
        Hold(false, keyboard: true);
        player.Step(1);
        await WaitFor(() => player.Rate > 0 && player.Position < 3 && lib.Current?.Id == "test-5", "Next");
        if (AppWindow.Presenter is OverlappedPresenter presenter)
        {
            presenter.Minimize();
            await WaitFor(() => hidden, "Minimize");
            await Task.Delay(150);
            int frames = stats.Frames;
            await Task.Delay(500);
            Check(stats.Frames == frames, "Hidden window still drawing");
            presenter.Restore();
            await WaitFor(() => !hidden && scene?.LyricAt(Anchor(), Now) != null, "Restore");
        }
        int narrowWidth = AppWindow.Size.Width;
        ToggleWindowOrientation();
        if (!stage.Reduced)
            await WaitFor(() => windowTransition != null && AppWindow.Size.Width > narrowWidth, "Missing landscape transition");
        await WaitFor(() => windowTransition == null && !Layout.Portrait, "Landscape");
        ToggleFocus();
        await WaitFor(() => stage.Focus.Fraction(Now) == 0 && stage.Buttons().Count() == 5, "Library controls");
        ToggleLayout();
        await Task.Delay(1300);
        Check(!Pref.List && stage.SongAt(new(112, 120)) >= 0, "Cover wall");
        painted = stats.LibraryDraws;
        await Hover(new(112, 120));
        await Hover(new(530, 120));
        await Hover(new(-100, -100));
        await Task.Delay(500);
        Check(stats.LibraryDraws == painted, "Poster hover repainted library");
        if (!stage.Reduced)
        {
            stage.Locate(5);
            Request(RenderDirty.Library);
            await WaitFor(() => stats.LibraryDraws > painted && stage.MeteringPoster && !stage.NeedsFrame, "Visible poster meter");
            painted = stats.LibraryDraws;
            player.ToggleMute();
            await Task.Delay(150);
            Check(!stage.MeteringPoster, "Muted poster meter");
            player.ToggleMute();
            await WaitFor(() => stage.MeteringPoster, "Unmuted poster meter");
            await Task.Delay(200);
            Check(stats.LibraryDraws == painted, "Meter updates redrew the library");
            stage.Scroll(stage.MaxScroll);
            Request(RenderDirty.Library);
            await WaitFor(() => !stage.MeteringPoster && !stage.NeedsFrame, "Offscreen poster meter");
        }
        else Check(!stage.MeteringPoster, "Reduced-motion poster meter");
        player.Pause();
        stage.Locate(5);
        Request(RenderDirty.Library);
        int pausedDraws = stats.LibraryDraws;
        await WaitFor(() => stats.LibraryDraws > pausedDraws && !stage.NeedsFrame, "Paused poster locate");
        Check(!stage.MeteringPoster, "Paused poster meter");
        // Retarget while the previous panel is still changing size.
        foreach (int index in new[] { 0, 2, 1 })
        {
            stage.ClickedPoster = index;
            player.Play(lib.View, stage.Visible[index], stage.Visible);
            Request(RenderDirty.Library);
            await Task.Delay(100);
        }
        await WaitFor(() => lib.Current?.Id == stage.Visible[1].Id && player.Rate > 0 &&
            !stage.NeedsFrame && (stage.Reduced || stage.MeteringPoster), "Interrupted poster expansion");
        player.Pause();
    }
}
