#include "Host.h"

#include <winhttp.h>
#include <winrt/Windows.Foundation.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cwchar>
#include <cwctype>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace taskbar {
namespace {

constexpr size_t kMaxUrlLength = 8192;
constexpr size_t kMaxArtworkBytes = 8u * 1024u * 1024u;
constexpr int kTimeoutMs = 8000;
constexpr int kMaxRedirects = 4;
constexpr UINT kMaxSourceDimension = 8192;
constexpr uint64_t kMaxSourcePixels = 32ull * 1024ull * 1024ull;
constexpr UINT kMaxOutputSide = 128;

struct ArtworkState {
    std::mutex mutex;
    std::condition_variable wake;
    std::wstring requestedSource;
    HWND window = nullptr;
    std::atomic<uint64_t> generation{0};
    uint64_t processedGeneration = 0;
    ComPtr<IWICBitmap> current;
    bool hasRequested = false;
    bool workerStarted = false;
};

ArtworkState& state() {
    // The host process lives and exits with its window. Keep the state and the
    // detached worker alive for process lifetime to avoid a static destruction race.
    static ArtworkState* instance = new ArtworkState();
    return *instance;
}

bool cancelled(const ArtworkState& state, uint64_t generation) {
    return state.generation.load(std::memory_order_relaxed) != generation;
}

wchar_t asciiLower(wchar_t ch) {
    return ch >= L'A' && ch <= L'Z' ? static_cast<wchar_t>(ch + (L'a' - L'A')) : ch;
}

bool startsWithNoCase(const std::wstring& text, const wchar_t* prefix) {
    size_t length = std::wcslen(prefix);
    if (text.size() < length) return false;
    for (size_t i = 0; i < length; ++i) {
        if (asciiLower(text[i]) != asciiLower(prefix[i])) return false;
    }
    return true;
}

std::wstring trim(const std::wstring& value) {
    size_t begin = 0;
    size_t end = value.size();
    while (begin < end && std::iswspace(value[begin])) ++begin;
    while (end > begin && std::iswspace(value[end - 1])) --end;
    return value.substr(begin, end - begin);
}

// Electron validates the cover root and emits pathToFileURL(...). The query
// is a cache key, not part of the local path. Decode UTF-8 exactly once.
bool fileUrlToPath(const std::wstring& url, std::wstring& path) {
    if (!startsWithNoCase(url, L"file://")) return false;
    const auto end = url.find_first_of(L"?#");
    const auto encoded = url.substr(7, end == std::wstring::npos ? end : end - 7);
    path = winrt::Windows::Foundation::Uri::UnescapeComponent(encoded);
    if (path.empty() || path.find(L'\0') != std::wstring::npos) return false;
    if (path.front() == L'/') {
        if (path.size() < 4 || !std::iswalpha(path[1]) || path[2] != L':' || path[3] != L'/') return false;
        path.erase(0, 1);
        if (path.find(L':', 2) != std::wstring::npos) return false;
    } else {
        const auto slash = path.find(L'/');
        if (slash == std::wstring::npos || path.substr(0, slash).find_first_of(L"@:\\?") != std::wstring::npos ||
            path.substr(0, slash) == L"." || path.substr(0, slash) == L"..") return false;
        path = L"\\\\" + path;
    }
    std::replace(path.begin(), path.end(), L'/', L'\\');
    return true;
}

bool readLocalFile(const std::wstring& url, uint64_t generation, const ArtworkState& state,
                   std::vector<BYTE>& out) {
    std::wstring path;
    if (!fileUrlToPath(url, path)) return false;
    if (cancelled(state, generation)) return false;

    HANDLE file = CreateFileW(path.c_str(), GENERIC_READ,
                              FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                              nullptr, OPEN_EXISTING,
                              FILE_ATTRIBUTE_NORMAL | FILE_FLAG_SEQUENTIAL_SCAN, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    struct HandleGuard {
        HANDLE handle;
        ~HandleGuard() {
            if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
        }
    } guard{file};

    if (GetFileType(file) != FILE_TYPE_DISK) return false;
    LARGE_INTEGER size{};
    if (!GetFileSizeEx(file, &size)) return false;
    if (size.QuadPart <= 0 || size.QuadPart > static_cast<LONGLONG>(kMaxArtworkBytes)) return false;

    out.reserve(static_cast<size_t>(size.QuadPart));
    BYTE buffer[16384];
    for (;;) {
        if (cancelled(state, generation)) return false;
        DWORD read = 0;
        if (!ReadFile(file, buffer, static_cast<DWORD>(sizeof(buffer)), &read, nullptr)) return false;
        if (read == 0) break;
        if (out.size() + read > kMaxArtworkBytes) return false;
        out.insert(out.end(), buffer, buffer + read);
    }
    return !out.empty();
}

struct ParsedUrl {
    std::wstring host;
    std::wstring target;
    INTERNET_PORT port = INTERNET_DEFAULT_HTTPS_PORT;
};

bool parseHttps(const std::wstring& url, ParsedUrl& parsed) {
    if (url.empty() || url.size() > kMaxUrlLength) return false;
    if (!startsWithNoCase(url, L"https://")) return false;
    for (wchar_t ch : url) {
        if (ch <= L' ' || ch == L'\\' || ch == L'\x7f') return false;
    }

    URL_COMPONENTS components{};
    components.dwStructSize = sizeof(components);
    components.dwSchemeLength = static_cast<DWORD>(-1);
    components.dwHostNameLength = static_cast<DWORD>(-1);
    components.dwUrlPathLength = static_cast<DWORD>(-1);
    components.dwExtraInfoLength = static_cast<DWORD>(-1);
    components.dwUserNameLength = static_cast<DWORD>(-1);
    components.dwPasswordLength = static_cast<DWORD>(-1);
    if (!WinHttpCrackUrl(url.c_str(), static_cast<DWORD>(url.size()), 0, &components)) return false;
    if (components.nScheme != INTERNET_SCHEME_HTTPS) return false;
    if (!components.lpszHostName || components.dwHostNameLength == 0) return false;
    if ((components.lpszUserName && components.dwUserNameLength > 0)
        || (components.lpszPassword && components.dwPasswordLength > 0)) {
        return false;
    }

    parsed.host.assign(components.lpszHostName, components.dwHostNameLength);
    parsed.port = components.nPort;
    if (parsed.port == 0) return false;
    parsed.target.clear();
    if (components.lpszUrlPath && components.dwUrlPathLength > 0) {
        parsed.target.assign(components.lpszUrlPath, components.dwUrlPathLength);
    }
    if (components.lpszExtraInfo && components.dwExtraInfoLength > 0) {
        parsed.target.append(components.lpszExtraInfo, components.dwExtraInfoLength);
    }
    size_t hash = parsed.target.find(L'#');
    if (hash != std::wstring::npos) parsed.target.resize(hash);
    if (parsed.target.empty() || parsed.target[0] != L'/') parsed.target.insert(parsed.target.begin(), L'/');
    return true;
}

struct WinHttpHandle {
    HINTERNET handle = nullptr;
    explicit WinHttpHandle(HINTERNET value) : handle(value) {}
    ~WinHttpHandle() {
        if (handle) WinHttpCloseHandle(handle);
    }
    WinHttpHandle(const WinHttpHandle&) = delete;
    WinHttpHandle& operator=(const WinHttpHandle&) = delete;
};

int remainingMs(ULONGLONG deadline) {
    ULONGLONG now = GetTickCount64();
    if (now >= deadline) return 0;
    ULONGLONG remaining = deadline - now;
    return static_cast<int>(remaining > static_cast<ULONGLONG>(kTimeoutMs)
                                ? static_cast<ULONGLONG>(kTimeoutMs)
                                : remaining);
}

bool readLocationHeader(HINTERNET request, std::wstring& location) {
    std::vector<wchar_t> buffer(kMaxUrlLength + 1);
    DWORD bytes = static_cast<DWORD>(buffer.size() * sizeof(wchar_t));
    if (!WinHttpQueryHeaders(request, WINHTTP_QUERY_LOCATION, WINHTTP_HEADER_NAME_BY_INDEX,
                             buffer.data(), &bytes, WINHTTP_NO_HEADER_INDEX)) {
        return false;
    }
    location.assign(buffer.data(), bytes / sizeof(wchar_t));
    if (!location.empty() && location.back() == L'\0') location.pop_back();
    return true;
}

bool fetchHttps(const std::wstring& initialUrl, uint64_t generation, const ArtworkState& state,
                std::vector<BYTE>& out) {
    const ULONGLONG deadline = GetTickCount64() + static_cast<ULONGLONG>(kTimeoutMs);
    WinHttpHandle session(WinHttpOpen(L"LyricsAdapter.TaskbarHost", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                      WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0));
    if (!session.handle) return false;
    // Leave TLS protocol negotiation to Windows. Never follow redirects
    // automatically or send ambient credentials, even on intranet hosts.
    std::wstring url = initialUrl;
    for (int redirects = 0;; ++redirects) {
        if (cancelled(state, generation)) return false;
        ParsedUrl parsed;
        if (!parseHttps(url, parsed)) return false;
        int timeout = remainingMs(deadline);
        if (timeout <= 0) return false;
        WinHttpSetTimeouts(session.handle, timeout, timeout, timeout, timeout);

        std::wstring nextUrl;
        {
            WinHttpHandle connect(WinHttpConnect(session.handle, parsed.host.c_str(), parsed.port, 0));
            if (!connect.handle) return false;
            WinHttpHandle request(WinHttpOpenRequest(connect.handle, L"GET", parsed.target.c_str(),
                                                     nullptr, WINHTTP_NO_REFERER,
                                                     WINHTTP_DEFAULT_ACCEPT_TYPES,
                                                     WINHTTP_FLAG_SECURE));
            if (!request.handle) return false;
            DWORD policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
            DWORD disabled = WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION | WINHTTP_DISABLE_REDIRECTS;
            if (!WinHttpSetOption(request.handle, WINHTTP_OPTION_REDIRECT_POLICY, &policy, sizeof(policy)) ||
                !WinHttpSetOption(request.handle, WINHTTP_OPTION_DISABLE_FEATURE, &disabled, sizeof(disabled))) return false;
            WinHttpAddRequestHeaders(request.handle, L"Accept: image/png,image/jpeg;q=0.9,*/*;q=0.1",
                                     static_cast<DWORD>(-1),
                                     WINHTTP_ADDREQ_FLAG_ADD | WINHTTP_ADDREQ_FLAG_REPLACE);

            timeout = remainingMs(deadline);
            if (timeout <= 0) return false;
            WinHttpSetTimeouts(request.handle, timeout, timeout, timeout, timeout);
            if (!WinHttpSendRequest(request.handle, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                                    WINHTTP_NO_REQUEST_DATA, 0, 0, 0)) {
                return false;
            }
            timeout = remainingMs(deadline);
            if (timeout <= 0) return false;
            WinHttpSetTimeouts(request.handle, timeout, timeout, timeout, timeout);
            if (!WinHttpReceiveResponse(request.handle, nullptr)) return false;

            DWORD status = 0;
            DWORD statusSize = sizeof(status);
            if (!WinHttpQueryHeaders(request.handle,
                                     WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                                     WINHTTP_HEADER_NAME_BY_INDEX, &status, &statusSize,
                                     WINHTTP_NO_HEADER_INDEX)) {
                return false;
            }
            if (status == 301 || status == 302 || status == 303 || status == 307 || status == 308) {
                if (redirects >= kMaxRedirects) return false;
                std::wstring location;
                if (!readLocationHeader(request.handle, location)) return false;
                // Revalidate scheme, authority and length on the next iteration.
                nextUrl = winrt::Windows::Foundation::Uri(url).CombineUri(trim(location)).AbsoluteUri();
            } else {
                if (status < 200 || status >= 300) return false;
                ULONGLONG contentLength = 0;
                DWORD lengthSize = sizeof(contentLength);
                if (WinHttpQueryHeaders(request.handle,
                                        WINHTTP_QUERY_CONTENT_LENGTH | WINHTTP_QUERY_FLAG_NUMBER64,
                                        WINHTTP_HEADER_NAME_BY_INDEX, &contentLength, &lengthSize,
                                        WINHTTP_NO_HEADER_INDEX)
                    && contentLength > kMaxArtworkBytes) {
                    return false;
                }
                out.clear();
                for (;;) {
                    if (cancelled(state, generation)) return false;
                    timeout = remainingMs(deadline);
                    if (timeout <= 0) return false;
                    WinHttpSetTimeouts(request.handle, timeout, timeout, timeout, timeout);
                    BYTE buffer[16384];
                    DWORD read = 0;
                    if (!WinHttpReadData(request.handle, buffer, static_cast<DWORD>(sizeof(buffer)), &read)) {
                        return false;
                    }
                    if (read == 0) break;
                    if (out.size() + read > kMaxArtworkBytes) return false;
                    out.insert(out.end(), buffer, buffer + read);
                }
                return !out.empty();
            }
        }
        url = std::move(nextUrl);
    }
}

ComPtr<IWICBitmap> decodeArtwork(const std::vector<BYTE>& bytes) {
    if (bytes.empty() || bytes.size() > kMaxArtworkBytes) return {};
    ComPtr<IWICImagingFactory> factory;
    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&factory)))) {
        return {};
    }
    ComPtr<IWICStream> stream;
    if (FAILED(factory->CreateStream(&stream))) return {};
    if (FAILED(stream->InitializeFromMemory(const_cast<BYTE*>(bytes.data()),
                                            static_cast<DWORD>(bytes.size())))) {
        return {};
    }
    ComPtr<IWICBitmapDecoder> decoder;
    if (FAILED(factory->CreateDecoderFromStream(stream.Get(), nullptr, WICDecodeMetadataCacheOnDemand,
                                                &decoder))) {
        return {};
    }
    ComPtr<IWICBitmapFrameDecode> frame;
    if (FAILED(decoder->GetFrame(0, &frame))) return {};

    UINT width = 0;
    UINT height = 0;
    if (FAILED(frame->GetSize(&width, &height))) return {};
    if (width == 0 || height == 0 || width > kMaxSourceDimension || height > kMaxSourceDimension) {
        return {};
    }
    if (static_cast<uint64_t>(width) * height > kMaxSourcePixels) return {};

    ComPtr<IWICFormatConverter> converter;
    if (FAILED(factory->CreateFormatConverter(&converter))) return {};
    if (FAILED(converter->Initialize(frame.Get(), GUID_WICPixelFormat32bppPBGRA,
                                     WICBitmapDitherTypeNone, nullptr, 0.0,
                                     WICBitmapPaletteTypeCustom))) {
        return {};
    }

    double scale = 1.0;
    if (width > kMaxOutputSide || height > kMaxOutputSide) {
        scale = static_cast<double>(kMaxOutputSide) / static_cast<double>(std::max(width, height));
    }
    UINT scaledWidth = std::max(1u, static_cast<UINT>(width * scale + 0.5));
    UINT scaledHeight = std::max(1u, static_cast<UINT>(height * scale + 0.5));

    ComPtr<IWICBitmapScaler> scaler;
    if (FAILED(factory->CreateBitmapScaler(&scaler))) return {};
    if (FAILED(scaler->Initialize(converter.Get(), scaledWidth, scaledHeight,
                                  WICBitmapInterpolationModeHighQualityCubic))) {
        return {};
    }
    ComPtr<IWICBitmap> bitmap;
    if (FAILED(factory->CreateBitmapFromSource(scaler.Get(), WICBitmapCacheOnLoad, &bitmap))) return {};
    return bitmap;
}

