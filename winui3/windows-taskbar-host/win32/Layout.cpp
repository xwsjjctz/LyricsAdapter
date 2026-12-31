#include "Host.h"

#include <UIAutomationClient.h>
#include <dwmapi.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <mutex>
#include <optional>
#include <thread>
#include <unordered_set>
#include <vector>

namespace taskbar {
namespace {

constexpr double DesiredWidthDip = 210.0;
constexpr double MinimumWidthDip = 200.0;
constexpr double HeightDip = 40.0;
constexpr double GapDip = 4.0;
constexpr double CornerRadiusDip = 6.0;
constexpr double TrayReserveDip = 220.0;
constexpr ULONGLONG AutomationCacheMs = 10000;
constexpr ULONGLONG AutomationFailureRetryMs = 5000;

struct HorizontalInterval {
    int start;
    int end;

    int length() const { return end - start; }
};

struct AutomationState {
    std::mutex mutex;
    HWND taskbar = nullptr;
    std::vector<RECT> rects;
    ULONGLONG expiresTick = 0;
    bool hasSnapshot = false;
    bool visible = false;
    RECT bounds{};
    std::atomic<bool> refreshInFlight{false};
};

// Intentionally leaked: a detached refresh may still be running while the
// process exits, so this state must never be destroyed by static teardown.
AutomationState& automationState() {
    static AutomationState* state = new AutomationState();
    return *state;
}

int dipToPixels(double value, UINT dpi) {
    return static_cast<int>(std::round(value * dpi / 96.0));
}

int roundToEven(double value) {
    return static_cast<int>(std::nearbyint(value));
}

void addProjectedInterval(std::vector<HorizontalInterval>& intervals, RECT candidate,
                          const RECT& taskbar) {
    const int overlapTop = std::max(candidate.top, taskbar.top);
    const int overlapBottom = std::min(candidate.bottom, taskbar.bottom);
    const int taskbarHeight = taskbar.bottom - taskbar.top;
    const int minimumVerticalOverlap = std::max(2, taskbarHeight / 4);
    if (overlapBottom - overlapTop < minimumVerticalOverlap) return;

    const int start = std::max(candidate.left, taskbar.left);
    const int end = std::min(candidate.right, taskbar.right);
    if (end - start < 2) return;
    intervals.push_back({start, end});
}

struct ComInit {
    HRESULT result = E_FAIL;

    ComInit() : result(CoInitializeEx(nullptr, COINIT_MULTITHREADED)) {
        if (result == RPC_E_CHANGED_MODE) result = E_FAIL;
    }

