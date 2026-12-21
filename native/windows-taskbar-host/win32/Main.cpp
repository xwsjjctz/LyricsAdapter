#include "Protocol.h"
#include "Surface.h"
#include <windowsx.h>
#include <winrt/base.h>
#include <algorithm>
#include <cstdio>

namespace taskbar {
namespace {
constexpr UINT Refresh = WM_APP + 4;
constexpr UINT_PTR HealthTimer = 1;

bool topmost(HWND window) {
    return (GetWindowLongPtrW(window, GWL_EXSTYLE) & WS_EX_TOPMOST) != 0;
}

bool matches(HWND window, const Layout& l) {
    RECT bounds{};
    return GetParent(window) == l.taskbar && topmost(window) && GetWindowRect(window, &bounds)
        && bounds.left == l.canvasX && bounds.top == l.canvasY
        && bounds.right - bounds.left == l.canvasWidth && bounds.bottom - bounds.top == l.canvasHeight;
}

std::wstring changeReason(const Layout& old, const Layout& next) {
    if (!old.taskbar) return L"initial-attach";
    if (old.taskbar != next.taskbar) return L"taskbar-replaced";
    if (old.dpi != next.dpi) return L"dpi-changed";
    if (old.canvasWidth != next.canvasWidth || old.canvasHeight != next.canvasHeight) return L"taskbar-size-changed";
    if (old.width != next.width || old.height != next.height) return L"size-changed";
    if (old.x != next.x || old.y != next.y) return L"layout-changed";
    if (old.edge != next.edge) return L"edge-changed";
    if (old.manualPosition.has_value() != next.manualPosition.has_value()) return L"placement-mode-changed";
    if (old.manualPosition != next.manualPosition) return L"placement-preference-changed";
    if (old.placementAdjusted != next.placementAdjusted) return L"placement-adjusted";
    if (old.occupiedRegionCount != next.occupiedRegionCount) return L"occupied-regions-changed";
    return {};
}

void ensureTopmost(HWND window) {
    if (!topmost(window)) {
        winrt::check_bool(SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0,
            SWP_NOACTIVATE | SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER));
    }
}

void attach(HWND window, const Layout& l) {
    // Establish the topmost band *before* parenting. HWND_TOP afterwards can
    // leave a nominally visible child underneath Explorer's composition layer.
    ensureTopmost(window);
    if (GetParent(window) != l.taskbar) {
        const auto style = GetWindowLongPtrW(window, GWL_STYLE);
        SetLastError(0);
        if (!SetWindowLongPtrW(window, GWL_STYLE, (style & ~WS_POPUP) | WS_CHILD) && GetLastError()) {
            winrt::throw_last_error();
        }
        SetLastError(0);
        if (!SetParent(window, l.taskbar) && GetLastError()) winrt::throw_last_error();
    }
    POINT origin{l.canvasX, l.canvasY};
    winrt::check_bool(ScreenToClient(l.taskbar, &origin));
    winrt::check_bool(SetWindowPos(window, nullptr, origin.x, origin.y, l.canvasWidth, l.canvasHeight,
        SWP_NOACTIVATE | SWP_NOZORDER | SWP_FRAMECHANGED));
    const int x = l.x - l.canvasX, y = l.y - l.canvasY;
    HRGN region = winrt::check_pointer(CreateRoundRectRgn(x, y, x + l.width + 1, y + l.height + 1,
                                                         l.cornerRadius * 2, l.cornerRadius * 2));
    if (!SetWindowRgn(window, region, TRUE)) {
        DeleteObject(region); // Windows takes ownership only on success.
        throw winrt::hresult_error(E_FAIL);
    }
}

class Host {
    HWND window = nullptr;
    Surface surface;
    State state;
    Diagnostics diagnostics;
    Layout layout;
    std::wstring failure;
    std::optional<double> position;
    bool initialized = false, visible = false, attached = false;
    bool hover = false, armed = false, dragging = false;
    Button hot = Button::None, pressed = Button::None;
    int startPointer = 0, startLeft = 0;

    void paint() {
        if (!visible || !attached) return;
        surface.paint(window, layout, state, hover, hot, pressed, diagnostics);
    }

