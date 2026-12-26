// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    // Discovery belongs to the signed-in source, not to a particular settings
    // panel. Switching shelves only cancels the in-flight song page sequence.
    private readonly Dictionary<string, CancellationTokenSource> discovery = [];
    private CancellationTokenSource? loadingShelf;
    private Shelf? pendingShelf;
    private Task shelfTask = Task.CompletedTask;
    private Action? catalogChanged;

    private bool CurrentAccount(Song song) => song.Source != Origin.Online || pluginManager?.IsCurrent(song.Remote) == true;

    private void DiscoverPlaylists()
    {
        if (preview || closed || !PluginManager.Available) return;
        try
        {
            foreach (var plugin in Manager.Installed)
                if (plugin.Enabled && plugin.SupportsPlaylists) RefreshProvider(plugin.Id);
        }
        catch (Exception ex) { Paths.Log("playlist discovery", ex); Notify(Explain(ex)); }
    }

    private void CatalogChanged()
    {
        if (cycleShelf != null)
        {
            if (!lib.VisibleShelves.Contains(cycleShelf)) ClosePanel();
            else Cycle(0);
        }
        catalogChanged?.Invoke();
        Invalidate();
    }

    private async void RefreshProvider(string id, bool reset = false)
    {
        if (preview || closed) return;
        if (discovery.Remove(id, out var previous)) previous.Cancel();
        using var request = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        discovery[id] = request;
        var token = request.Token;
        string source = id;
        void ResetAccount()
        {
            if (pendingShelf?.ProviderId == id) CancelShelfLoad();
            if (lib.ForgetProvider(id)) player.Reconcile();
            Refresh();
            CatalogChanged();
        }
        void Publish(OnlineList[]? lists)
        {
            if (token.IsCancellationRequested) return;
            discovery.Remove(id);
            var viewed = lib.View;
            lib.ReplaceProvider(id, source, lists);
            if (viewed != lib.View)
            {
                CancelShelfLoad();
                Refresh();
            }
            else if (lists != null && lib.View.ProviderId == id && !lib.View.Loading)
                shelfTask = LoadShelf(lib.View);
            CatalogChanged();
        }
        try
        {
            if (reset) ResetAccount();
            if (!PluginManager.Available) return;
            var plugin = Manager.Installed.FirstOrDefault(p => p.Id == id);
            if (plugin == null || !Manager.CanLoadPlaylists(plugin))
            {
                if (!reset && lib.Collections.Any(s => s.ProviderId == id)) ResetAccount();
                return;
            }
            source = plugin.Name;
            var lists = await Providers.Playlists(id, token);
            Publish(lists);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (token.IsCancellationRequested) return;
            Paths.Log("playlist catalog", ex);
            Publish(null);
            Notify(source + " · " + Tr("歌单加载失败，点击重试", "Could not load playlists. Select the source to retry."));
        }
        finally
        {
            if (discovery.GetValueOrDefault(id) == request) discovery.Remove(id);
        }
    }

    private void CancelShelfLoad()
    {
        shelfTask = Task.CompletedTask;
        if (pendingShelf != null) pendingShelf.Loading = false;
        pendingShelf = null;
        loadingShelf?.Cancel();
        loadingShelf = null;
    }

    private void RefreshShelf(Shelf shelf)
    {
        if (preview || closed || !shelf.ReadOnly) return;
        if (shelf.IsCatalogError) { RefreshProvider(shelf.ProviderId!); return; }
        if (shelf != lib.View) Browse(shelf);
        if (!shelf.Loading) shelfTask = LoadShelf(shelf);
    }

    private async void PlayShelf(Shelf shelf)
    {
        Browse(shelf);
        Task request = shelfTask;
        int revision = player.TransportRevision;
        if (shelf.Loading) await request;
        if (!closed && lib.View == shelf && shelfTask == request && revision == player.TransportRevision && !shelf.Failed)
            PlayAll(false);
    }

    private async Task LoadShelf(Shelf shelf)
    {
        if (preview || closed || shelf != lib.View || !shelf.ReadOnly || shelf.IsCatalogError) return;
        CancelShelfLoad();
        using var request = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        loadingShelf = request;
        pendingShelf = shelf;
        var token = request.Token;
        shelf.Loading = true;
        shelf.Failed = false;
        Invalidate();
        try
        {
            if (shelf.ProviderId is { } id && shelf.Playlist is { } list)
            {
                var songs = await Providers.PlaylistSongs(id, list, token);
                if (token.IsCancellationRequested || shelf != lib.View) return;
                lib.ReplaceRemote(shelf, songs);
            }
            else if (shelf == lib.GoogleDrive && drive is { } google)
            {
                string folder = google.Account.FolderId;
                var songs = await google.Scan(folder, null, token);
                if (token.IsCancellationRequested || shelf != lib.View || drive != google || folder != google.Account.FolderId) return;
                ApplyCloud(shelf, songs, google.Request);
            }
            else if (shelf == lib.WebDav && davAccount is { } account)
            {
                var client = new WebDav(account);
                var songs = await client.Scan(null, token);
                if (token.IsCancellationRequested || shelf != lib.View || davAccount != account) return;
                ApplyCloud(shelf, songs, (key, _) => client.Request(key));
            }
            else throw new UnauthorizedAccessException();
            Refresh();
            CatalogChanged();
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (Exception ex)
        {
            if (token.IsCancellationRequested || shelf != lib.View) return;
            shelf.Failed = true;
            Paths.Log("refresh shelf", ex);
            Notify(Explain(ex));
        }
        finally
        {
            if (loadingShelf == request)
            {
                loadingShelf = null;
                pendingShelf = null;
                shelf.Loading = false;
                Invalidate();
            }
        }
    }
}
