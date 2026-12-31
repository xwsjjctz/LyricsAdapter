#pragma once

#include <windows.h>
#include <d2d1.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <optional>
#include <string>

namespace taskbar {
using Microsoft::WRL::ComPtr;

struct State {
    std::wstring artworkSource, title, artist, line, nextLine;
    std::optional<int> lineCursor, lineProgress;
    bool isPlaying = false;
};

struct Layout {
    HWND taskbar = nullptr;
    int canvasX = 0, canvasY = 0, canvasWidth = 0, canvasHeight = 0;
    int x = 0, y = 0, width = 0, height = 0, cornerRadius = 0;
    UINT dpi = 96;
    std::wstring edge;
    std::optional<double> manualPosition;
    bool placementAdjusted = false;
    int occupiedRegionCount = 0;
};

constexpr UINT LayoutReady = WM_APP + 1;
constexpr UINT ArtworkReady = WM_APP + 2;

// Screen pixels throughout; a missing position selects automatic placement.
bool calculateLayout(HWND window, std::optional<double> position, Layout& layout, std::wstring& reason);
void requestArtwork(HWND window, const std::wstring& source);
ComPtr<IWICBitmap> currentArtwork();

enum class Button { None, Previous, Toggle, Next, Automatic };
struct Diagnostics {
    std::wstring text;
    double offset = 0, maximumOffset = 0, viewportWidth = 0, extentWidth = 0;
    bool atEnd = false;
};

// All drawing and hit-testing use widget-local DIPs. The caller owns BeginDraw/EndDraw.
void invalidateTheme();
Button hitButton(float x, float y, float width, float height, bool manual);
void drawWidget(ID2D1RenderTarget* target, float width, float height, const State& state,
                IWICBitmap* artwork, bool manual, bool hover, Button hot, Button pressed,
                Diagnostics& diagnostics);
} // namespace taskbar