    void hide() {
        attached = hover = false;
        hot = Button::None;
        if (GetCapture() == window) ReleaseCapture();
        ShowWindow(window, SW_HIDE);
    }

    void refresh(bool force = false) {
        if (!visible) return;
        Layout next;
        std::wstring reason;
        if (!calculateLayout(window, position, next, reason)) {
            hide();
            if (failure != reason) sendStatus(reason);
            failure = std::move(reason);
            return;
        }
        reason = changeReason(layout, next);
        // The shell itself may be hidden during fullscreen playback. Check
        // our own visibility bit instead of reattaching every health tick.
        if (!force && attached && reason.empty() && matches(window, next) &&
            (GetWindowLongPtrW(window, GWL_STYLE) & WS_VISIBLE)) return;
        if (reason.empty()) reason = force ? L"explicit-refresh" : L"bounds-repaired";
        attach(window, next);
        layout = std::move(next);
        failure.clear();
        attached = true;
        paint();
        ShowWindow(window, SW_SHOWNOACTIVATE);
        // Explorer can drop the flag during SetParent or a fullscreen
        // transition. Repair only our child; never raise or show the taskbar.
        ensureTopmost(window);
        sendStatus(reason, &layout, topmost(window));
    }

    void command(Command input) {
        switch (input.operation) {
        case Operation::Update:
            // Only restore placement once. The user may drag while older
            // playback updates are still in flight from the main process.
            if (!initialized) {
                position = input.manualPosition;
                initialized = true;
            }
            if (state.artworkSource != input.state.artworkSource) requestArtwork(window, input.state.artworkSource);
            state = std::move(input.state);
            if (visible) paint();
            else { visible = true; refresh(); }
            break;
        case Operation::Visibility:
            visible = input.visible;
            if (visible) refresh(); else hide();
            break;
        case Operation::Refresh: refresh(true); break;
        case Operation::Inspect:
            if (!attached) {
                Layout preview;
                preview.canvasWidth = preview.width = 210;
                preview.canvasHeight = preview.height = 40;
                surface.paint(nullptr, preview, state, false, Button::None, Button::None, diagnostics);
            }
            sendDiagnostics(diagnostics, state.line.find_first_not_of(L" \r\n\t") != std::wstring::npos);
            break;
        case Operation::Shutdown: PostQuitMessage(0); break;
        }
    }

    Button buttonAt(LPARAM point) const {
        const float scale = 96.f / layout.dpi;
        return hitButton((GET_X_LPARAM(point) + layout.canvasX - layout.x) * scale,
                         (GET_Y_LPARAM(point) + layout.canvasY - layout.y) * scale,
                         layout.width * scale, layout.height * scale, position.has_value());
    }

    void move(LPARAM point) {
        if (armed) {
            const int delta = GET_X_LPARAM(point) - startPointer;
            if (!dragging && std::abs(delta) < GetSystemMetricsForDpi(SM_CXDRAG, layout.dpi)) return;
            dragging = true;
            const double center = startLeft + delta + layout.width / 2.;
            position = std::clamp((center - layout.canvasX) / layout.canvasWidth, 0., 1.);
            refresh();
            return;
        }
        const auto next = buttonAt(point);
        if (hover && hot == next) return;
        if (!hover) {
            TRACKMOUSEEVENT track{sizeof(track), TME_LEAVE, window, 0};
            TrackMouseEvent(&track);
        }
        hover = true;
        hot = next;
        paint();
    }

    void release(Button hit) {
        const auto button = pressed;
        const bool persist = dragging;
        pressed = Button::None;
        armed = dragging = false;
        if (GetCapture() == window) ReleaseCapture();
        if (persist) sendPlacement(position);
        if (button != Button::None && button == hit) {
            if (button == Button::Automatic) {
                position.reset();
                hot = Button::None;
                refresh(true);
                sendPlacement(position);
            } else sendAction(button);
        }
        paint();
    }

