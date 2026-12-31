// SPDX-License-Identifier: GPL-3.0-only
using System.Globalization;
using Microsoft.Graphics.Canvas.Text;

namespace LyricsAdapter.WinUI.Rendering;

// Resolve the Focus Mode font stack once. Changing the weight must not
// switch an entire mixed-language line to a different typeface.
internal static class LyricFonts
{
    // At the default 40 px, surrounding lines, backing vocals and the main
    // translation read as 36, 28 and 22 px respectively.
    public const float InactiveScale = .90f;
    public const float BackingScale = .70f;
    public const float TranslationScale = .55f;

    public static readonly string Primary;
    private static readonly string? han;

    static LyricFonts()
    {
        var installed = new HashSet<string>(CanvasTextFormat.GetSystemFontFamilies(), StringComparer.OrdinalIgnoreCase);
        string? First(params string[] names) => names.FirstOrDefault(installed.Contains);
        Primary = First("SF Pro Display", "Segoe UI Variable Display", "Segoe UI Variable",
            "SF Pro Text", "Helvetica Neue") ?? "Segoe UI";
        han = First("PingFang SC", "Noto Sans SC", "Noto Sans CJK SC", "Hiragino Sans GB",
            "Microsoft YaHei UI", "Microsoft YaHei");
    }

    public static void ApplyFallback(CanvasTextLayout layout, string text)
    {
        if (han == null) return;
        // Leave Japanese and Korean to DirectWrite's locale-aware fallback.
        // Apply each Han run before measuring, without splitting a grapheme
        // or changing the UTF-16 offsets used by the word sweep.
        foreach (char c in text)
            if (c is >= '\u3040' and <= '\u30ff' or >= '\uac00' and <= '\ud7af') return;

        int start = -1;
        for (int i = 0; i < text.Length; i += StringInfo.GetNextTextElementLength(text, i))
        {
            if (text[i] is >= '\u3000' and <= '\u303f' or >= '\u3400' and <= '\u9fff'
                or >= '\uf900' and <= '\ufaff' or >= '\uff01' and <= '\uff60')
            {
                if (start < 0) start = i;
            }
            else if (start >= 0)
            {
                layout.SetFontFamily(start, i - start, han);
                start = -1;
            }
        }
        if (start >= 0) layout.SetFontFamily(start, text.Length - start, han);
    }
}
