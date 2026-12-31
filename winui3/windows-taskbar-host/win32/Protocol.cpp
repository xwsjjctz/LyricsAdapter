#include "Protocol.h"
#include <winrt/Windows.Data.Json.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <algorithm>
#include <cmath>
#include <mutex>
#include <semaphore>
#include <thread>

namespace taskbar {
namespace {
using namespace winrt::Windows::Data::Json;
constexpr size_t maxLine = 64 * 1024; // UTF-16 code units, as in the Electron client

// One bounded slot: don't queue stale lyric updates when Explorer is busy. The
// pipe reader can be blocked in ReadFile until process exit, but owns no UI data.
struct Inbox {
    std::binary_semaphore available{1};
    std::mutex mutex;
    std::optional<std::string> line;
};
Inbox& inbox() {
    static auto* slot = new Inbox;
    return *slot;
}

void readPipe(HWND window) {
    auto post = [window](std::string line) {
        auto& slot = inbox();
        slot.available.acquire();
        {
            std::lock_guard lock(slot.mutex);
            slot.line = std::move(line);
        }
        return PostMessageW(window, InputReady, 0, 0) != FALSE;
    };
    char buffer[4096];
    DWORD count;
    std::string line;
    bool discard = false;
    while (ReadFile(GetStdHandle(STD_INPUT_HANDLE), buffer, sizeof buffer, &count, nullptr) && count) {
        for (DWORD i = 0; i < count; ++i) {
            const char ch = buffer[i];
            if (ch == '\n') {
                if (!discard && !line.empty() && !post(std::move(line))) return;
                line.clear();
                discard = false;
            } else if (!discard) {
                if (line.size() >= 3 * maxLine) discard = true;
                else line.push_back(ch);
            }
        }
    }
    post({}); // EOF or broken pipe: don't outlive the player.
}

std::optional<int> index(const JsonObject& object, const wchar_t* key) {
    auto value = object.GetNamedValue(key, nullptr);
    if (!value || value.ValueType() == JsonValueType::Null) return {};
    const double number = value.GetNumber();
    if (number < INT_MIN || number > INT_MAX || std::trunc(number) != number) {
        throw winrt::hresult_invalid_argument();
    }
    return static_cast<int>(number);
}

void write(const JsonObject& object) {
    const auto line = object.Stringify();
    if (line.size() > maxLine) return;
    const auto bytes = winrt::to_string(line) + '\n';
    DWORD written;
    if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), bytes.data(), static_cast<DWORD>(bytes.size()),
                   &written, nullptr) || written != bytes.size()) PostQuitMessage(1);
}

JsonObject message(const wchar_t* type) {
    JsonObject object;
    object.SetNamedValue(L"type", JsonValue::CreateStringValue(type));
    return object;
}
} // namespace

void startInput(HWND window) {
    std::thread(readPipe, window).detach();
}

std::optional<Command> readCommand() {
    auto& slot = inbox();
    std::string bytes;
    {
        std::lock_guard lock(slot.mutex);
        if (!slot.line) return {};
        bytes = std::move(*slot.line);
        slot.line.reset();
    }
    slot.available.release();
    Command command{};
    if (bytes.empty()) {
        command.operation = Operation::Shutdown;
        return command;
    }
    try {
        const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes.data(),
                                               static_cast<int>(bytes.size()), nullptr, 0);
        if (!length || length > static_cast<int>(maxLine)) return {};
        JsonObject object{nullptr};
        if (!JsonObject::TryParse(winrt::to_hstring(bytes), object)) return {};
        const auto type = object.GetNamedString(L"type");
        if (type == L"update") {
            command.operation = Operation::Update;
            auto data = object.GetNamedObject(L"state");
            auto& state = command.state;
            state.artworkSource = data.GetNamedString(L"artworkSource", L"");
            state.title = data.GetNamedString(L"title", L"");
            state.artist = data.GetNamedString(L"artist", L"");
            state.line = data.GetNamedString(L"line", L"");
            state.nextLine = data.GetNamedString(L"nextLine", L"");
            state.lineCursor = index(data, L"lineCursor");
            state.lineProgress = index(data, L"lineProgress");
            state.isPlaying = data.GetNamedBoolean(L"isPlaying", false);
            if (data.GetNamedString(L"placementMode", L"auto") == L"manual") {
                const double position = data.GetNamedNumber(L"manualPosition");
                if (std::isfinite(position)) command.manualPosition = std::clamp(position, 0., 1.);
            }
        } else if (type == L"visibility") {
            command.operation = Operation::Visibility;
            command.visible = object.GetNamedBoolean(L"visible");
        } else if (type == L"refresh") command.operation = Operation::Refresh;
        else if (type == L"inspect-current-lyric") command.operation = Operation::Inspect;
        else if (type == L"shutdown") command.operation = Operation::Shutdown;
        else return {};
        return command;
    } catch (const winrt::hresult_error&) {
        return {}; // Ignore malformed commands without logging user data.
    }
}