    LRESULT dispatch(UINT msg, WPARAM w, LPARAM l) {
        switch (msg) {
        case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
        case WM_GETOBJECT: return 0; // Do not let Explorer synchronously probe our own UIA subtree.
        case WM_DPICHANGED: case WM_DPICHANGED_AFTERPARENT: case WM_DISPLAYCHANGE:
            PostMessageW(window, Refresh, 0, 0);
            return 0;
        case WM_SETTINGCHANGE: case WM_THEMECHANGED: case WM_DWMCOLORIZATIONCOLORCHANGED:
            invalidateTheme();
            paint();
            return 0;
        case ArtworkReady: paint(); return 0;
        case InputReady:
            if (auto input = readCommand()) command(std::move(*input));
            return 0;
        case WM_TIMER: case LayoutReady: case Refresh:
            refresh(msg == Refresh);
            return 0;
        case WM_MOUSEMOVE:
            if ((armed || pressed != Button::None) && !(w & MK_LBUTTON)) release(Button::None);
            if (attached) move(l);
            return 0;
        case WM_MOUSELEAVE:
            hover = false;
            hot = Button::None;
            paint();
            return 0;
        case WM_SETCURSOR:
            SetCursor(LoadCursorW(nullptr, hot == Button::None ? IDC_SIZEWE : IDC_HAND));
            return TRUE;
        case WM_LBUTTONDOWN:
            if (attached) {
                pressed = hover ? buttonAt(l) : Button::None;
                armed = pressed == Button::None;
                startPointer = GET_X_LPARAM(l);
                startLeft = layout.x;
                SetCapture(window);
                paint();
            }
            return 0;
        case WM_LBUTTONUP: if (attached) release(buttonAt(l)); return 0;
        case WM_CANCELMODE: case WM_CAPTURECHANGED:
            if (armed || pressed != Button::None) release(Button::None);
            return 0;
        case WM_DESTROY:
            PostQuitMessage(1); // Explorer invalidated the HWND. Electron owns restart/backoff.
            return 0;
        }
        return DefWindowProcW(window, msg, w, l);
    }

    static LRESULT CALLBACK windowProc(HWND hwnd, UINT msg, WPARAM w, LPARAM l) noexcept {
        auto* host = reinterpret_cast<Host*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
        if (!host) return DefWindowProcW(hwnd, msg, w, l);
        try {
            return host->dispatch(msg, w, l);
        } catch (...) {
            std::fprintf(stderr, "Taskbar window error 0x%08x (message %u)\n",
                         static_cast<unsigned>(winrt::to_hresult()), msg);
            PostQuitMessage(1);
            return 0;
        }
    }

public:
    int run(HINSTANCE instance) {
        WNDCLASSW cls{};
        cls.lpfnWndProc = windowProc;
        cls.hInstance = instance;
        cls.lpszClassName = L"LyricsAdapter.TaskbarHost";
        winrt::check_bool(RegisterClassW(&cls));
        window = winrt::check_pointer(CreateWindowExW(WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
            cls.lpszClassName, L"LyricsAdapter Taskbar Lyrics", WS_POPUP,
            0, 0, 1, 1, nullptr, nullptr, instance, nullptr));
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(this));
        winrt::check_bool(SetTimer(window, HealthTimer, 1500, nullptr));
        startInput(window);
        sendReady();
        MSG msg{};
        int result;
        while ((result = GetMessageW(&msg, nullptr, 0, 0)) > 0) DispatchMessageW(&msg);
        if (IsWindow(window)) {
            SetWindowLongPtrW(window, GWLP_USERDATA, 0);
            DestroyWindow(window);
        }
        return result < 0 ? 1 : static_cast<int>(msg.wParam);
    }
};
} // namespace
} // namespace taskbar

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE, PWSTR, int) {
    if (__argc != 3 || wcscmp(__wargv[1], L"--protocol-version") || wcscmp(__wargv[2], L"2")) {
        std::fputs("Unsupported or missing host protocol version.\n", stderr);
        return 2;
    }
    try {
        winrt::init_apartment(winrt::apartment_type::single_threaded);
        const int result = taskbar::Host().run(instance);
        winrt::uninit_apartment();
        return result;
    } catch (...) {
        std::fprintf(stderr, "Taskbar host failed: 0x%08x\n", static_cast<unsigned>(winrt::to_hresult()));
        return 1;
    }
}
