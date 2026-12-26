// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Dispatching;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.Streams;

namespace LyricsAdapter.WinUI.Playback;

internal sealed class Player(Library library, DispatcherQueue ui) : IDisposable
{
    private MediaPlayer? media;
    private MediaSource? source;
    private IRandomAccessStream? stream;
    private CancellationTokenSource? loading, captionLoad;
    private bool ready, intent;
    private double length;
    private int epoch;
    private readonly AudioLevel meter = new();
    public float Level(float dt) => meter.Read(Playing, dt);
    public bool Playing => intent && ready;
    public bool Pending => intent && !ready;
    public event Action? Changed;
    public event Action<string>? Error;
    public Func<Song, CancellationToken, Task<(IRandomAccessStream Stream, string Mime)>>? OpenRemote { get; set; }
    public Func<Song, CancellationToken, Task<Captions>>? RemoteLyrics { get; set; }
    public Captions Captions { get; private set; } = Captions.Empty;
    public int SeekGeneration { get; private set; }
    public double Position => library.Active.Position;
    public int CaptionMs => Lyrics.Ms(Position) + (library.Current?.AdvanceMs ?? 0);
    public double Duration => length > 0 ? length : library.Current?.Duration ?? 0;
    public void SetTranslation(Captions original, Captions translated)
    {
        if (!ReferenceEquals(Captions, original)) return;
        Captions = translated;
        SeekGeneration++;
        Changed?.Invoke();
    }
    public void Tick()
    {
        if (!ready || media == null) return;
        var session = media.PlaybackSession;
        if (session.PlaybackState is MediaPlaybackState.Playing or MediaPlaybackState.Paused)
            library.Active.Position = Math.Max(0, session.Position.TotalSeconds);
    }

