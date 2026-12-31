// SPDX-License-Identifier: GPL-3.0-only
using LyricsAdapter.Core;
using LyricsAdapter.WinUI.Rendering;
using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.System;
using Windows.UI.Core;
using Windows.Storage.Pickers;
using WinRT.Interop;
using static System.Math;

namespace LyricsAdapter.WinUI;

internal sealed partial class MainWindow
{
    private double volumeUntil;
    private enum Drag { None, Seek, Volume, Item, Thumb, Scroll, Locate }
    private Drag drag;
    private Point start, last;
    private int initial = -1;
    private string? pressedTrack;
    private bool moved;
    private readonly SemaphoreSlim importGate = new(1, 1);
    private bool onSpeaker;
    private void ShowVolume()
    {
        if (scene == null || Focusing || PanelOpen || Layout.Width < 680) return;
        scene.RevealVolume(Now);
        volumeUntil = Now + .5;
        Request(RenderDirty.Transport);
    }
    private static bool Down(VirtualKey key) => (InputKeyboardSource.GetKeyStateForCurrentThread(key) & CoreVirtualKeyStates.Down) != 0;
    private void InstallInput()
    {
        root.AllowDrop = true;
        root.DragOver += (_, e) =>
        {
            if (!e.DataView.Contains(StandardDataFormats.StorageItems)) return;
            e.AcceptedOperation = DataPackageOperation.Copy;
            dragFiles = true; Invalidate();
        };
        root.DragLeave += (_, _) => { dragFiles = false; Invalidate(); };
        root.Drop += async (_, e) =>
        {
            dragFiles = false; Invalidate();
            if (e.DataView.Contains(StandardDataFormats.StorageItems))
            {
                try { ImportPaths((await e.DataView.GetStorageItemsAsync()).Select(i => i.Path).ToArray()); }
                catch (Exception ex) { Paths.Log("drop", ex); Notify(Tr("无法导入文件", "Import failed")); }
            }
        };
        root.AddHandler(UIElement.PreviewKeyDownEvent, new KeyEventHandler(KeyDown), true);
        root.AddHandler(UIElement.KeyUpEvent, new KeyEventHandler(KeyUp), true);
        canvas.PointerWheelChanged += Wheel;
        canvas.PointerPressed += Pressed;
        canvas.PointerMoved += Moved;
        shade.AddHandler(UIElement.PointerMovedEvent, new PointerEventHandler((_, e) =>
        {
            panelPointer = e.GetCurrentPoint(shade).Position;
            if (scene == null || scene.Reduced || scene.Opaque) return;
            var p = e.GetCurrentPoint(canvas).Position;
            if (Abs(scene.PanelPointer.X - p.X) + Abs(scene.PanelPointer.Y - p.Y) < 3) return;
            scene.PanelPointer = p;
            Request(RenderDirty.Overlay);
        }), true);
        canvas.PointerReleased += Released;
        canvas.PointerCanceled += (_, _) => CancelDrag();
        canvas.PointerCaptureLost += (_, _) => CancelDrag();
        canvas.PointerExited += (_, _) =>
        {
            if (scene != null) scene.Pointer = new(-100, -100);
            Hold(false);
            Request(RenderDirty.Pointer);
        };
        canvas.RightTapped += (_, e) =>
        {
            if (scene == null) return;
            if (Focusing) { Palette(false); return; }
            var pt = e.GetPosition(canvas);
            if (scene.LocateHit(pt)) return;
            int i = scene.SongAt(pt);
            if (i >= 0) ContextMenu(scene.Visible[i], pt);
            else if (scene.ShelfAt(pt) is { } shelf) ShelfMenu(shelf, pt);
            else Palette(false);
        };
    }