    ~ComInit() {
        if (SUCCEEDED(result)) CoUninitialize();
    }
};

ComPtr<IUIAutomationCondition> makeControlTypeCondition(IUIAutomation* automation,
                                                        long controlType) {
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_I4;
    value.lVal = controlType;

    ComPtr<IUIAutomationCondition> condition;
    const HRESULT hr = automation->CreatePropertyCondition(
        UIA_ControlTypePropertyId, value, condition.GetAddressOf());
    VariantClear(&value);
    if (FAILED(hr)) return nullptr;
    return condition;
}

// Reads taskbar element bounds through UI Automation; nullopt when the provider fails.
std::optional<std::vector<RECT>> tryReadAutomationRects(HWND taskbar,
                                                        const RECT& taskbarRect) {
    ComInit com;
    if (FAILED(com.result)) return std::nullopt;

    ComPtr<IUIAutomation> automation;
    HRESULT hr = CoCreateInstance(CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER,
                                  __uuidof(IUIAutomation),
                                  reinterpret_cast<void**>(automation.GetAddressOf()));
    if (FAILED(hr) || !automation) return std::nullopt;

    ComPtr<IUIAutomationElement> root;
    hr = automation->ElementFromHandle(taskbar, root.GetAddressOf());
    if (FAILED(hr)) return std::nullopt;

    std::vector<RECT> rects;
    if (!root) return rects;

    auto buttonCondition =
        makeControlTypeCondition(automation.Get(), UIA_ButtonControlTypeId);
    auto paneCondition =
        makeControlTypeCondition(automation.Get(), UIA_PaneControlTypeId);
    if (!buttonCondition || !paneCondition) return std::nullopt;

    ComPtr<IUIAutomationCondition> condition;
    hr = automation->CreateOrCondition(buttonCondition.Get(), paneCondition.Get(),
                                       condition.GetAddressOf());
    if (FAILED(hr) || !condition) return std::nullopt;

    ComPtr<IUIAutomationElementArray> elements;
    hr = root->FindAll(TreeScope_Descendants, condition.Get(),
                       elements.GetAddressOf());
    if (FAILED(hr)) return std::nullopt;
    if (!elements) return rects;

    int count = 0;
    if (FAILED(elements->get_Length(&count))) return std::nullopt;

    const int taskbarWidth = taskbarRect.right - taskbarRect.left;
    for (int index = 0; index < count; ++index) {
        ComPtr<IUIAutomationElement> element;
        if (FAILED(elements->GetElement(index, element.GetAddressOf())) || !element) {
            continue;
        }

        RECT bounds{};
        CONTROLTYPEID controlType = 0;
        BSTR className = nullptr;
        const HRESULT boundsHr = element->get_CurrentBoundingRectangle(&bounds);
        const HRESULT typeHr =
            FAILED(boundsHr) ? E_FAIL : element->get_CurrentControlType(&controlType);
        const HRESULT classHr =
            FAILED(typeHr) ? E_FAIL : element->get_CurrentClassName(&className);
        if (FAILED(boundsHr) || FAILED(typeHr) || FAILED(classHr)) {
            if (className) SysFreeString(className);
            continue;
        }

        if (bounds.right <= bounds.left || bounds.bottom <= bounds.top) {
            if (className) SysFreeString(className);
            continue;
        }

        const bool isButton = controlType == UIA_ButtonControlTypeId;
        const int width = bounds.right - bounds.left;
        const bool isTaskbarContainer =
            className != nullptr &&
            (std::wstring(className) == L"Windows.UI.Input.InputSite.WindowClass" ||
             std::wstring(className) == L"Taskbar.TaskbarFrameAutomationPeer");
        if (!isButton &&
            (isTaskbarContainer || static_cast<double>(width) >= taskbarWidth * 0.8)) {
            // TaskbarFrame and InputSite span the whole bar and are containers
            // rather than occupied visual slots.
            if (className) SysFreeString(className);
            continue;
        }

        rects.push_back(RECT{bounds.left, bounds.top, bounds.right, bounds.bottom});
        if (className) SysFreeString(className);
    }
    return rects;
}

void refreshAutomation(AutomationState& state, HWND taskbar, RECT taskbarRect,
                       HWND notifyWindow) {
    const bool visible = IsWindowVisible(taskbar) != FALSE;
    std::optional<std::vector<RECT>> rects;
    try {
        rects = tryReadAutomationRects(taskbar, taskbarRect);
    } catch (...) {
        rects.reset();
    }

    const ULONGLONG now = GetTickCount64();
    {
        std::lock_guard<std::mutex> lock(state.mutex);
        const bool sameTaskbar = state.hasSnapshot && state.taskbar == taskbar;
        if (rects.has_value()) {
            state.rects = std::move(*rects);
            state.expiresTick = now + AutomationCacheMs;
        } else {
            if (!sameTaskbar) state.rects.clear();
            state.expiresTick = now + AutomationFailureRetryMs;
        }
        state.taskbar = taskbar;
        state.visible = visible;
        state.bounds = taskbarRect;
        state.hasSnapshot = true;
    }

    state.refreshInFlight.store(false);
    PostMessageW(notifyWindow, LayoutReady, 0, 0);
}

void beginAutomationRefresh(HWND taskbar, const RECT& taskbarRect, HWND notifyWindow) {
    AutomationState& state = automationState();
    if (state.refreshInFlight.exchange(true)) return;

    try {
        std::thread([&state, taskbar, taskbarRect, notifyWindow] {
            refreshAutomation(state, taskbar, taskbarRect, notifyWindow);
        }).detach();
    } catch (...) {
        state.refreshInFlight.store(false);
    }
}

bool appendAutomationIntervals(HWND taskbar, const RECT& taskbarRect, HWND hostWindow,
                               std::vector<HorizontalInterval>& occupied) {
    AutomationState& state = automationState();
    bool ready, refresh;
    const bool visible = IsWindowVisible(taskbar) != FALSE;
    {
        std::lock_guard lock(state.mutex);
        // A hidden shell can report an empty UIA tree. Remeasure before
        // choosing a slot after it reappears or moves to another display.
        ready = state.hasSnapshot && state.taskbar == taskbar &&
                state.visible == visible && EqualRect(&state.bounds, &taskbarRect);
        refresh = !ready || GetTickCount64() >= state.expiresTick;
        if (ready) {
            for (const auto& bounds : state.rects) addProjectedInterval(occupied, bounds, taskbarRect);
        }
    }
    if (refresh) beginAutomationRefresh(taskbar, taskbarRect, hostWindow);
    return ready;
}

bool isWindowCloaked(HWND window) {
    DWORD cloaked = 0;
    return DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked)) ==
               S_OK &&
           cloaked != 0;
}

