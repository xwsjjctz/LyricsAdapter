#pragma once

#include "Host.h"

namespace taskbar {
constexpr UINT InputReady = WM_APP + 3;

enum class Operation { Update, Visibility, Refresh, Inspect, Shutdown };
struct Command {
    Operation operation;
    State state;
    std::optional<double> manualPosition;
    bool visible = false;
};

void startInput(HWND window);
std::optional<Command> readCommand();
void sendReady();
void sendAction(Button button);
void sendPlacement(std::optional<double> position);
void sendStatus(const std::wstring& reason, const Layout* layout = nullptr, bool topmost = false);
void sendDiagnostics(const Diagnostics& diagnostics, bool lyric);
} // namespace taskbar
