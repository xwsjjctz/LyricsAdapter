// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using Microsoft.UI.Dispatching;
using System.Diagnostics;
using Windows.Media;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage;
using Windows.Storage.Streams;

namespace LyricsAdapter.WinUI.Playback;

internal sealed class Player(Library library, DispatcherQueue ui) : IDisposable
{
    private MediaPlayer? media;
    private Action? disconnect;
    private MediaSource? source;
    private IRandomAccessStream? stream;
    private CancellationTokenSource? loading, captionLoad;
    private bool ready, intent;
    private long pendingSince;
    private double length;
    private int epoch;
    private readonly AudioLevel meter = new();
    private double sessionRate;
    public double Rate => Playing ? sessionRate : 0;
    public float Level(float dt) => meter.Read(Playing, dt);
    public bool Playing => intent && ready;
    public bool Pending => intent && !ready;
    // A tap during opening still means pause. Reserve the spinner for a
    // noticeable wait, without delaying media preparation or playback.
    public bool ShowLoading => Pending && Stopwatch.GetElapsedTime(pendingSince).TotalMilliseconds >= 400;
    public event Action? Changed;
    public event Action<string>? Error;
    public Func<Song, CancellationToken, Task<(IRandomAccessStream Stream, string Mime, Task<M4AMetadata?>? Metadata)>>? OpenRemote { get; set; }
    public event Action? MetadataChanged;
    private Captions embedded = Captions.Empty;
    public Func<Song, CancellationToken, Task<Captions>>? RemoteLyrics { get; set; }
    public Captions Captions { get; private set; } = Captions.Empty;
    public bool CaptionsLoading { get; private set; }
    public int SeekGeneration { get; private set; }
    // A deferred Play All must yield to a newer selection or transport action.
    public int TransportRevision { get; private set; }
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
        var state = session.PlaybackState;
        sessionRate = state == MediaPlaybackState.Playing ? Math.Max(0, session.PlaybackRate) : 0;
        if (state is MediaPlaybackState.Playing or MediaPlaybackState.Paused)
            library.Active.Position = Math.Max(0, session.Position.TotalSeconds);
    }

    public async void RefreshLyrics()
    {
        captionLoad?.Cancel();
        captionLoad?.Dispose();
        captionLoad = new();
        var ct = captionLoad.Token;
        Captions = Captions.Empty;
        CaptionsLoading = library.Current != null;
        Changed?.Invoke();
        if (library.Current is not { } song) return;
        try
        {
            var result = song.Source != Origin.Local && RemoteLyrics != null && song.CaptionFile == null
                ? await RemoteLyrics(song, ct)
                : await Task.Run(() => Lyrics.Load(song, library.Options.AutoMatchLyrics), ct);
            if (ct.IsCancellationRequested) return;
            Captions = Preferred(result);
            SeekGeneration++;
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { Paths.Log("captions", ex); }
        finally
        {
            // A cancelled request must never finish the next track's load.
            if (!ct.IsCancellationRequested)
            {
                if (Captions.Lines.Length == 0) Captions = Preferred(Captions);
                CaptionsLoading = false;
                Changed?.Invoke();
            }
        }
    }

    private Captions Preferred(Captions external)
    {
        if (library.Current?.CaptionFile != null || embedded.Lines.Length == 0) return external;
        if (external.Lines.Length == 0 || (external.Lines[0].Estimated && !embedded.Lines[0].Estimated) ||
            (!external.Lines.Any(l => l.Words.Length > 0) && embedded.Lines.Any(l => l.Words.Length > 0)))
            return embedded;
        return external;
    }

    private async Task InspectRemote(Task<M4AMetadata?> probe, CancellationToken ct)
    {
        try
        {
            if (await probe is not { } result || ct.IsCancellationRequested || library.Current is not { } current) return;
            string? cover = current.Cover;
            if (cover == null && current.Remote?.Art == null && result.Cover is { } image)
            {
                try { cover = await Task.Run(() => Metadata.Artwork(image), ct); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
                { Paths.Log("remote artwork", ex); }
            }
            if (ct.IsCancellationRequested || library.Current is not { } song) return;
            var fields = result.Audio.Tags;
            bool cloud = song.Source is Origin.WebDav or Origin.Drive;
            library.Update(song with
            {
                Audio = result.Audio, Cover = song.Cover ?? cover,
                Title = cloud || song.Title.Length == 0 ? fields.GetValueOrDefault("TITLE", song.Title) : song.Title,
                Artist = song.Artist.Length == 0 ? fields.GetValueOrDefault("ARTIST", fields.GetValueOrDefault("ALBUMARTIST", "")) : song.Artist,
                Album = song.Album.Length == 0 ? fields.GetValueOrDefault("ALBUM", "") : song.Album
            });
            embedded = result.Captions;
            var best = Preferred(Captions);
            if (!ReferenceEquals(best, Captions)) { Captions = best; SeekGeneration++; }
            MetadataChanged?.Invoke();
            Changed?.Invoke();
            if (media?.Source is MediaPlaybackItem item && library.Current is { } updated) SetDisplay(item, updated);
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { if (!ct.IsCancellationRequested) Paths.Log("remote M4A", ex); }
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
        TransportRevision++;
        intent = false;
        if (ready) { media?.Pause(); Tick(); }
        Changed?.Invoke();
    }
    public void Resume()
    {
        if (library.Current == null) return;
        TransportRevision++;
        if (!intent && !ready) pendingSince = Stopwatch.GetTimestamp();
        intent = true;
        if (ready) media!.Play();
        else if (loading == null) Prepare();
        Changed?.Invoke();
    }
    public void Play(Shelf shelf, Song song, IEnumerable<Song>? queue = null, bool autoplay = true)
    {
        Tick();
        Release(autoplay && ready && library.Current?.Source == Origin.Local && song.Source == Origin.Local);
        library.Select(shelf, song, queue);
        // A provider may resolve a different encoding for the same track ID.
        if (song.Source != Origin.Local && song.Audio != null) library.Update(song with { Audio = null });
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
        TransportRevision++;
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
    private void Release(bool reuse = false)
    {
        embedded = Captions.Empty;
        TransportRevision++;
        epoch++;
        loading?.Cancel();
        loading?.Dispose();
        loading = null;
        ready = intent = false;
        sessionRate = 0;
        length = 0;
        if (media != null)
        {
            disconnect?.Invoke();
            disconnect = null;
            media.Pause();
            media.Source = null;
            if (!reuse)
            {
                media.Dispose();
                media = null;
            }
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

    // Reuse only a fully opened local session. In-flight and network sources
    // keep their own player. Invalidate queued callbacks before detaching.
    private async void Prepare(bool useStorageFile = false)
    {
        if (library.Current is not { } track) return;
        var gen = ++epoch;
        bool direct = false;
        loading = new();
        var ct = loading.Token;
        void Post(Action action) => ui.TryEnqueue(() => { if (gen == epoch) action(); });
        void OpenFailed(Exception? error)
        {
            if (!direct || ready) { Fail(error); return; }
            // Some decoders require an actual StorageFile. Retry once without
            // changing the selection, pending seek or a pause during loading.
            bool play = intent;
            Release();
            intent = play;
            Prepare(useStorageFile: true);
        }
        try
        {
            if (track.Source == Origin.Local)
            {
                // Bypass shell file activation only for a lossless drive path.
                // Leave UNC, device paths and unusual names on the old route.
                string path = track.FilePath;
                if (!useStorageFile && path is [_, ':', ..] && Path.IsPathFullyQualified(path) &&
                    Uri.TryCreate(path, UriKind.Absolute, out var fileUri) && fileUri.IsFile &&
                    string.Equals(fileUri.LocalPath, path, StringComparison.Ordinal))
                {
                    direct = true;
                    source = MediaSource.CreateFromUri(fileUri);
                }
                else
                {
                    var file = await StorageFile.GetFileFromPathAsync(path);
                    if (ct.IsCancellationRequested) return;
                    source = MediaSource.CreateFromStorageFile(file);
                }
            }
            else
            {
                if (OpenRemote == null) throw new InvalidOperationException();
                var result = await OpenRemote(track, ct);
                if (result.Metadata != null) _ = InspectRemote(result.Metadata, ct);
                if (ct.IsCancellationRequested) { result.Stream.Dispose(); return; }
                stream = result.Stream;
                source = MediaSource.CreateFromStream(stream, result.Mime);
            }
            var m = media ??= new MediaPlayer { AutoPlay = false, AudioCategory = MediaPlayerAudioCategory.Media };
            m.Volume = library.Options.Gain;
            void Opened(MediaPlayer sender, object args) => Post(() =>
            {
                if (ready) return;
                ready = true;
                length = m.PlaybackSession.NaturalDuration.TotalSeconds;
                if (track.Source != Origin.Local && length > 0 && library.Current is { } current)
                    library.Update(current with { Duration = length });
                if (Position > 0 && m.PlaybackSession.CanSeek)
                    m.PlaybackSession.Position = TimeSpan.FromSeconds(Math.Min(Position, Duration > 0 ? Duration : Position));
                if (intent) m.Play();
                Changed?.Invoke();
            });
            void Failed(MediaPlayer sender, MediaPlayerFailedEventArgs e)
            {
                var error = e.ExtendedErrorCode;
                Post(() => OpenFailed(error));
            }
            void Ended(MediaPlayer sender, object args) => Post(() => { if (ready) Step(1, true); });
            m.MediaOpened += Opened;
            m.MediaFailed += Failed;
            m.MediaEnded += Ended;
            var commands = m.CommandManager;
            commands.NextBehavior.EnablingRule = MediaCommandEnablingRule.Always;
            commands.PreviousBehavior.EnablingRule = MediaCommandEnablingRule.Always;
            void Next(MediaPlaybackCommandManager sender, MediaPlaybackCommandManagerNextReceivedEventArgs e) { e.Handled = true; Post(() => Step(1)); }
            void Previous(MediaPlaybackCommandManager sender, MediaPlaybackCommandManagerPreviousReceivedEventArgs e) { e.Handled = true; Post(() => Step(-1)); }
            void Start(MediaPlaybackCommandManager sender, MediaPlaybackCommandManagerPlayReceivedEventArgs e) { e.Handled = true; Post(Resume); }
            void Stop(MediaPlaybackCommandManager sender, MediaPlaybackCommandManagerPauseReceivedEventArgs e) { e.Handled = true; Post(Pause); }
            commands.NextReceived += Next;
            commands.PreviousReceived += Previous;
            commands.PlayReceived += Start;
            commands.PauseReceived += Stop;
            disconnect = () =>
            {
                m.MediaOpened -= Opened;
                m.MediaFailed -= Failed;
                m.MediaEnded -= Ended;
                commands.NextReceived -= Next;
                commands.PreviousReceived -= Previous;
                commands.PlayReceived -= Start;
                commands.PauseReceived -= Stop;
            };
            var item = new MediaPlaybackItem(source);
            SetDisplay(item, library.Current ?? track);
            m.Source = item;
        }
        catch (Exception ex) { if (gen == epoch) OpenFailed(ex); }
    }

    private static void SetDisplay(MediaPlaybackItem item, Song track)
    {
        var props = item.GetDisplayProperties();
        props.Type = MediaPlaybackType.Music;
        props.MusicProperties.Title = track.Title;
        props.MusicProperties.Artist = track.Artist;
        props.MusicProperties.AlbumTitle = track.Album;
        if (File.Exists(track.Cover)) props.Thumbnail = RandomAccessStreamReference.CreateFromUri(new Uri(track.Cover));
        item.ApplyDisplayProperties(props);
    }

    public void Dispose()
    {
        captionLoad?.Cancel();
        captionLoad?.Dispose();
        Release();
        meter.Dispose();
    }
}