struct FindClassContext {
    const wchar_t* className = nullptr;
    HWND found = nullptr;
};

BOOL CALLBACK findClassProc(HWND window, LPARAM parameter) {
    auto* context = reinterpret_cast<FindClassContext*>(parameter);
    wchar_t buffer[128]{};
    const int length = GetClassNameW(window, buffer, 128);
    if (length > 0 && std::wstring(buffer, static_cast<size_t>(length)) ==
                          context->className) {
        context->found = window;
        return FALSE;
    }
    return TRUE;
}

HWND findDescendantByClass(HWND parent, const wchar_t* className) {
    FindClassContext context{className, nullptr};
    EnumChildWindows(parent, findClassProc, reinterpret_cast<LPARAM>(&context));
    return context.found;
}

struct InspectContext {
    HWND taskbar = nullptr;
    HWND hostWindow = nullptr;
    RECT taskbarRect{};
    DWORD explorerProcessId = 0;
    DWORD hostProcessId = 0;
    bool behindTaskbar = false;
    std::unordered_set<HWND> inspected;
    std::vector<HorizontalInterval> occupied;

    void inspect(HWND window) {
        if (window == taskbar) {
            behindTaskbar = true;
            return;
        }
        if (window == nullptr || window == hostWindow ||
            !inspected.insert(window).second || !IsWindowVisible(window) ||
            isWindowCloaked(window)) {
            return;
        }

        DWORD processId = 0;
        GetWindowThreadProcessId(window, &processId);
        if (processId == 0 || processId == explorerProcessId ||
            processId == hostProcessId) {
            return;
        }

        RECT windowRect{};
        if (GetWindowRect(window, &windowRect)) {
            // A full-screen application *below* Explorer can span the entire
            // bar without occupying any of its slots. Still reserve overlays
            // above Explorer, small widgets and all third-party child HWNDs.
            if (behindTaskbar && windowRect.left <= taskbarRect.left &&
                windowRect.right >= taskbarRect.right && windowRect.top <= taskbarRect.top &&
                windowRect.bottom >= taskbarRect.bottom &&
                windowRect.bottom - windowRect.top > 2 * (taskbarRect.bottom - taskbarRect.top)) return;
            addProjectedInterval(occupied, windowRect, taskbarRect);
        }
    }
};

BOOL CALLBACK inspectWindowProc(HWND window, LPARAM parameter) {
    reinterpret_cast<InspectContext*>(parameter)->inspect(window);
    return TRUE;
}

std::optional<std::vector<HorizontalInterval>> collectOccupiedIntervals(HWND taskbar, HWND hostWindow,
                                                         const RECT& taskbarRect) {
    InspectContext context;
    context.taskbar = taskbar;
    context.hostWindow = hostWindow;
    context.taskbarRect = taskbarRect;
    context.hostProcessId = GetCurrentProcessId();
    if (!appendAutomationIntervals(taskbar, taskbarRect, hostWindow, context.occupied)) return {};

    GetWindowThreadProcessId(taskbar, &context.explorerProcessId);
    EnumWindows(inspectWindowProc, reinterpret_cast<LPARAM>(&context));
    context.behindTaskbar = false;
    EnumChildWindows(taskbar, inspectWindowProc, reinterpret_cast<LPARAM>(&context));
    return std::move(context.occupied);
}

std::vector<HorizontalInterval> mergeOccupiedIntervals(
    const std::vector<HorizontalInterval>& occupied, int innerStart, int innerEnd,
    int gap) {
    std::vector<HorizontalInterval> clipped;
    clipped.reserve(occupied.size());
    for (const HorizontalInterval& interval : occupied) {
        const int start = std::max(innerStart, interval.start - gap);
        const int end = std::min(innerEnd, interval.end + gap);
        if (end > start) clipped.push_back({start, end});
    }

    std::sort(clipped.begin(), clipped.end(),
              [](const HorizontalInterval& a, const HorizontalInterval& b) {
                  if (a.start != b.start) return a.start < b.start;
                  return a.end < b.end;
              });

    std::vector<HorizontalInterval> merged;
    if (clipped.empty()) return merged;

    HorizontalInterval current = clipped.front();
    for (size_t index = 1; index < clipped.size(); ++index) {
        const HorizontalInterval& next = clipped[index];
        if (next.start <= current.end) {
            current.end = std::max(current.end, next.end);
            continue;
        }
        merged.push_back(current);
        current = next;
    }
    merged.push_back(current);
    return merged;
}