    public async void RefreshLyrics()
    {
        captionLoad?.Cancel();
        captionLoad?.Dispose();
        captionLoad = new();
        var ct = captionLoad.Token;
        Captions = Captions.Empty;
        Changed?.Invoke();
        if (library.Current is not { } song) return;
        try
        {
            var result = song.Source != Origin.Local && RemoteLyrics != null && song.CaptionFile == null
                ? await RemoteLyrics(song, ct)
                : await Task.Run(() => Lyrics.Load(song, library.Options.AutoMatchLyrics), ct);
            if (ct.IsCancellationRequested) return;
            Captions = result;
            SeekGeneration++;
            Changed?.Invoke();
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { Paths.Log("captions", ex); }
    }

    public void Toggle()
    {
        if (library.Current == null)
        {
            if (library.View.Songs.FirstOrDefault() is { } first) Play(library.View, first);
            return;
        }
        if (intent) Pause();
        else Resume();
    }
    public void Pause()
    {
        intent = false;
        if (ready) { media?.Pause(); Tick(); }
        Changed?.Invoke();
    }
    public void Resume()
    {
        if (library.Current == null) return;
        intent = true;
        if (ready) media!.Play();
        else if (loading == null) Prepare();
        Changed?.Invoke();
    }
    public void Play(Shelf shelf, Song song, IEnumerable<Song>? queue = null, bool autoplay = true)
    {
        Tick();
        Release();
        library.Select(shelf, song, queue);
        RefreshLyrics();
        if (autoplay) Resume();
    }
    public void Reconcile()
    {
        Release();
        RefreshLyrics();
    }
    public void Step(int direction, bool ended = false)
    {
        var next = library.Neighbor(direction, ended);
        if (next == null) return;
        if (next.Id == library.Current?.Id) Seek(0, true);
        else Play(library.Active, next, library.Queue);
    }
    public void Seek(double seconds, bool play = false)
    {
        if (!double.IsFinite(seconds) || library.Current == null) return;
        library.Active.Position = Math.Clamp(seconds, 0, Duration > 0 ? Math.Max(0, Duration - .01) : 86400);
        SeekGeneration++;
        if (ready) media!.PlaybackSession.Position = TimeSpan.FromSeconds(Position);
        if (play) Resume();
        Changed?.Invoke();
    }
    public void SetVolume(double value, bool muted = false)
    {
        library.Options.Volume = Math.Clamp(value, 0, 1);
        library.Options.Muted = muted;
        if (media != null) media.Volume = library.Options.Gain;
        Changed?.Invoke();
    }
    public void ToggleMute() => SetVolume(library.Options.Volume, !library.Options.Muted);
    public void Mode()
    {
        library.Options.Mode = (PlaybackMode)(((int)library.Options.Mode + 1) % 3);
        Changed?.Invoke();
    }
    private void Release()
    {
        epoch++;
        loading?.Cancel();
        loading?.Dispose();
        loading = null;
        ready = intent = false;
        length = 0;
        if (media != null)
        {
            media.Pause();
            media.Source = null;
            media.Dispose();
            media = null;
        }
        source?.Dispose();
        source = null;
        stream?.Dispose();
        stream = null;
    }
    private void Fail(Exception? ex)
    {
        if (ex != null) Paths.Log("playback", ex);
        Release();
        Error?.Invoke(library.Options.English ? "Cannot play this track. Check the file or connection." : "无法播放，请检查文件或网络连接。");
        Changed?.Invoke();
    }

    // A new player per source makes late MediaOpened / Ended events harmless.
    private async void Prepare()
    {
        if (library.Current is not { } track) return;
        var gen = ++epoch;
        loading = new();
        var ct = loading.Token;
        void Post(Action action) => ui.TryEnqueue(() => { if (gen == epoch) action(); });
        try
        {
            if (track.Source == Origin.Local)
            {
                var file = await StorageFile.GetFileFromPathAsync(track.FilePath);
                if (ct.IsCancellationRequested) return;
                source = MediaSource.CreateFromStorageFile(file);
            }
            else
            {
                if (OpenRemote == null) throw new InvalidOperationException();
                var result = await OpenRemote(track, ct);
                if (ct.IsCancellationRequested) { result.Stream.Dispose(); return; }
                stream = result.Stream;
                source = MediaSource.CreateFromStream(stream, result.Mime);
            }
            var m = media = new MediaPlayer { AutoPlay = false, Volume = library.Options.Gain, AudioCategory = MediaPlayerAudioCategory.Media };
            m.MediaOpened += (_, _) => Post(() =>
            {
                ready = true;
                length = m.PlaybackSession.NaturalDuration.TotalSeconds;
                if (track.Source != Origin.Local && length > 0 && library.Current is { } current)
                    library.Update(current with { Duration = length });
                if (Position > 0 && m.PlaybackSession.CanSeek)
                    m.PlaybackSession.Position = TimeSpan.FromSeconds(Math.Min(Position, Duration > 0 ? Duration : Position));
                if (intent) m.Play();
                Changed?.Invoke();
            });
            m.MediaFailed += (_, e) => { var error = e.ExtendedErrorCode; Post(() => Fail(error)); };
            m.MediaEnded += (_, _) => Post(() => Step(1, true));
            var commands = m.CommandManager;
            commands.NextBehavior.EnablingRule = MediaCommandEnablingRule.Always;
            commands.PreviousBehavior.EnablingRule = MediaCommandEnablingRule.Always;
            commands.NextReceived += (_, e) => { e.Handled = true; Post(() => Step(1)); };
            commands.PreviousReceived += (_, e) => { e.Handled = true; Post(() => Step(-1)); };
            commands.PlayReceived += (_, e) => { e.Handled = true; Post(Resume); };
            commands.PauseReceived += (_, e) => { e.Handled = true; Post(Pause); };
            var item = new MediaPlaybackItem(source);
            var props = item.GetDisplayProperties();
            props.Type = MediaPlaybackType.Music;
            props.MusicProperties.Title = track.Title;
            props.MusicProperties.Artist = track.Artist;
            props.MusicProperties.AlbumTitle = track.Album;
            if (File.Exists(track.Cover)) props.Thumbnail = RandomAccessStreamReference.CreateFromUri(new Uri(track.Cover));
            item.ApplyDisplayProperties(props);
            m.Source = item;
        }
        catch (Exception ex) { if (gen == epoch) Fail(ex); }
    }

    public void Dispose()
    {
        captionLoad?.Cancel();
        captionLoad?.Dispose();
        Release();
        meter.Dispose();
    }
}
