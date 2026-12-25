#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#include "lae_shm_frame.h"

namespace {

constexpr int kHeaderH = 36;
constexpr int kSidebarW = 48;
constexpr int kInitViewW = 1280;
constexpr int kInitViewH = 720;
constexpr UINT kMsgChildExited = WM_APP + 1;

std::wstring getPipeName(int index) {
    wchar_t buf[128] = {};
    lae_shm_format_ctrl_pipe_name(buf, 128, index);
    return buf;
}

bool sendPipeLine(int index, const std::string& line, std::string& replyOut, double& rttMs) {
    std::wstring pipeName = getPipeName(index);
    auto t0 = std::chrono::steady_clock::now();
    HANDLE hPipe = CreateFileW(pipeName.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                               OPEN_EXISTING, 0, nullptr);
    if (hPipe == INVALID_HANDLE_VALUE) {
        return false;
    }

    std::string payload = line;
    if (payload.empty() || payload.back() != '\n') {
        payload.push_back('\n');
    }
    DWORD written = 0;
    BOOL ok = WriteFile(hPipe, payload.data(), static_cast<DWORD>(payload.size()), &written,
                        nullptr);
    if (!ok || written != static_cast<DWORD>(payload.size())) {
        CloseHandle(hPipe);
        return false;
    }

    replyOut.clear();
    char ch = 0;
    DWORD readBytes = 0;
    while (replyOut.size() < 4096) {
        if (!ReadFile(hPipe, &ch, 1, &readBytes, nullptr) || readBytes == 0) {
            break;
        }
        if (ch == '\n') {
            break;
        }
        replyOut.push_back(ch);
    }
    CloseHandle(hPipe);
    auto t1 = std::chrono::steady_clock::now();
    rttMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
    return !replyOut.empty();
}

std::string jsonEscape(const std::wstring& ws) {
    int utf8Len = WideCharToMultiByte(CP_UTF8, 0, ws.c_str(), -1, nullptr, 0, nullptr, nullptr);
    if (utf8Len <= 1) {
        return "";
    }
    std::string utf8(static_cast<size_t>(utf8Len - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, ws.c_str(), -1, utf8.data(), utf8Len, nullptr, nullptr);
    std::string out;
    out.reserve(utf8.size() + 8);
    for (char c : utf8) {
        if (c == '\\' || c == '"') {
            out.push_back('\\');
        }
        out.push_back(c);
    }
    return out;
}

int runPipeTest(int index, bool doTap, int tapX, int tapY, bool getKeymap,
                const std::wstring& loadKeymapPath) {
    std::string reply;
    double rtt = 0.0;
    if (getKeymap) {
        if (!sendPipeLine(index, R"({"cmd":"get_keymap"})", reply, rtt)) {
            std::fprintf(stderr, "[FAIL] get_keymap failed (%lu)\n", GetLastError());
            return 1;
        }
        std::printf("[PASS] get_keymap (%.3f ms): %s\n", rtt, reply.c_str());
        return 0;
    }
    if (!loadKeymapPath.empty()) {
        std::string cmd =
            std::string(R"({"cmd":"load_keymap","path":")") + jsonEscape(loadKeymapPath) + "\"}";
        if (!sendPipeLine(index, cmd, reply, rtt)) {
            std::fprintf(stderr, "[FAIL] load_keymap failed (%lu)\n", GetLastError());
            return 1;
        }
        std::printf("[PASS] load_keymap (%.3f ms): %s\n", rtt, reply.c_str());
        return reply.find("\"ok\":true") != std::string::npos ? 0 : 1;
    }
    if (!sendPipeLine(index, R"({"cmd":"status"})", reply, rtt)) {
        std::fprintf(stderr, "[FAIL] Failed to connect to \\\\.\\pipe\\lae-ctrl-%d (%lu)\n", index,
                     GetLastError());
        return 1;
    }
    std::printf("[PASS] status (%.3f ms): %s\n", rtt, reply.c_str());

    if (doTap) {
        char td[128] = {};
        std::snprintf(td, sizeof(td), "{\"cmd\":\"touch_down\",\"slot\":8,\"x\":%d,\"y\":%d}",
                      tapX, tapY);
        if (!sendPipeLine(index, td, reply, rtt)) {
            std::fprintf(stderr, "[FAIL] touch_down failed\n");
            return 1;
        }
        std::printf("[PASS] touch_down (%.3f ms): %s\n", rtt, reply.c_str());
        Sleep(40);
        if (!sendPipeLine(index, R"({"cmd":"touch_up","slot":8})", reply, rtt)) {
            std::fprintf(stderr, "[FAIL] touch_up failed\n");
            return 1;
        }
        std::printf("[PASS] touch_up (%.3f ms): %s\n", rtt, reply.c_str());
    }
    return 0;
}

struct EmbedState {
    int index = 0;
    PROCESS_INFORMATION childPi = {};
    bool shuttingDown = false;
};

void syncChildRect(HWND hwnd, int index) {
    RECT rc = {};
    if (!GetClientRect(hwnd, &rc)) {
        return;
    }
    int cw = rc.right - rc.left;
    int ch = rc.bottom - rc.top;
    int vw = cw - kSidebarW;
    int vh = ch - kHeaderH;
    if (vw < 1 || vh < 1) {
        return;
    }
    char cmd[128] = {};
    std::snprintf(cmd, sizeof(cmd),
                  "{\"cmd\":\"set_rect\",\"x\":0,\"y\":%d,\"w\":%d,\"h\":%d,\"show\":true}",
                  kHeaderH, vw, vh);
    std::string reply;
    double rtt = 0.0;
    sendPipeLine(index, cmd, reply, rtt);
}

LRESULT CALLBACK embedWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    auto* state = reinterpret_cast<EmbedState*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    switch (msg) {
        case WM_CREATE: {
            auto* cs = reinterpret_cast<CREATESTRUCTW*>(lParam);
            SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
            return 0;
        }
        case WM_PAINT: {
            PAINTSTRUCT ps = {};
            HDC hdc = BeginPaint(hwnd, &ps);
            RECT rc = {};
            GetClientRect(hwnd, &rc);
            HBRUSH bgBrush = CreateSolidBrush(RGB(28, 30, 36));
            FillRect(hdc, &rc, bgBrush);
            DeleteObject(bgBrush);

            RECT header = {0, 0, rc.right, kHeaderH};
            HBRUSH hBrush = CreateSolidBrush(RGB(40, 44, 52));
            FillRect(hdc, &header, hBrush);
            DeleteObject(hBrush);

            SetBkMode(hdc, TRANSPARENT);
            SetTextColor(hdc, RGB(230, 234, 242));
            DrawTextW(hdc, L"  LongAndroidEmu M5.2 Embed Host Test  (header=36px, sidebar=48px)",
                      -1, &header, DT_LEFT | DT_VCENTER | DT_SINGLELINE);

            RECT sidebar = {rc.right - kSidebarW, kHeaderH, rc.right, rc.bottom};
            HBRUSH sBrush = CreateSolidBrush(RGB(34, 38, 46));
            FillRect(hdc, &sidebar, sBrush);
            DeleteObject(sBrush);

            EndPaint(hwnd, &ps);
            return 0;
        }
        case WM_SIZE:
            if (state && wParam != SIZE_MINIMIZED) {
                syncChildRect(hwnd, state->index);
            }
            return 0;
        case WM_CLOSE:
            if (state && !state->shuttingDown) {
                state->shuttingDown = true;
                SetWindowTextW(hwnd, L"LAE M5.2 Embed Test Host - Shutting down...");
                std::string reply;
                double rtt = 0.0;
                bool sent = sendPipeLine(state->index, R"({"cmd":"shutdown"})", reply, rtt);
                std::printf("[INFO] Sent shutdown command to instance %d (ok=%d)\n", state->index,
                            sent ? 1 : 0);
                // Keep parent HWND alive while Android performs graceful ACPI S5 shutdown.
                HANDLE hProc = nullptr;
                if (state->childPi.hProcess &&
                    DuplicateHandle(GetCurrentProcess(), state->childPi.hProcess,
                                    GetCurrentProcess(), &hProc, SYNCHRONIZE, FALSE, 0)) {
                    std::thread([hwnd, hProc]() {
                        WaitForSingleObject(hProc, 30000);
                        CloseHandle(hProc);
                        PostMessageW(hwnd, kMsgChildExited, 0, 0);
                    }).detach();
                    return 0;
                }
            }
            // Second close click (or no duplicated child handle) force-closes host window.
            DestroyWindow(hwnd);
            return 0;
        case kMsgChildExited:
            DestroyWindow(hwnd);
            return 0;
        case WM_DESTROY:
            PostQuitMessage(0);
            return 0;
        default:
            return DefWindowProcW(hwnd, msg, wParam, lParam);
    }
}

int runEmbedHost(int index, const std::wstring& command) {
    if (command.empty()) {
        std::fprintf(stderr, "[FAIL] --embed requires --cmd \"<launch command>\"\n");
        return 2;
    }

    WNDCLASSEXW wc = {};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = embedWndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = L"LAE_EMBED_HOST_TEST";
    RegisterClassExW(&wc);

    RECT wr = {0, 0, kInitViewW + kSidebarW, kInitViewH + kHeaderH};
    AdjustWindowRectEx(&wr, WS_OVERLAPPEDWINDOW, FALSE, 0);

    EmbedState state;
    state.index = index;
    HWND hwnd = CreateWindowExW(0, wc.lpszClassName, L"LAE M5.2 Embed Test Host",
                                WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN | WS_VISIBLE,
                                CW_USEDEFAULT, CW_USEDEFAULT, wr.right - wr.left,
                                wr.bottom - wr.top, nullptr, nullptr, wc.hInstance, &state);
    if (!hwnd) {
        std::fprintf(stderr, "[FAIL] CreateWindowExW failed (%lu)\n", GetLastError());
        return 1;
    }

    wchar_t hwndBuf[64] = {};
    swprintf_s(hwndBuf, L"0x%llX", static_cast<unsigned long long>(reinterpret_cast<uintptr_t>(hwnd)));
    wchar_t rectBuf[64] = {};
    swprintf_s(rectBuf, L"0,%d,%d,%d", kHeaderH, kInitViewW, kInitViewH);
    wchar_t idBuf[32] = {};
    swprintf_s(idBuf, L"%d", index);

    SetEnvironmentVariableW(L"LAE_INSTANCE_ID", idBuf);
    SetEnvironmentVariableW(L"LAE_PARENT_HWND", hwndBuf);
    SetEnvironmentVariableW(L"LAE_CHILD_RECT", rectBuf);

    std::fwprintf(stdout, L"[INFO] Host HWND=%s LAE_CHILD_RECT=%s\n", hwndBuf, rectBuf);
    std::fwprintf(stdout, L"[INFO] Launching: %s\n", command.c_str());

    std::vector<wchar_t> cmdLine(command.begin(), command.end());
    cmdLine.push_back(L'\0');
    STARTUPINFOW si = {};
    si.cb = sizeof(si);
    if (!CreateProcessW(nullptr, cmdLine.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si,
                        &state.childPi)) {
        std::fprintf(stderr, "[FAIL] CreateProcessW failed (%lu)\n", GetLastError());
        DestroyWindow(hwnd);
        return 1;
    }

    MSG msg = {};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    if (state.childPi.hProcess) {
        WaitForSingleObject(state.childPi.hProcess, 10000);
        CloseHandle(state.childPi.hProcess);
        CloseHandle(state.childPi.hThread);
    }
    return 0;
}

}  // namespace