std::vector<HorizontalInterval> buildFreeIntervals(
    const std::vector<HorizontalInterval>& occupied, int innerStart, int innerEnd) {
    std::vector<HorizontalInterval> free;
    int cursor = innerStart;
    for (const HorizontalInterval& interval : occupied) {
        if (interval.start > cursor) {
            free.push_back({cursor, interval.start});
        }
        cursor = std::max(cursor, interval.end);
    }
    if (cursor < innerEnd) {
        free.push_back({cursor, innerEnd});
    }
    return free;
}

bool trySelectPlacement(const std::vector<HorizontalInterval>& free, int desiredWidth,
                        int minimumWidth, int taskbarLeft, int taskbarWidth,
                        const std::optional<double>& manualPosition, bool preferEnd,
                        int& x, int& width, bool& adjusted) {
    x = 0;
    width = 0;
    adjusted = false;

    std::vector<const HorizontalInterval*> minimumCandidates;
    for (const HorizontalInterval& interval : free) {
        if (interval.length() >= minimumWidth) minimumCandidates.push_back(&interval);
    }
    if (minimumCandidates.empty()) return false;

    if (manualPosition.has_value()) {
        const double normalizedPosition = *manualPosition;
        const int targetCenter =
            taskbarLeft + roundToEven(taskbarWidth * normalizedPosition);
        long long bestDistance = INT64_MAX;
        int bestWidth = -1;
        for (const HorizontalInterval* interval : minimumCandidates) {
            const int candidateWidth = std::min(desiredWidth, interval->length());
            const int candidateX = std::clamp(targetCenter - candidateWidth / 2,
                                              interval->start,
                                              interval->end - candidateWidth);
            const long long distance = std::llabs(
                static_cast<long long>(candidateX) + candidateWidth / 2 - targetCenter);
            if (distance > bestDistance ||
                (distance == bestDistance && candidateWidth <= bestWidth)) {
                continue;
            }
            bestDistance = distance;
            bestWidth = candidateWidth;
            x = candidateX;
            width = candidateWidth;
        }
        adjusted = bestDistance > 1;
        return width >= minimumWidth;
    }

    std::vector<const HorizontalInterval*> fullSize;
    for (const HorizontalInterval* interval : minimumCandidates) {
        if (interval->length() >= desiredWidth) fullSize.push_back(interval);
    }
    const std::vector<const HorizontalInterval*>& candidates =
        fullSize.empty() ? minimumCandidates : fullSize;

    const HorizontalInterval* selected = nullptr;
    if (preferEnd) {
        for (const HorizontalInterval* interval : candidates) {
            if (selected == nullptr || interval->end > selected->end ||
                (interval->end == selected->end &&
                 interval->length() > selected->length())) {
                selected = interval;
            }
        }
    } else {
        for (const HorizontalInterval* interval : candidates) {
            if (selected == nullptr || interval->start < selected->start ||
                (interval->start == selected->start &&
                 interval->length() > selected->length())) {
                selected = interval;
            }
        }
    }

    width = std::min(desiredWidth, selected->length());
    x = preferEnd ? selected->end - width : selected->start;
    return width >= minimumWidth;
}

} // namespace

