// SPDX-License-Identifier: GPL-3.0-only
// Included only for -p:RenderBenchmark=true. Run with --preview --render-stats.
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Playback;
using LyricsAdapter.WinUI.Rendering;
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
        int[] starts = [0, 400, 800, 1400, 2500, 5700, 6150, 6600, 7500, 8900, 10000];
        bool cadence = Flag("--cadence");
        var captions = Enumerable.Range(0, cadence ? 120 : 40).Select(i =>
        {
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
                Artwork.Asset(i % 2 == 0 ? "default.webp" : "wall-background.jpg")) { CachedLyrics = captions });
        }
        fixture.Select(fixture.Local, fixture.Local.Songs[4]);
        return fixture;
    }

    private async void RunFixture()
    {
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
        if (!Ready()) { Environment.ExitCode = 4; Close(); return; }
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
        Check(LyricMotion.Lead(cues, 0, -1, -100) == 0 &&
            LyricMotion.Lead(cues, 0, 4, 4500) == 3 && LyricMotion.Lead(cues, 0, 4, 4600) == 4 &&
            LyricMotion.Lead(cues, 2, 3, 7000) == 2 && LyricMotion.Lead(cues, 2, 4, 8000) == 4, "Lead and harmony");
        var quick = LyricMotion.Follow(cues, 1);
        var rest = LyricMotion.Follow(cues, 3);
        Check(quick.Omega > rest.Omega && quick.Delay(1) < rest.Delay(1) &&
            rest.Delay(-1) == 0 && rest.Delay(1) > rest.Delay(0) && rest.Delay(12) <= .24, "Line cadence");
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
        player.Resume();
        await WaitFor(() => player.Position > 57.3, "Resume");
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
        RequestWindowPreset(true);
        await WaitFor(() => Layout.Portrait && !PanelOpen, "Rotate");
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
        RequestWindowPreset(false);
        await WaitFor(() => !Layout.Portrait, "Landscape");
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
    }
}
