// SPDX-License-Identifier: GPL-3.0-only
using Microsoft.Graphics.Canvas;
using Microsoft.Graphics.Canvas.Geometry;
using Microsoft.Graphics.Canvas.Svg;
using System.Numerics;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Windows.Foundation;
using Windows.UI;

namespace LyricsAdapter.WinUI.Rendering;

// Code points from assets/material-symbols-rounded.woff2. Explicit code points
// also work in FontIcon (which does not shape CSS-style ligature names).
internal static class Symbols
{
    public const string Family = "ms-appx:///Assets/MaterialSymbolsRounded.ttf#Material Symbols Rounded";
    public const string ExpandMore = "\uE5CF", Close = "\uE5CD", Search = "\uEF7A", Settings = "\uE8B8";
    public const string Play = "\uE037", Pause = "\uE034", Previous = "\uE045", Next = "\uE044";
    public const string Rewind = "\uE020", Forward = "\uE01F";
    public const string VolumeUp = "\uE050", VolumeDown = "\uE04D", Muted = "\uE04F";
    public const string Shuffle = "\uE043", Repeat = "\uE040", RepeatOne = "\uE041";
    public const string Music = "\uE405", Album = "\uE019", Artist = "\uE01A", Cloud = "\uF15C";
    public const string Online = "\uE64C", Playlist = "\uE03D", Add = "\uE145", Folder = "\uE2C8", Upload = "\uE9FC";
    public const string Locate = "\uE55C", Cards = "\uE991", List = "\uE896", Light = "\uE518", Dark = "\uE51C";
    public const string Working = "\uE9D0", Bolt = "\uEA0B", Arrow = "\uE5CC", Check = "\uE5CA";
    public const string Tune = "\uE429", Plugin = "\uE87B", Science = "\uEA4B", Keyboard = "\uE312";
    public const string Drive = "\uF80E", History = "\uE889", Visibility = "\uE8F4", Hidden = "\uE8F5";
    public const string Import = "\uE02E", AddFolder = "\uE2CC", Select = "\uE6B1", Lyrics = "\uEC0B";
    public const string Fullscreen = "\uE5D0", Language = "\uE8E2", Info = "\uE88E", Download = "\uE2C0";
    public const string Rotate = "\uE1C1";
    public const string Wall = "\uE660", ViewList = "\uE8EF", Sync = "\uE627", Reset = "\uF053";

    public const string Login = "\uEA77", Logout = "\uE9BA", Up = "\uE5D8", Refresh = "\uE5D5";
    public const string ExpandLess = "\uE5CE", Backspace = "\uE14A", Directory = "\uE2C7";

    public static FontIcon Icon(string glyph, double size) => new()
    {
        FontFamily = new FontFamily(Family),
        Glyph = glyph,
        FontSize = size,
        IsTextScaleFactorEnabled = false
    };

}

internal sealed class SymbolOutlines(CanvasDevice device) : IDisposable
{
    private readonly CanvasSvgDocument font = CanvasSvgDocument.LoadFromXml(device,
        File.ReadAllText(Artwork.Asset("MaterialSymbolsRounded.svg")));
    private readonly Dictionary<string, CanvasGeometry> shapes = [];

    public void Draw(CanvasDrawingSession ds, string glyph, Rect area, float size, Color color)
    {
        if (!shapes.TryGetValue(glyph, out var path))
        {
            using var element = font.FindElementById($"g{(int)glyph[0]:X4}");
            using var attribute = (CanvasSvgPathAttribute)element.GetAttribute("d");
            shapes[glyph] = path = attribute.CreatePathGeometry(CanvasFilledRegionDetermination.Winding);
        }
        var before = ds.Transform;
        ds.Transform = Matrix3x2.CreateScale(size / 960) * Matrix3x2.CreateTranslation(area.MidX(), area.MidY()) * before;
        ds.FillGeometry(path, color);
        ds.Transform = before;
    }
    public void Dispose()
    {
        foreach (var shape in shapes.Values) shape.Dispose();
        font.Dispose();
    }
}
