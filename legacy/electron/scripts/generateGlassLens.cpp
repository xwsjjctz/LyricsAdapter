// Run in an x64 Native Tools prompt from the repo root:
// cl /nologo /std:c++17 /EHsc /O2 scripts\generateGlassLens.cpp /Fo:%TEMP%\lens.obj /Fe:%TEMP%\lens.exe gdiplus.lib
// %TEMP%\lens.exe assets\glass-lens.png
#define NOMINMAX
#include <windows.h>
#include <gdiplus.h>
#include <algorithm>
#include <cmath>

namespace {
// One row per corner radius, with two pixels beyond the silhouette and
// a one-pixel centre strip to stretch. See LiquidGlass.tsx.
constexpr int stride = 53;
constexpr int radii[] = {8, 22, 24};

Gdiplus::Color sample(int radius, double x, double y) {
    const double distance = std::hypot(x, y);
    const double depth = std::max(0., radius - distance);
    if (distance == 0 || distance > radius + 2) return Gdiplus::Color(128, 128, 0);

    // Preserve the existing clear lens on the lyrics page. For Regular glass
    // use the lateral offset of a ray entering a rounded edge (Snell's law,
    // n = 1.5). The centre remains flat; the outer edge samples inward only.
    const bool focus = radius == 24;
    const double edge = std::max(0., 1 - depth / std::min(radius, focus ? 22 : 20));
    const double slope = edge * edge * (3 - 2 * edge);
    const double bend = focus ? std::pow(edge, 4) :
        std::tan(std::asin(slope) - std::asin(slope / 1.5)) / std::sqrt(1.25);
    const auto channel = [&](double axis) {
        return static_cast<BYTE>(std::lround(127.5 * (1 - axis / distance * bend)));
    };
    // Red/green are the displacement vector; blue mixes in the clear rim.
    return Gdiplus::Color(channel(x), channel(y), static_cast<BYTE>(std::lround(255 * edge * edge * edge)));
}

bool generate(const wchar_t* path) {
    Gdiplus::Bitmap atlas(stride, stride * ARRAYSIZE(radii), PixelFormat32bppARGB);
    int top = 0;
    for (int radius : radii) {
        // The centre column/row represents straight sides, not a circle.
        const int size = 2 * radius + 5;
        const auto axis = [radius](int i) {
            const int offset = i - (radius + 2);
            return offset == 0 ? 0. : offset - std::copysign(.5, offset);
        };
        for (int y = 0; y < size; ++y) {
            for (int x = 0; x < size; ++x) {
                if (atlas.SetPixel(x, top + y, sample(radius, axis(x), axis(y))) != Gdiplus::Ok) return false;
            }
        }
        top += stride;
    }
    constexpr CLSID png = {0x557cf406, 0x1a04, 0x11d3, {0x9a, 0x73, 0, 0, 0xf8, 0x1e, 0xf3, 0x2e}};
    return atlas.Save(path, &png) == Gdiplus::Ok;
}
} // namespace

int wmain(int argc, wchar_t** argv) {
    Gdiplus::GdiplusStartupInput input;
    ULONG_PTR token;
    if (argc != 2 || Gdiplus::GdiplusStartup(&token, &input, nullptr) != Gdiplus::Ok) return 1;
    const bool saved = generate(argv[1]);
    Gdiplus::GdiplusShutdown(token);
    return saved ? 0 : 1;
}
