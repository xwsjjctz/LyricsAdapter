#include "Host.h"

#include <dwrite_3.h>
#include <dwmapi.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <iterator>
#include <memory>
#define UCHAR_TYPE wchar_t
#include <icu.h>
#include <system_error>
#include <vector>

namespace taskbar {
namespace {

constexpr float WidgetCornerRadius = 6.0f;
constexpr float ArtworkLeft = 2.0f;
constexpr float ArtworkTop = 2.0f;
constexpr float ArtworkSize = 36.0f;
constexpr float ArtworkCornerRadius = 5.0f;
constexpr float LyricsLeft = 46.0f;
constexpr float LyricsRightMargin = 8.0f;
constexpr float InnerTop = 2.0f;
constexpr float InnerVerticalMargin = 2.0f;
constexpr float RowHeight = 19.0f;
constexpr float NextLineVerticalMargin = -1.5f;
constexpr float ControlWidth = 34.0f;
constexpr float ControlHeight = 32.0f;
constexpr float ControlSlotWidth = 36.0f;
constexpr float ControlGapX = 1.0f;
constexpr float ControlCornerRadius = 5.0f;
constexpr float AnchorRatio = 2.0f / 3.0f;
constexpr float UnboundedWidth = 100000.0f;
constexpr float UnboundedHeight = 1000.0f;
constexpr D2D1_DRAW_TEXT_OPTIONS DrawTextOptions =
    D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT;

void check(HRESULT hr, const char* what = "DirectWrite/Direct2D call failed") {
    if (FAILED(hr)) {
        throw std::system_error(static_cast<int>(hr), std::system_category(), what);
    }
}

D2D1_COLOR_F argb(BYTE a, BYTE r, BYTE g, BYTE b) {
    return D2D1::ColorF(
        static_cast<float>(r) / 255.0f,
        static_cast<float>(g) / 255.0f,
        static_cast<float>(b) / 255.0f,
        static_cast<float>(a) / 255.0f);
}

D2D1_COLOR_F withOpacity(D2D1_COLOR_F color, float opacity) {
    color.a *= opacity;
    return color;
}

ComPtr<ID2D1SolidColorBrush> solidBrush(ID2D1RenderTarget* target, D2D1_COLOR_F color) {
    ComPtr<ID2D1SolidColorBrush> brush;
    check(target->CreateSolidColorBrush(color, &brush));
    return brush;
}

struct DWriteContext {
    ComPtr<IDWriteFactory> factory;
    ComPtr<IDWriteFontFallback> fallback;
    ComPtr<IDWriteTextFormat> lyricFormat;
    ComPtr<IDWriteTextFormat> autoFormat;
    ComPtr<IDWriteTextFormat> icon17Format;
    ComPtr<IDWriteTextFormat> icon16Format;
    ComPtr<IDWriteTextFormat> icon22Format;
    ComPtr<IDWriteInlineObject> ellipsis;
};

const wchar_t* pickFamily(
    IDWriteFactory* factory,
    const wchar_t* const* names,
    size_t count) {
    ComPtr<IDWriteFontCollection> collection;
    if (SUCCEEDED(factory->GetSystemFontCollection(&collection, FALSE))) {
        for (size_t i = 0; i < count; ++i) {
            UINT32 index = 0;
            BOOL exists = FALSE;
            if (SUCCEEDED(collection->FindFamilyName(names[i], &index, &exists))
                && exists) {
                return names[i];
            }
        }
    }
    return names[count - 1];
}

ComPtr<IDWriteTextFormat> makeFormat(
    IDWriteFactory* factory,
    const wchar_t* family,
    float size,
    DWRITE_FONT_WEIGHT weight,
    DWRITE_TEXT_ALIGNMENT textAlignment,
    DWRITE_PARAGRAPH_ALIGNMENT paragraphAlignment) {
    ComPtr<IDWriteTextFormat> format;
    check(factory->CreateTextFormat(
        family,
        nullptr,
        weight,
        DWRITE_FONT_STYLE_NORMAL,
        DWRITE_FONT_STRETCH_NORMAL,
        size,
        L"zh-CN",
        &format));
    check(format->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP));
    check(format->SetTextAlignment(textAlignment));
    check(format->SetParagraphAlignment(paragraphAlignment));
    return format;
}

void initDWrite(DWriteContext& ctx) {
    check(DWriteCreateFactory(
        DWRITE_FACTORY_TYPE_SHARED,
        __uuidof(IDWriteFactory),
        reinterpret_cast<IUnknown**>(ctx.factory.GetAddressOf())));

    ComPtr<IDWriteFactory2> factory2;
    if (SUCCEEDED(ctx.factory.As(&factory2))) {
        factory2->GetSystemFontFallback(&ctx.fallback);
    }

    static const wchar_t* const bodyFamilies[] = {
        L"Segoe UI Variable Text",
        L"Segoe UI",
        L"Arial",
    };
    static const wchar_t* const iconFamilies[] = {
        L"Segoe Fluent Icons",
        L"Segoe MDL2 Assets",
        L"Segoe UI Symbol",
    };
    const wchar_t* bodyFamily = pickFamily(
        ctx.factory.Get(),
        bodyFamilies,
        std::size(bodyFamilies));
    const wchar_t* iconFamily = pickFamily(
        ctx.factory.Get(),
        iconFamilies,
        std::size(iconFamilies));

    ctx.lyricFormat = makeFormat(
        ctx.factory.Get(),
        bodyFamily,
        14.0f,
        DWRITE_FONT_WEIGHT_SEMI_BOLD,
        DWRITE_TEXT_ALIGNMENT_LEADING,
        DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
    ctx.autoFormat = makeFormat(
        ctx.factory.Get(),
        bodyFamily,
        11.0f,
        DWRITE_FONT_WEIGHT_SEMI_BOLD,
        DWRITE_TEXT_ALIGNMENT_CENTER,
        DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    ctx.icon17Format = makeFormat(
        ctx.factory.Get(),
        iconFamily,
        17.0f,
        DWRITE_FONT_WEIGHT_NORMAL,
        DWRITE_TEXT_ALIGNMENT_CENTER,
        DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    ctx.icon16Format = makeFormat(
        ctx.factory.Get(),
        iconFamily,
        16.0f,
        DWRITE_FONT_WEIGHT_NORMAL,
        DWRITE_TEXT_ALIGNMENT_CENTER,
        DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    ctx.icon22Format = makeFormat(
        ctx.factory.Get(),
        iconFamily,
        22.0f,
        DWRITE_FONT_WEIGHT_NORMAL,
        DWRITE_TEXT_ALIGNMENT_CENTER,
        DWRITE_PARAGRAPH_ALIGNMENT_CENTER);

    ctx.factory->CreateEllipsisTrimmingSign(ctx.lyricFormat.Get(), &ctx.ellipsis);
}

DWriteContext& getDWrite() {
    static auto ctx = [] {
        DWriteContext data;
        initDWrite(data);
        return data;
    }();
    return ctx;
}

ComPtr<IDWriteTextLayout> createLayout(
    DWriteContext& ctx,
    IDWriteTextFormat* format,
    const wchar_t* text,
    size_t length,
    float maxWidth,
    float maxHeight,
    bool ellipsis) {
    ComPtr<IDWriteTextLayout> layout;
    check(ctx.factory->CreateTextLayout(
        text,
        static_cast<UINT32>(length),
        format,
        maxWidth,
        maxHeight,
        &layout));
    if (ctx.fallback) {
        ComPtr<IDWriteTextLayout2> layout2;
        if (SUCCEEDED(layout.As(&layout2))) {
            layout2->SetFontFallback(ctx.fallback.Get());
        }
    }
    if (ellipsis && ctx.ellipsis) {
        DWRITE_TRIMMING trimming = { DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0 };
        check(layout->SetTrimming(&trimming, ctx.ellipsis.Get()));
    }
    return layout;
}

DWRITE_TEXT_METRICS metricsOf(IDWriteTextLayout* layout) {
    DWRITE_TEXT_METRICS metrics{};
    check(layout->GetMetrics(&metrics));
    return metrics;
}

double measureWidth(
    DWriteContext& ctx,
    IDWriteTextFormat* format,
    const wchar_t* text,
    size_t length) {
    if (length == 0) return 0.0;
    auto layout = createLayout(
        ctx,
        format,
        text,
        length,
        UnboundedWidth,
        UnboundedHeight,
        false);
    return static_cast<double>(metricsOf(layout.Get()).widthIncludingTrailingWhitespace);
}

struct ClipGuard {
    ID2D1RenderTarget* target;
    bool active = false;

    ClipGuard(ID2D1RenderTarget* t, D2D1_RECT_F rect) : target(t) {
        if (rect.right > rect.left && rect.bottom > rect.top) {
            target->PushAxisAlignedClip(rect, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            active = true;
        }
    }
    ~ClipGuard() {
        if (active) target->PopAxisAlignedClip();
    }
};

struct LayerGuard {
    ID2D1RenderTarget* target;

    LayerGuard(ID2D1RenderTarget* t, ID2D1Geometry* mask, D2D1_RECT_F bounds)
        : target(t) {
        D2D1_LAYER_PARAMETERS parameters = D2D1::LayerParameters(
            bounds,
            mask,
            D2D1_ANTIALIAS_MODE_PER_PRIMITIVE,
            D2D1::IdentityMatrix(),
            1.0f,
            nullptr,
            D2D1_LAYER_OPTIONS_NONE);
        target->PushLayer(&parameters, nullptr);
    }
    ~LayerGuard() {
        target->PopLayer();
    }
};

// ---------------------------------------------------------------------------
// Text normalization and grapheme clusters
// ---------------------------------------------------------------------------

bool isWhiteSpace(wchar_t c) {
    const wchar_t u = c;
    return u == L' ' || (u >= 0x0009 && u <= 0x000D) || u == 0x0085
        || u == 0x00A0 || u == 0x1680 || (u >= 0x2000 && u <= 0x200A)
        || u == 0x2028 || u == 0x2029 || u == 0x202F || u == 0x205F
        || u == 0x3000;
}

std::wstring compactText(const std::wstring& value) {
    std::wstring result;
    result.reserve(value.size());
    bool pendingSpace = false;
    for (wchar_t c : value) {
        if (isWhiteSpace(c)) {
            if (!result.empty()) pendingSpace = true;
        } else {
            if (pendingSpace) {
                result.push_back(L' ');
                pendingSpace = false;
            }
            result.push_back(c);
        }
    }
    return result;
}

// Use the Windows ICU implementation of Unicode grapheme boundaries instead
// of splitting UTF-16 pairs, combining marks or joined emoji during karaoke.
std::vector<UINT32> graphemeStarts(const std::wstring& text) {
    UErrorCode error = U_ZERO_ERROR;
    std::unique_ptr<UBreakIterator, decltype(&ubrk_close)> it(
        ubrk_open(UBRK_CHARACTER, nullptr, text.data(), static_cast<int32_t>(text.size()), &error),
        ubrk_close);
    std::vector<UINT32> starts;
    if (U_FAILURE(error) || !it) return starts;
    for (auto end = ubrk_first(it.get()); end < static_cast<int32_t>(text.size()) && end != UBRK_DONE;
         end = ubrk_next(it.get())) {
        starts.push_back(static_cast<UINT32>(end));
    }
    return starts;
}

UINT32 prefixEndForGraphemes(
    const std::vector<UINT32>& starts,
    size_t textLength,
    int graphemeCount) {
    if (graphemeCount <= 0 || starts.empty()) return 0;
    const size_t count = static_cast<size_t>(graphemeCount);
    if (count >= starts.size()) return static_cast<UINT32>(textLength);
    return starts[count];
}

// ---------------------------------------------------------------------------
// Theme
// ---------------------------------------------------------------------------

struct Theme {
    D2D1_COLOR_F foreground{};
    D2D1_COLOR_F secondary{};
    D2D1_COLOR_F accent{};
    D2D1_COLOR_F hover{};
    D2D1_COLOR_F topHighlight{};
    D2D1_COLOR_F controlHover{};
    D2D1_COLOR_F controlPressed{};
};

bool readSystemLightTheme() {
    DWORD value = 0;
    DWORD size = sizeof(value);
    const LONG result = RegGetValueW(
        HKEY_CURRENT_USER,
        L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
        L"SystemUsesLightTheme",
        RRF_RT_REG_DWORD,
        nullptr,
        &value,
        &size);
    return result == ERROR_SUCCESS && value != 0;
}

D2D1_COLOR_F systemColor(int index) {
    const COLORREF color = GetSysColor(index);
    return argb(
        255,
        static_cast<BYTE>(color & 0xFF),
        static_cast<BYTE>((color >> 8) & 0xFF),
        static_cast<BYTE>((color >> 16) & 0xFF));
}

D2D1_COLOR_F accentColor() {
    DWORD colorization = 0;
    BOOL opaque = FALSE;
    if (FAILED(DwmGetColorizationColor(&colorization, &opaque))) {
        colorization = 0xFF60CDFF;
    }
    return argb(
        255,
        static_cast<BYTE>((colorization >> 16) & 0xFF),
        static_cast<BYTE>((colorization >> 8) & 0xFF),
        static_cast<BYTE>(colorization & 0xFF));
}

Theme readTheme() {
    Theme theme{};
    HIGHCONTRASTW highContrast{};
    highContrast.cbSize = sizeof(highContrast);
    const bool isHighContrast =
        SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(highContrast), &highContrast, 0)
        && (highContrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
    if (isHighContrast) {
        theme.foreground = systemColor(COLOR_WINDOWTEXT);
        theme.secondary = systemColor(COLOR_GRAYTEXT);
        theme.accent = systemColor(COLOR_HIGHLIGHT);
        theme.hover = argb(72, 255, 255, 255);
        theme.topHighlight = theme.accent;
        theme.controlHover = argb(48, 255, 255, 255);
        theme.controlPressed = argb(28, 255, 255, 255);
        return theme;
    }

    const bool light = readSystemLightTheme();
    theme.foreground = light ? argb(228, 28, 28, 28) : argb(255, 255, 255, 255);
    theme.secondary = light ? argb(128, 28, 28, 28) : argb(128, 255, 255, 255);
    theme.hover = light ? argb(153, 255, 255, 255) : argb(15, 255, 255, 255);
    theme.topHighlight = light ? argb(93, 255, 255, 255) : argb(23, 255, 255, 255);
    theme.controlHover = light ? argb(44, 0, 0, 0) : argb(20, 255, 255, 255);
    theme.controlPressed = light ? argb(24, 0, 0, 0) : argb(10, 255, 255, 255);
    theme.accent = accentColor();
    return theme;
}

// UI thread only. Invalidate on system changes; child windows may not
// receive every broadcast, so periodically resample during playback too.
ULONGLONG lastThemeRead = 0;
Theme currentTheme() {
    static Theme cached{};
    const ULONGLONG now = GetTickCount64();
    if (!lastThemeRead || now - lastThemeRead >= 1000) {
        cached = readTheme();
        lastThemeRead = now;
    }
    return cached;
}

// ---------------------------------------------------------------------------
// Shared geometry
// ---------------------------------------------------------------------------

constexpr std::array<Button, 4> ControlOrder = {
    Button::Previous,
    Button::Toggle,
    Button::Next,
    Button::Automatic,
};

void controlGeometry(
    float width,
    float height,
    bool manual,
    int& count,
    float& startX,
    float& top) {
    count = manual ? 4 : 3;
    const float innerHeight = std::max(0.0f, height - InnerVerticalMargin * 2.0f);
    const float rightWidth = std::max(0.0f, width - LyricsLeft - LyricsRightMargin);
    const float totalWidth = static_cast<float>(count) * ControlSlotWidth;
    startX = LyricsLeft + (rightWidth - totalWidth) * 0.5f;
    top = InnerTop + (innerHeight - ControlHeight) * 0.5f;
}

D2D1_RECT_F controlRect(float startX, float top, int index) {
    const float left = startX + static_cast<float>(index) * ControlSlotWidth + ControlGapX;
    return D2D1::RectF(left, top, left + ControlWidth, top + ControlHeight);
}

void drawCenteredText(
    ID2D1RenderTarget* target,
    DWriteContext& ctx,
    IDWriteTextFormat* format,
    const wchar_t* text,
    size_t length,
    D2D1_RECT_F bounds,
    ID2D1Brush* brush) {
    if (length == 0 || bounds.right <= bounds.left || bounds.bottom <= bounds.top) return;
    auto layout = createLayout(
        ctx,
        format,
        text,
        length,
        bounds.right - bounds.left,
        bounds.bottom - bounds.top,
        false);
    target->DrawTextLayout(
        D2D1::Point2F(bounds.left, bounds.top),
        layout.Get(),
        brush,
        DrawTextOptions);
}

void drawTopHighlight(
    ID2D1RenderTarget* target,
    float width,
    float height,
    const Theme& theme) {
    const float borderHeight = 1.25f;
    if (width <= 0.0f || height <= borderHeight) return;
    const float outerBottom = height - borderHeight;
    const float inset = borderHeight * 0.5f;
    const float maxRadius = std::min(width, outerBottom) * 0.5f;
    const float radius = std::max(0.0f, std::min(5.0f, maxRadius) - inset);
    ClipGuard clip(target, D2D1::RectF(0.0f, 0.0f, width, borderHeight));
    auto brush = solidBrush(target, theme.topHighlight);
    target->DrawRoundedRectangle(
        D2D1::RoundedRect(
            D2D1::RectF(inset, inset, width - inset, outerBottom - inset),
            radius,
            radius),
        brush.Get(),
        borderHeight);
}

void drawArtwork(
    ID2D1RenderTarget* target,
    DWriteContext& ctx,
    IWICBitmap* artwork,
    const Theme& theme) {
    const D2D1_RECT_F bounds = D2D1::RectF(
        ArtworkLeft,
        ArtworkTop,
        ArtworkLeft + ArtworkSize,
        ArtworkTop + ArtworkSize);
    ComPtr<ID2D1RoundedRectangleGeometry> geometry;
    ComPtr<ID2D1Factory> factory;
    target->GetFactory(&factory);
    check(factory->CreateRoundedRectangleGeometry(
        D2D1::RoundedRect(bounds, ArtworkCornerRadius, ArtworkCornerRadius),
        &geometry));
    LayerGuard layer(target, geometry.Get(), bounds);

    if (artwork != nullptr) {
        ComPtr<ID2D1Bitmap> bitmap;
        check(target->CreateBitmapFromWicBitmap(artwork, nullptr, &bitmap));
        const auto [pixelWidth, pixelHeight] = bitmap->GetPixelSize();
        if (pixelWidth == 0 || pixelHeight == 0) return;

        const float safeWidth = static_cast<float>(pixelWidth);
        const float safeHeight = static_cast<float>(pixelHeight);
        const float scale = std::max(
            ArtworkSize / safeWidth,
            ArtworkSize / safeHeight);
        const float visibleWidth = ArtworkSize / scale;
        const float visibleHeight = ArtworkSize / scale;
        const D2D1_SIZE_F dipSize = bitmap->GetSize();
        const float dipPerPixelX = dipSize.width / safeWidth;
        const float dipPerPixelY = dipSize.height / safeHeight;
        const float left = (safeWidth - visibleWidth) * 0.5f;
        const float top = (safeHeight - visibleHeight) * 0.5f;
        const D2D1_RECT_F source = D2D1::RectF(
            left * dipPerPixelX,
            top * dipPerPixelY,
            (left + visibleWidth) * dipPerPixelX,
            (top + visibleHeight) * dipPerPixelY);
        target->DrawBitmap(
            bitmap.Get(),
            &bounds,
            1.0f,
            D2D1_BITMAP_INTERPOLATION_MODE_LINEAR,
            &source);
        return;
    }

    auto brush = solidBrush(target, theme.accent);
    static constexpr wchar_t PlaceholderGlyph[] = L"\uE8D6";
    drawCenteredText(
        target,
        ctx,
        ctx.icon22Format.Get(),
        PlaceholderGlyph,
        1,
        bounds,
        brush.Get());
}

void drawCurrentLyric(
    ID2D1RenderTarget* target,
    IDWriteTextLayout* layout,
    float x,
    float y,
    D2D1_RECT_F clip,
    ID2D1Brush* foreground,
    ID2D1Brush* accent,
    UINT32 highlightEnd) {
    if (highlightEnd > 0 && accent != nullptr) {
        const DWRITE_TEXT_RANGE range = { 0, highlightEnd };
        layout->SetDrawingEffect(accent, range);
    }
    ClipGuard clipGuard(target, clip);
    target->DrawTextLayout(
        D2D1::Point2F(x, y),
        layout,
        foreground,
        DrawTextOptions);
}

void drawControls(
    ID2D1RenderTarget* target,
    DWriteContext& ctx,
    float width,
    float height,
    const State& state,
    const Theme& theme,
    bool manual,
    Button hot,
    Button pressed) {
    int count = 0;
    float startX = 0.0f;
    float top = 0.0f;
    controlGeometry(width, height, manual, count, startX, top);
    const float rightWidth = std::max(0.0f, width - LyricsLeft - LyricsRightMargin);
    if (rightWidth <= 0.0f) return;

    for (int i = 0; i < count; ++i) {
        const Button id = ControlOrder[static_cast<size_t>(i)];
        const D2D1_RECT_F bounds = controlRect(startX, top, i);
        const bool isPressed = pressed == id;
        const bool isHot = hot == id;
        const float opacity = isPressed ? 0.72f : 1.0f;

        if (isPressed || isHot) {
            const D2D1_COLOR_F background = isPressed
                ? withOpacity(theme.controlPressed, opacity)
                : theme.controlHover;
            auto backgroundBrush = solidBrush(target, background);
            target->FillRoundedRectangle(
                D2D1::RoundedRect(
                    bounds,
                    ControlCornerRadius,
                    ControlCornerRadius),
                backgroundBrush.Get());
        }

        auto contentBrush = solidBrush(target, withOpacity(theme.foreground, opacity));
        if (id == Button::Automatic) {
            static constexpr wchar_t AutomaticText[] = L"自动";
            drawCenteredText(
                target,
                ctx,
                ctx.autoFormat.Get(),
                AutomaticText,
                std::size(AutomaticText) - 1,
                bounds,
                contentBrush.Get());
            continue;
        }

        const wchar_t* glyph = L"\uE892";
        IDWriteTextFormat* format = ctx.icon17Format.Get();
        if (id == Button::Toggle) {
            glyph = state.isPlaying ? L"\uE769" : L"\uE768";
            format = ctx.icon16Format.Get();
        } else if (id == Button::Next) {
            glyph = L"\uE893";
        }
        drawCenteredText(target, ctx, format, glyph, 1, bounds, contentBrush.Get());
    }
}

} // namespace

void invalidateTheme() { lastThemeRead = 0; }

Button hitButton(float x, float y, float width, float height, bool manual) {
    int count = 0;
    float startX = 0.0f;
    float top = 0.0f;
    controlGeometry(width, height, manual, count, startX, top);
    for (int i = 0; i < count; ++i) {
        const D2D1_RECT_F bounds = controlRect(startX, top, i);
        if (x >= bounds.left && x < bounds.right
            && y >= bounds.top && y < bounds.bottom) {
            return ControlOrder[static_cast<size_t>(i)];
        }
    }
    return Button::None;
}

void drawWidget(
    ID2D1RenderTarget* target,
    float width,
    float height,
    const State& state,
    IWICBitmap* artwork,
    bool manual,
    bool hover,
    Button hot,
    Button pressed,
    Diagnostics& diagnostics) {
    if (target == nullptr) {
        diagnostics = Diagnostics{};
        return;
    }

    DWriteContext& ctx = getDWrite();
    const Theme theme = currentTheme();

    const std::wstring lyric = compactText(state.line);
    const bool hasLyric = !lyric.empty();
    std::wstring currentText;
    if (hasLyric) {
        currentText = lyric;
    } else {
        const std::wstring title = compactText(state.title);
        currentText = title.empty() ? std::wstring(L"暂无歌词") : title;
    }
    const std::wstring nextText = hasLyric
        ? compactText(state.nextLine)
        : compactText(state.artist);
    const bool hasNext = !nextText.empty();

    // ResolveLyricPresentation: highlighted graphemes and scroll anchor.
    std::vector<UINT32> starts;
    int highlighted = 0;
    int anchor = 0;
    if (hasLyric) {
        starts = graphemeStarts(currentText);
        const int graphemeCount = static_cast<int>(starts.size());
        if (graphemeCount > 0) {
            const long long progress = static_cast<long long>(state.lineProgress.value_or(0));
            highlighted = static_cast<int>(
                std::clamp(progress, 0LL, static_cast<long long>(graphemeCount)));
            if (state.lineCursor.has_value()) {
                const long long cursor =
                    static_cast<long long>(*state.lineCursor) + 1LL;
                anchor = static_cast<int>(
                    std::clamp(cursor, 1LL, static_cast<long long>(graphemeCount)));
            } else if (state.lineProgress.has_value()) {
                const long long progressValue =
                    static_cast<long long>(*state.lineProgress);
                anchor = static_cast<int>(
                    std::clamp(progressValue, 1LL, static_cast<long long>(graphemeCount)));
            }
        }
    }

    const float rightWidth = std::max(0.0f, width - LyricsLeft - LyricsRightMargin);
    const float innerHeight = std::max(0.0f, height - InnerVerticalMargin * 2.0f);
    const double viewportWidth = static_cast<double>(rightWidth);
    double extentWidth = viewportWidth;
    double maximumOffset = 0.0;
    double offset = 0.0;

    ComPtr<IDWriteTextLayout> currentLayout;
    if (hasLyric) {
        currentLayout = createLayout(
            ctx,
            ctx.lyricFormat.Get(),
            currentText.c_str(),
            currentText.size(),
            UnboundedWidth,
            UnboundedHeight,
            false);
        extentWidth = static_cast<double>(
            metricsOf(currentLayout.Get()).widthIncludingTrailingWhitespace);
        maximumOffset = std::max(0.0, extentWidth - viewportWidth);
        const int graphemeCount = static_cast<int>(starts.size());
        if (anchor > 0 && maximumOffset > 0.0 && viewportWidth > 0.0) {
            double anchorWidth = extentWidth;
            if (anchor < graphemeCount) {
                const UINT32 prefixLength = prefixEndForGraphemes(
                    starts,
                    currentText.size(),
                    anchor);
                anchorWidth = measureWidth(
                    ctx,
                    ctx.lyricFormat.Get(),
                    currentText.c_str(),
                    prefixLength);
            }
            const double requested =
                anchorWidth - viewportWidth * static_cast<double>(AnchorRatio);
            offset = std::clamp(requested, 0.0, maximumOffset);
        }
    }

    diagnostics.text = currentText;
    diagnostics.offset = offset;
    diagnostics.maximumOffset = maximumOffset;
    diagnostics.viewportWidth = viewportWidth;
    diagnostics.extentWidth = extentWidth;
    diagnostics.atEnd =
        maximumOffset <= 0.5 || std::fabs(offset - maximumOffset) <= 0.5;

    // Main hover surface and top highlight.
    if (hover) {
        auto hoverBrush = solidBrush(target, theme.hover);
        const float radius = std::max(
            0.0f,
            std::min({ WidgetCornerRadius, width * 0.5f, height * 0.5f }));
        target->FillRoundedRectangle(
            D2D1::RoundedRect(D2D1::RectF(0.0f, 0.0f, width, height), radius, radius),
            hoverBrush.Get());
        drawTopHighlight(target, width, height, theme);
    }

    drawArtwork(target, ctx, artwork, theme);

    if (hover) {
        drawControls(target, ctx, width, height, state, theme, manual, hot, pressed);
        return;
    }

    if (rightWidth <= 0.0f) return;

    const float rowTop = InnerTop;
    const float panelBottom = InnerTop + innerHeight;
    const float currentCenterY = hasNext ? rowTop + RowHeight * 0.5f : rowTop + RowHeight;
    const float nextRowTop = rowTop + RowHeight;

    // Current lyric.
    if (hasLyric) {
        const DWRITE_TEXT_METRICS metrics = metricsOf(currentLayout.Get());
        const float x = LyricsLeft - static_cast<float>(offset);
        const float y = currentCenterY - metrics.height * 0.5f;
        const D2D1_RECT_F clip = hasNext
            ? D2D1::RectF(
                LyricsLeft,
                rowTop,
                LyricsLeft + rightWidth,
                rowTop + RowHeight)
            : D2D1::RectF(
                LyricsLeft,
                InnerTop,
                LyricsLeft + rightWidth,
                panelBottom);

        auto foreground = solidBrush(target, theme.foreground);
        ComPtr<ID2D1SolidColorBrush> accent;
        const UINT32 highlightEnd = prefixEndForGraphemes(
            starts,
            currentText.size(),
            highlighted);
        if (highlightEnd > 0) {
            accent = solidBrush(target, theme.accent);
        }
        drawCurrentLyric(
            target,
            currentLayout.Get(),
            x,
            y,
            clip,
            foreground.Get(),
            accent.Get(),
            highlightEnd);
    } else {
        auto layout = createLayout(
            ctx,
            ctx.lyricFormat.Get(),
            currentText.c_str(),
            currentText.size(),
            rightWidth,
            UnboundedHeight,
            true);
        const float layoutHeight = metricsOf(layout.Get()).height;
        const float y = currentCenterY - layoutHeight * 0.5f;
        const D2D1_RECT_F clip = hasNext
            ? D2D1::RectF(
                LyricsLeft,
                rowTop,
                LyricsLeft + rightWidth,
                rowTop + RowHeight)
            : D2D1::RectF(
                LyricsLeft,
                InnerTop,
                LyricsLeft + rightWidth,
                panelBottom);
        ClipGuard clipGuard(target, clip);
        auto foreground = solidBrush(target, theme.foreground);
        target->DrawTextLayout(
            D2D1::Point2F(LyricsLeft, y),
            layout.Get(),
            foreground.Get(),
            DrawTextOptions);
    }

    // Next lyric (collapsed when empty; current lyric then spans both rows).
    if (hasNext) {
        auto layout = createLayout(
            ctx,
            ctx.lyricFormat.Get(),
            nextText.c_str(),
            nextText.size(),
            rightWidth,
            UnboundedHeight,
            true);
        const float layoutHeight = metricsOf(layout.Get()).height;
        const float nextCenterY = nextRowTop + RowHeight * 0.5f
            + NextLineVerticalMargin * 0.5f;
        const float y = nextCenterY - layoutHeight * 0.5f;
        ClipGuard clipGuard(
            target,
            D2D1::RectF(
                LyricsLeft,
                InnerTop,
                LyricsLeft + rightWidth,
                panelBottom));
        auto secondary = solidBrush(target, theme.secondary);
        target->DrawTextLayout(
            D2D1::Point2F(LyricsLeft, y),
            layout.Get(),
            secondary.Get(),
            DrawTextOptions);
    }
}

} // namespace taskbar