void sendReady() {
    auto object = message(L"ready");
    object.SetNamedValue(L"apiVersion", JsonValue::CreateNumberValue(2));
    write(object);
}

void sendAction(Button button) {
    auto object = message(L"action");
    object.SetNamedValue(L"action", JsonValue::CreateStringValue(
        button == Button::Previous ? L"previous" : button == Button::Next ? L"next" : L"toggle-play"));
    write(object);
}

void sendPlacement(std::optional<double> position) {
    auto object = message(L"placement");
    object.SetNamedValue(L"mode", JsonValue::CreateStringValue(position ? L"manual" : L"auto"));
    if (position) object.SetNamedValue(L"position", JsonValue::CreateNumberValue(*position));
    write(object);
}

void sendStatus(const std::wstring& reason, const Layout* layout, bool topmost) {
    auto object = message(L"status");
    object.SetNamedValue(L"attached", JsonValue::CreateBooleanValue(layout != nullptr));
    object.SetNamedValue(L"reason", JsonValue::CreateStringValue(reason));
    if (layout) {
        object.SetNamedValue(L"topmost", JsonValue::CreateBooleanValue(topmost));
        object.SetNamedValue(L"edge", JsonValue::CreateStringValue(layout->edge));
        object.SetNamedValue(L"dpi", JsonValue::CreateNumberValue(layout->dpi));
        JsonObject bounds;
        bounds.SetNamedValue(L"x", JsonValue::CreateNumberValue(layout->x));
        bounds.SetNamedValue(L"y", JsonValue::CreateNumberValue(layout->y));
        bounds.SetNamedValue(L"width", JsonValue::CreateNumberValue(layout->width));
        bounds.SetNamedValue(L"height", JsonValue::CreateNumberValue(layout->height));
        object.SetNamedValue(L"boundsPx", bounds);
        object.SetNamedValue(L"placementMode", JsonValue::CreateStringValue(layout->manualPosition ? L"manual" : L"auto"));
        if (layout->manualPosition) object.SetNamedValue(L"manualPosition", JsonValue::CreateNumberValue(*layout->manualPosition));
        object.SetNamedValue(L"placementAdjusted", JsonValue::CreateBooleanValue(layout->placementAdjusted));
        object.SetNamedValue(L"occupiedRegionCount", JsonValue::CreateNumberValue(layout->occupiedRegionCount));
    }
    write(object);
}

void sendDiagnostics(const Diagnostics& d, bool lyric) {
    auto object = message(L"current-lyric-diagnostics");
    object.SetNamedValue(L"text", JsonValue::CreateStringValue(d.text));
    object.SetNamedValue(L"textTrimming", JsonValue::CreateStringValue(lyric ? L"None" : L"CharacterEllipsis"));
    object.SetNamedValue(L"offset", JsonValue::CreateNumberValue(d.offset));
    object.SetNamedValue(L"maximumOffset", JsonValue::CreateNumberValue(d.maximumOffset));
    object.SetNamedValue(L"viewportWidth", JsonValue::CreateNumberValue(d.viewportWidth));
    object.SetNamedValue(L"extentWidth", JsonValue::CreateNumberValue(d.extentWidth));
    object.SetNamedValue(L"atEnd", JsonValue::CreateBooleanValue(d.atEnd));
    write(object);
}
} // namespace taskbar