bool calculateLayout(HWND window, std::optional<double> position, Layout& layout,
                     std::wstring& reason) {
    layout = Layout{};
    reason.clear();

    const HWND taskbar = FindWindowW(L"Shell_TrayWnd", nullptr);
    if (taskbar == nullptr || !IsWindow(taskbar)) {
        reason = L"primary-taskbar-unavailable";
        return false;
    }

    RECT taskbarRect{};
    if (!GetWindowRect(taskbar, &taskbarRect)) {
        reason = L"taskbar-bounds-unavailable";
        return false;
    }

    const int taskbarWidth = taskbarRect.right - taskbarRect.left;
    const int taskbarHeight = taskbarRect.bottom - taskbarRect.top;
    if (taskbarWidth <= 0 || taskbarHeight <= 0) {
        reason = L"taskbar-bounds-invalid";
        return false;
    }
    if (taskbarHeight >= taskbarWidth) {
        reason = L"vertical-taskbar-unsupported";
        return false;
    }

    const UINT dpi = GetDpiForWindow(taskbar);
    if (dpi == 0) {
        reason = L"taskbar-dpi-unavailable";
        return false;
    }

    const int desiredWidth = dipToPixels(DesiredWidthDip, dpi);
    const int minimumWidth = dipToPixels(MinimumWidthDip, dpi);
    const int height = dipToPixels(HeightDip, dpi);
    const int gap = dipToPixels(GapDip, dpi);
    if (height <= 0 || height > taskbarHeight) {
        reason = L"taskbar-too-small";
        return false;
    }

    const int innerStart = taskbarRect.left + gap;
    const int innerEnd = taskbarRect.right - gap;
    if (innerEnd - innerStart < minimumWidth) {
        reason = L"taskbar-has-no-safe-space";
        return false;
    }

    auto snapshot = collectOccupiedIntervals(taskbar, window, taskbarRect);
    if (!snapshot) {
        // The first UI Automation read is still running in the background. Attaching
        // before it lands could cover Explorer buttons that have not been measured.
        reason = L"automation-pending";
        return false;
    }

    auto& occupied = *snapshot;
    const int taskbarCenter = taskbarRect.left + taskbarWidth / 2;
    bool preferEnd = true;
    const HWND tray = findDescendantByClass(taskbar, L"TrayNotifyWnd");
    RECT trayRect{};
    if (tray != nullptr && GetWindowRect(tray, &trayRect)) {
        addProjectedInterval(occupied, trayRect, taskbarRect);
        const int trayCenter = trayRect.left + (trayRect.right - trayRect.left) / 2;
        preferEnd = trayCenter >= taskbarCenter;
    } else {
        // Explorer variants occasionally hide TrayNotifyWnd. Reserve the
        // conventional notification area until its HWND becomes available.
        const int trayReserve =
            std::min(dipToPixels(TrayReserveDip, dpi),
                     std::max(0, taskbarWidth - minimumWidth - gap * 2));
        occupied.push_back({taskbarRect.right - trayReserve, taskbarRect.right});
    }

    const HWND rebar = findDescendantByClass(taskbar, L"ReBarWindow32");
    RECT rebarRect{};
    if (rebar != nullptr && GetWindowRect(rebar, &rebarRect)) {
        addProjectedInterval(occupied, rebarRect, taskbarRect);
    }

    const std::vector<HorizontalInterval> mergedOccupied =
        mergeOccupiedIntervals(occupied, innerStart, innerEnd, gap);
    const std::vector<HorizontalInterval> freeIntervals =
        buildFreeIntervals(mergedOccupied, innerStart, innerEnd);

    std::optional<double> normalizedManualPosition;
    if (position.has_value() && std::isfinite(*position)) {
        normalizedManualPosition = std::clamp(*position, 0.0, 1.0);
    }

    int x = 0;
    int width = 0;
    bool placementAdjusted = false;
    if (!trySelectPlacement(freeIntervals, desiredWidth, minimumWidth,
                            taskbarRect.left, taskbarWidth, normalizedManualPosition,
                            preferEnd, x, width, placementAdjusted)) {
        reason = L"taskbar-has-no-safe-space";
        return false;
    }

    const int y = taskbarRect.top + (taskbarHeight - height) / 2;
    std::wstring edge = L"bottom";
    const HMONITOR monitor = MonitorFromWindow(taskbar, 0);
    if (monitor != nullptr) {
        MONITORINFO monitorInfo{};
        monitorInfo.cbSize = sizeof(monitorInfo);
        if (GetMonitorInfoW(monitor, &monitorInfo)) {
            const int topDistance = std::abs(taskbarRect.top - monitorInfo.rcMonitor.top);
            const int bottomDistance =
                std::abs(monitorInfo.rcMonitor.bottom - taskbarRect.bottom);
            edge = topDistance <= bottomDistance ? L"top" : L"bottom";
        }
    }

    layout.taskbar = taskbar;
    layout.canvasX = taskbarRect.left;
    layout.canvasY = taskbarRect.top;
    layout.canvasWidth = taskbarWidth;
    layout.canvasHeight = taskbarHeight;
    layout.x = x;
    layout.y = y;
    layout.width = width;
    layout.height = height;
    layout.cornerRadius = std::clamp(dipToPixels(CornerRadiusDip, dpi), 0,
                                     std::min(width, height) / 2);
    layout.dpi = dpi;
    layout.edge = edge;
    layout.manualPosition = normalizedManualPosition;
    layout.placementAdjusted = placementAdjusted;
    layout.occupiedRegionCount = static_cast<int>(mergedOccupied.size());
    return true;
}

} // namespace taskbar