void enableDpiAwareness() {
    HMODULE user32 = GetModuleHandleW(L"user32.dll");
    if (user32) {
        using FnSetDpiCtx = BOOL(WINAPI*)(HANDLE);
        auto setCtx = reinterpret_cast<FnSetDpiCtx>(
            GetProcAddress(user32, "SetProcessDpiAwarenessContext"));
        // DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2 = (DPI_AWARENESS_CONTEXT)-4
        if (setCtx && setCtx(reinterpret_cast<HANDLE>(static_cast<intptr_t>(-4)))) {
            return;
        }
    }
    SetProcessDPIAware();
}

int wmain(int argc, wchar_t** argv) {
    enableDpiAwareness();
    bool pipeTest = false;
    bool embed = false;
    bool doTap = false;
    bool getKeymap = false;
    int index = 0;
    int tapX = 0;
    int tapY = 0;
    std::wstring cmd;
    std::wstring loadKeymapPath;

    for (int i = 1; i < argc; ++i) {
        std::wstring arg = argv[i];
        if (arg == L"--pipe-test") {
            pipeTest = true;
        } else if (arg == L"--embed") {
            embed = true;
        } else if (arg == L"--get-keymap") {
            pipeTest = true;
            getKeymap = true;
        } else if (arg == L"--load-keymap" && i + 1 < argc) {
            pipeTest = true;
            loadKeymapPath = argv[++i];
        } else if (arg == L"--index" && i + 1 < argc) {
            index = _wtoi(argv[++i]);
        } else if (arg == L"--tap" && i + 2 < argc) {
            doTap = true;
            tapX = _wtoi(argv[++i]);
            tapY = _wtoi(argv[++i]);
        } else if (arg == L"--cmd" && i + 1 < argc) {
            cmd = argv[++i];
        } else {
            std::fwprintf(
                stderr,
                L"Usage:\n"
                L"  lae_embed_test.exe --pipe-test [--index N] [--tap X Y]\n"
                L"  lae_embed_test.exe --get-keymap [--index N]\n"
                L"  lae_embed_test.exe --load-keymap PATH [--index N]\n"
                L"  lae_embed_test.exe --embed [--index N] --cmd \"<launch command>\"\n");
            return 2;
        }
    }

    if (pipeTest) {
        return runPipeTest(index, doTap, tapX, tapY, getKeymap, loadKeymapPath);
    }
    if (embed) {
        return runEmbedHost(index, cmd);
    }
    std::fwprintf(stderr, L"Specify --pipe-test or --embed\n");
    return 2;
}