    private void Wheel(object sender, PointerRoutedEventArgs e)
    {
        if (scene == null || PanelOpen) return;
        var pointer = e.GetCurrentPoint(canvas);
        double amount = -pointer.Properties.MouseWheelDelta * .74;
        if (scene.VolumeHit(pointer.Position) || scene.IsBar(pointer.Position))
        {
            player.SetVolume(Pref.Volume - amount / 1800);
            if (!Focusing && Layout.Width >= 680) ShowVolume();
            else Wake();
        }
        else if (Focusing)
        {
            if (scene.InLyricShield(pointer.Position)) Wake();
            else
            {
                scene.ScrollLyrics(pointer.Position, amount, Now);
                Request(RenderDirty.Lyrics);
            }
        }
        else
        {
            scene.Scroll(amount, pointer.Position.X < Layout.Sidebar);
            Request(RenderDirty.Library);
        }
        e.Handled = true;
    }
    private void Pressed(object sender, PointerRoutedEventArgs e)
    {
        if (scene == null || !scene.Ready || PanelOpen || drag != Drag.None) return;
        var pointer = e.GetCurrentPoint(canvas);
        if (!pointer.Properties.IsLeftButtonPressed) return;
        if (scene.VolumePopup && !scene.VolumeRect.Contains(pointer.Position)) { scene.HideVolume(); Request(RenderDirty.Transport); }
        FocusCanvas();
        moved = false;
        last = start = pointer.Position;
        pressedTrack = lib.Current?.Id;
        initial = scene.SongAt(start);
        if (scene.VolumeHit(start)) drag = Drag.Volume;
        else if (scene.VolumePopup && scene.VolumeRect.Contains(start)) { e.Handled = true; return; }
        else if (scene.SeekHit(start)) drag = Drag.Seek;
        else if (scene.InLyricShield(start)) { Wake(); e.Handled = true; return; }
        else if (!Focusing && scene.LocateHit(start)) drag = Drag.Locate;
        else if (!Focusing && scene.Thumb.Width > 0 && scene.Thumb.Contains(start)) drag = Drag.Thumb;
        else if (e.Pointer.PointerDeviceType == PointerDeviceType.Touch) drag = Drag.Scroll;
        else drag = Drag.Item;
        canvas.CapturePointer(e.Pointer);
        scene.DraggingThumb = drag == Drag.Thumb;
        scene.Dragging = drag is Drag.Seek or Drag.Volume;
        if (drag is Drag.Seek or Drag.Volume)
        {
            scene.BeginSlider(drag == Drag.Volume, Now);
            UpdateDrag(start);
        }
        e.Handled = true;
    }
    private void Moved(object sender, PointerRoutedEventArgs e)
    {
        if (scene == null || PanelOpen) return;
        var p = e.GetCurrentPoint(canvas).Position;
        scene.Pointer = p;
        if (Focusing && e.Pointer.PointerDeviceType != PointerDeviceType.Touch)
        {
            Hold(Layout.Footer.Contains(p));
            if (!Layout.Portrait || scene.InLyricShield(p)) Wake();
        }
        if (scene.VolumePopup && scene.VolumeRect.Inset(-6).Contains(p)) volumeUntil = Now + .5;
        if (drag != Drag.None) UpdateDrag(p);
        Request(RenderDirty.Pointer);
    }
    private void UpdateDrag(Point p)
    {
        if (scene == null) return;
        moved |= Abs(p.X - start.X) + Abs(p.Y - start.Y) > 5;
        switch (drag)
        {
            case Drag.Seek: scene.PreviewSeek(p); break;
            case Drag.Volume: player.SetVolume(scene.VolumeAt(p)); break;
            case Drag.Thumb: scene.ScrollThumb(p.Y - last.Y); break;
            case Drag.Scroll when moved:
                if (Focusing) scene.ScrollLyrics(start, last.Y - p.Y, Now); else scene.Scroll(last.Y - p.Y);
                break;
            case Drag.Item when moved && !Focusing && initial >= 0 && lib.View == lib.Local:
                scene.DropIndex = scene.SongAt(p); break;
        }
        last = p;
        Request(drag is Drag.Seek or Drag.Volume ? RenderDirty.Transport : Focusing ? RenderDirty.Lyrics : RenderDirty.Library);
    }
    private void CancelDrag()
    {
        if (drag == Drag.None) return;
        bool slider = drag is Drag.Volume or Drag.Seek;
        drag = Drag.None;
        if (scene == null) return;
        if (scene.EditingVolume) volumeUntil = Now + .5;
        if (slider)
        {
            scene.EndSlider(Now);
            if (Focusing) Wake();
        }
        scene.Dragging = scene.DraggingThumb = false; scene.DropIndex = -1;
        Request(slider ? RenderDirty.Transport : Focusing ? RenderDirty.Lyrics : RenderDirty.Library);
    }
    private void Released(object sender, PointerRoutedEventArgs e)
    {
        if (scene == null || drag == Drag.None) return;
        var action = drag;
        var drop = scene.DropIndex;
        double? seek = scene.Preview;
        CancelDrag();
        canvas.ReleasePointerCapture(e.Pointer);
        if ((Focusing || action == Drag.Seek) && pressedTrack != lib.Current?.Id) return;
        if (action == Drag.Locate)
        {
            if (pressedTrack == lib.Current?.Id && scene.CanLocate(e.GetCurrentPoint(canvas).Position)) Locate();
        }
        else if (action == Drag.Seek && seek != null) player.Seek(seek.Value);
        else if (action == Drag.Item && moved && drop >= 0 && initial >= 0 && lib.View.Songs.Count == scene.Visible.Count)
        {
            lib.Move(lib.View, initial, drop); Refresh();
        }
        else if (!moved && action is Drag.Scroll or Drag.Item) Click(start);
    }
    private void Click(Point p)
    {
        if (scene == null) return;
        if (scene.Selecting && !Focusing && scene.SelectArea.Contains(p))
        {
            switch ((int)(Rendering.Scene.FractionAt(p, scene.SelectArea) * 4))
            {
                case 1: scene.Selection.UnionWith(scene.Visible.Select(s => s.Id)); break;
                case 2 when !lib.View.ReadOnly && scene.Selection.Count > 0: Remove(scene.Selection); break;
                case 3: scene.FinishSelection(); break;
            }
            return;
        }
        if (scene.OnArt(p)) { ToggleFocus(); return; }
        if (scene.IsBar(p)) return;
        if (Focusing)
        {
            if (scene.LyricAt(p, Now) is { } ms)
            {
                player.Seek((ms - (lib.Current?.AdvanceMs ?? 0)) / 1000d, true);
                scene.AnimateLyricSeek();
            }
            else Wake();
            return;
        }
        if (scene.ShelfAt(p) is { } shelf) { Browse(shelf); return; }
        if (scene.LocateHit(p)) return;
        if (scene.ImportArea.Contains(p))
        {
            if (lib.View.Search != "") { lib.View.Search = ""; Refresh(); }
            else if (lib.View == lib.Local) Import(false);
            else if (lib.View.ReadOnly) RefreshShelf(lib.View);
            else if (lib.View == lib.Online) Online("");
            else Palette(false);
            return;
        }
        if (Pref.List && scene.HeadingArea.Contains(p)) { ShelfPicker(p); return; }
        if (Pref.List && p.Y < scene.ListClipTop && p.X > Layout.Sidebar) { Palette(false); return; }
        int i = scene.SongAt(p);
        if (i < 0) return;
        var s = scene.Visible[i];
        if (!lib.View.ReadOnly && (scene.Selecting || Down(VirtualKey.Control)))
        {
            if (!scene.Selection.Add(s.Id)) scene.Selection.Remove(s.Id);
        }
        else
        {
            if (!Pref.List) scene.ClickedPoster = i;
            player.Play(lib.View, s, scene.Visible);
        }
    }

