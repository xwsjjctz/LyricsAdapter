#include "Surface.h"
#include <winrt/base.h>
#include <cstring>

namespace taskbar {
Surface::Surface() {
    winrt::check_hresult(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, factory.GetAddressOf()));
}

Surface::~Surface() { reset(); }

void Surface::reset() {
    target.Reset();
    if (original) SelectObject(dc, original);
    if (bitmap) DeleteObject(bitmap);
    if (dc) DeleteDC(dc);
    dc = nullptr;
    original = bitmap = nullptr;
    size = {};
}

void Surface::resize(int width, int height) {
    if (width == size.cx && height == size.cy) return;
    reset();
    BITMAPINFO info{};
    auto& header = info.bmiHeader;
    header.biSize = sizeof(header);
    header.biWidth = width;
    header.biHeight = -height;
    header.biPlanes = 1;
    header.biBitCount = 32;
    header.biCompression = BI_RGB;
    dc = winrt::check_pointer(CreateCompatibleDC(nullptr));
    bitmap = winrt::check_pointer(CreateDIBSection(dc, &info, DIB_RGB_COLORS, &pixels, nullptr, 0));
    original = winrt::check_pointer(SelectObject(dc, bitmap));
    size = {width, height};
}

void Surface::paint(HWND window, const Layout& l, const State& state, bool hover,
                    Button hot, Button pressed, Diagnostics& diagnostics) {
    resize(l.canvasWidth, l.canvasHeight);
    const float scale = l.dpi / 96.f;
    const LONG x = l.x - l.canvasX, y = l.y - l.canvasY;
    const RECT widget{x, y, x + l.width, y + l.height};
    if (!target) {
        const auto props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
        winrt::check_hresult(factory->CreateDCRenderTarget(&props, target.GetAddressOf()));
    }
    GdiFlush();
    std::memset(pixels, 0, static_cast<size_t>(size.cx) * size.cy * 4);
    winrt::check_hresult(target->BindDC(dc, &widget));
    target->SetDpi(static_cast<float>(l.dpi), static_cast<float>(l.dpi));
    target->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
    target->BeginDraw();
    // Zero-alpha pixels on a layered window don't receive mouse input.
    target->Clear(D2D1::ColorF(0.f, 0.f, 0.f, 1.f / 255));
    drawWidget(target.Get(), l.width / scale, l.height / scale, state, currentArtwork().Get(),
               l.manualPosition.has_value(), hover, hot, pressed, diagnostics);
    const HRESULT result = target->EndDraw();
    if (FAILED(result)) target.Reset();
    winrt::check_hresult(result);
    if (window) {
        POINT source{};
        BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
        winrt::check_bool(UpdateLayeredWindow(window, nullptr, nullptr, &size, dc, &source,
                                              0, &blend, ULW_ALPHA));
    }
}
} // namespace taskbar
