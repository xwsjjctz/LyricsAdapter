#pragma once

#include "Host.h"

namespace taskbar {
// Explorer's composition layer can obscure small layered children. Keep the
// full taskbar canvas, but bind Direct2D only to the visible widget rectangle.
class Surface {
    ComPtr<ID2D1Factory> factory;
    ComPtr<ID2D1DCRenderTarget> target;
    HDC dc = nullptr;
    HBITMAP bitmap = nullptr;
    HGDIOBJ original = nullptr;
    SIZE size{};
    void* pixels = nullptr;

    void resize(int width, int height);
    void reset();
public:
    Surface();
    ~Surface();
    Surface(const Surface&) = delete;
    Surface& operator=(const Surface&) = delete;
    void paint(HWND window, const Layout& layout, const State& state, bool hover,
               Button hot, Button pressed, Diagnostics& diagnostics);
};
} // namespace taskbar