    private async void Import(bool folder)
    {
        ClosePanel();
        try
        {
            if (folder)
            {
                var pick = new FolderPicker(); pick.FileTypeFilter.Add("*");
                InitializeWithWindow.Initialize(pick, hwnd);
                if (await pick.PickSingleFolderAsync() is { } dir) ImportPaths([dir.Path]);
            }
            else
            {
                var pick = new FileOpenPicker();
                foreach (string ext in Metadata.ImportExtensions) pick.FileTypeFilter.Add(ext);
                InitializeWithWindow.Initialize(pick, hwnd);
                var files = await pick.PickMultipleFilesAsync();
                if (files.Count > 0) ImportPaths(files.Select(f => f.Path).ToArray());
            }
        }
        catch (Exception ex) { Paths.Log("file picker", ex); Notify(Tr("无法打开选择器", "File picker unavailable")); }
    }
    private async void RepairMetadata()
    {
        var stop = lifetime.Token;
        foreach (var song in lib.Local.Songs.Where(Metadata.NeedsRepair).ToArray())
        {
            if (stop.IsCancellationRequested) return;
            try
            {
                var next = await Task.Run(() => Metadata.Read(song.FilePath, song), stop);
                if (stop.IsCancellationRequested || next == song || !lib.Local.Songs.Contains(song)) continue;
                lib.Update(next);
                Refresh(false);
                if (next.Id == lib.Current?.Id) player.RefreshLyrics();
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex) { Paths.Log("metadata", ex); }
        }
    }
    private async void ImportPaths(string[] paths)
    {
        var stop = lifetime.Token;
        // A completed download can arrive during a folder scan. Serialize
        // imports so each sees the updated list of known paths.
        try { await importGate.WaitAsync(stop); }
        catch (OperationCanceledException) { return; }
        try
        {
            string[] known = lib.Local.Songs.Select(t => t.FilePath).ToArray();
            Notify(Tr("正在读取音乐…", "Reading files…"));
            var found = await Task.Run(() => Metadata.Scan(paths, known, stop), stop);
            if (stop.IsCancellationRequested) return;
            if (found.Count > 0)
            {
                lib.Local.Songs.AddRange(found);
                lib.DirtyTracks = true;
                if (lib.Current == null) { lib.Select(lib.Local, found[0]); player.RefreshLyrics(); }
                lib.Local.Search = lib.Local.Group = lib.Local.Category = "";
                Browse(lib.Local);
                Save();
            }
            Notify(found.Count > 0 ? Tr($"已导入 {found.Count} 首", $"Imported {found.Count} tracks") :
                Tr("没有新增曲目，请选择未导入的 MP3、FLAC 或 M4A 文件", "No new tracks. Choose MP3, FLAC or M4A files not already in your library."));
        }
        catch (OperationCanceledException) { }
        catch (Exception ex) { Paths.Log("import", ex); Notify(Tr("导入失败", "Import failed")); }
        finally { importGate.Release(); }
    }
    private void Remove(HashSet<string> ids)
    {
        if (lib.View.ReadOnly) return;
        if (lib.Remove(lib.View, ids)) player.Reconcile();
        Refresh(); Save();
    }
}