ComPtr<IWICBitmap> loadArtwork(const std::wstring& source, uint64_t generation,
                               const ArtworkState& state) {
    if (cancelled(state, generation)) return {};
    std::vector<BYTE> bytes;
    bool ok = false;
    if (startsWithNoCase(source, L"file://")) {
        ok = readLocalFile(source, generation, state, bytes);
    } else if (startsWithNoCase(source, L"https://")) {
        ok = fetchHttps(source, generation, state, bytes);
    } else {
        return {};
    }
    if (!ok || bytes.empty() || cancelled(state, generation)) return {};
    ComPtr<IWICBitmap> bitmap = decodeArtwork(bytes);
    if (cancelled(state, generation)) return {};
    return bitmap;
}

void workerMain() {
    if (FAILED(RoInitialize(RO_INIT_MULTITHREADED))) return;
    ArtworkState& shared = state();
    for (;;) {
        std::wstring source;
        uint64_t generation = 0;
        {
            std::unique_lock lock(shared.mutex);
            shared.wake.wait(lock, [&shared] {
                return shared.generation.load(std::memory_order_relaxed) != shared.processedGeneration;
            });
            generation = shared.generation.load(std::memory_order_relaxed);
            source = shared.requestedSource;
            shared.processedGeneration = generation;
        }

        ComPtr<IWICBitmap> bitmap;
        try {
            if (!source.empty()) bitmap = loadArtwork(source, generation, shared);
        } catch (...) {
            bitmap.Reset();
        }

        bool notify = false;
        HWND target = nullptr;
        {
            std::lock_guard lock(shared.mutex);
            if (shared.generation.load(std::memory_order_relaxed) == generation) {
                shared.current = bitmap;
                target = shared.window;
                notify = true;
            }
        }
        if (notify && target && IsWindow(target)) {
            PostMessageW(target, ArtworkReady, 0, 0);
        }
    }
}

} // namespace

void requestArtwork(HWND window, const std::wstring& source) {
    std::wstring trimmed = trim(source);
    if (trimmed.size() > kMaxUrlLength) trimmed.clear();
    ArtworkState& shared = state();
    {
        std::lock_guard lock(shared.mutex);
        if (shared.hasRequested && shared.window == window && shared.requestedSource == trimmed) return;
        shared.current.Reset();
        shared.hasRequested = true;
        shared.window = window;
        shared.requestedSource = std::move(trimmed);
        uint64_t next = shared.generation.load(std::memory_order_relaxed) + 1;
        shared.generation.store(next, std::memory_order_relaxed);
        if (!shared.workerStarted) {
            try {
                std::thread(workerMain).detach();
                shared.workerStarted = true;
            } catch (...) {
                shared.current.Reset();
            }
        }
    }
    shared.wake.notify_one();
}

ComPtr<IWICBitmap> currentArtwork() {
    ArtworkState& shared = state();
    std::lock_guard lock(shared.mutex);
    return shared.current;
}

} // namespace taskbar
