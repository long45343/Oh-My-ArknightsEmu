#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

#include "external_renderer_ipc.h"
#include "lae_shm_frame.h"

namespace {

using FnConnect = decltype(&nemu_connect);
using FnDisconnect = decltype(&nemu_disconnect);
using FnGetDisplayId = decltype(&nemu_get_display_id);
using FnCaptureDisplay = decltype(&nemu_capture_display);
using FnInputText = decltype(&nemu_input_text);
using FnTouchDown = decltype(&nemu_input_event_touch_down);
using FnTouchUp = decltype(&nemu_input_event_touch_up);
using FnKeyDown = decltype(&nemu_input_event_key_down);
using FnKeyUp = decltype(&nemu_input_event_key_up);
using FnFingerDown = decltype(&nemu_input_event_finger_touch_down);
using FnFingerUp = decltype(&nemu_input_event_finger_touch_up);

struct IpcApi {
    HMODULE mod = nullptr;
    FnConnect connect = nullptr;
    FnDisconnect disconnect = nullptr;
    FnGetDisplayId get_display_id = nullptr;
    FnCaptureDisplay capture_display = nullptr;
    FnInputText input_text = nullptr;
    FnTouchDown touch_down = nullptr;
    FnTouchUp touch_up = nullptr;
    FnKeyDown key_down = nullptr;
    FnKeyUp key_up = nullptr;
    FnFingerDown finger_down = nullptr;
    FnFingerUp finger_up = nullptr;

    ~IpcApi() {
        if (mod) {
            FreeLibrary(mod);
        }
    }
};

template <typename T>
bool loadSym(HMODULE mod, const char* name, T& out) {
    FARPROC p = GetProcAddress(mod, name);
    if (!p) {
        std::fprintf(stderr, "[FAIL] Missing export: %s\n", name);
        return false;
    }
    out = reinterpret_cast<T>(p);
    return true;
}

bool loadApi(const std::wstring& dllPath, IpcApi& api) {
    api.mod = LoadLibraryW(dllPath.c_str());
    if (!api.mod) {
        std::fwprintf(stderr, L"[FAIL] LoadLibraryW failed (%lu): %s\n", GetLastError(),
                      dllPath.c_str());
        return false;
    }
    bool ok = true;
    ok &= loadSym(api.mod, "nemu_connect", api.connect);
    ok &= loadSym(api.mod, "nemu_disconnect", api.disconnect);
    ok &= loadSym(api.mod, "nemu_get_display_id", api.get_display_id);
    ok &= loadSym(api.mod, "nemu_capture_display", api.capture_display);
    ok &= loadSym(api.mod, "nemu_input_text", api.input_text);
    ok &= loadSym(api.mod, "nemu_input_event_touch_down", api.touch_down);
    ok &= loadSym(api.mod, "nemu_input_event_touch_up", api.touch_up);
    ok &= loadSym(api.mod, "nemu_input_event_key_down", api.key_down);
    ok &= loadSym(api.mod, "nemu_input_event_key_up", api.key_up);
    ok &= loadSym(api.mod, "nemu_input_event_finger_touch_down", api.finger_down);
    ok &= loadSym(api.mod, "nemu_input_event_finger_touch_up", api.finger_up);
    return ok;
}

void writePattern(uint8_t* dst, uint32_t w, uint32_t h, uint8_t seed) {
    for (uint32_t y = 0; y < h; ++y) {
        uint8_t* row = dst + static_cast<size_t>(y) * w * 4;
        for (uint32_t x = 0; x < w; ++x) {
            row[x * 4 + 0] = static_cast<uint8_t>((x + seed) & 0xFF);
            row[x * 4 + 1] = static_cast<uint8_t>((y + seed * 3) & 0xFF);
            row[x * 4 + 2] = static_cast<uint8_t>((x ^ y ^ seed) & 0xFF);
            row[x * 4 + 3] = 255;
        }
    }
}

void printLatencyStats(const char* label, std::vector<double>& ms) {
    if (ms.empty()) {
        return;
    }
    std::sort(ms.begin(), ms.end());
    double sum = 0.0;
    for (double v : ms) {
        sum += v;
    }
    double avg = sum / static_cast<double>(ms.size());
    size_t p95Idx = static_cast<size_t>(0.95 * static_cast<double>(ms.size() - 1));
    std::printf("[STAT] %s: n=%zu min=%.3f ms avg=%.3f ms p95=%.3f ms max=%.3f ms\n", label,
                ms.size(), ms.front(), avg, ms[p95Idx], ms.back());
}

bool writeBmp24FromRgbaGL(const std::wstring& path, int w, int h, const uint8_t* rgbaBottomUp) {
    int rowBytes = ((w * 3) + 3) & ~3;
    uint32_t pixelBytes = static_cast<uint32_t>(rowBytes) * static_cast<uint32_t>(h);
    BITMAPFILEHEADER bfh = {};
    bfh.bfType = 0x4D42;  // "BM"
    bfh.bfOffBits = sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER);
    bfh.bfSize = bfh.bfOffBits + pixelBytes;

    BITMAPINFOHEADER bih = {};
    bih.biSize = sizeof(BITMAPINFOHEADER);
    bih.biWidth = w;
    bih.biHeight = h;  // Positive height = bottom-up DIB, matches OpenGL row order directly.
    bih.biPlanes = 1;
    bih.biBitCount = 24;
    bih.biCompression = BI_RGB;
    bih.biSizeImage = pixelBytes;

    HANDLE f = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                           FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) {
        return false;
    }

    DWORD written = 0;
    BOOL ok = WriteFile(f, &bfh, sizeof(bfh), &written, nullptr) &&
              WriteFile(f, &bih, sizeof(bih), &written, nullptr);

    std::vector<uint8_t> rowBuf(static_cast<size_t>(rowBytes), 0);
    for (int y = 0; ok && y < h; ++y) {
        const uint8_t* src = rgbaBottomUp + static_cast<size_t>(y) * static_cast<size_t>(w) * 4;
        for (int x = 0; x < w; ++x) {
            rowBuf[static_cast<size_t>(x) * 3 + 0] = src[static_cast<size_t>(x) * 4 + 2];  // B
            rowBuf[static_cast<size_t>(x) * 3 + 1] = src[static_cast<size_t>(x) * 4 + 1];  // G
            rowBuf[static_cast<size_t>(x) * 3 + 2] = src[static_cast<size_t>(x) * 4 + 0];  // R
        }
        ok = WriteFile(f, rowBuf.data(), static_cast<DWORD>(rowBytes), &written, nullptr);
    }

    CloseHandle(f);
    return ok != FALSE;
}

bool verifyBottomUpMatchesTopDown(const uint8_t* actualBottomUp, const uint8_t* expectedTopDown,
                                  uint32_t w, uint32_t h) {
    const size_t rowBytes = static_cast<size_t>(w) * 4u;
    for (uint32_t y = 0; y < h; ++y) {
        if (std::memcmp(actualBottomUp + static_cast<size_t>(y) * rowBytes,
                        expectedTopDown + static_cast<size_t>(h - 1u - y) * rowBytes,
                        rowBytes) != 0) {
            return false;
        }
    }
    return true;
}

int runSelfTest(const IpcApi& api) {
    constexpr int kTestIdx = 99;
    constexpr uint32_t kW = 1600;
    constexpr uint32_t kH = 900;
    constexpr size_t kFrameBytes = static_cast<size_t>(kW) * kH * 4;

    wchar_t mapName[128] = {};
    wchar_t reqName[128] = {};
    wchar_t ackName[128] = {};
    lae_shm_format_map_name(mapName, 128, kTestIdx);
    lae_shm_format_req_event_name(reqName, 128, kTestIdx);
    lae_shm_format_ack_event_name(ackName, 128, kTestIdx);

    DWORD hi = static_cast<DWORD>(LAE_SHM_TOTAL_BYTES >> 32);
    DWORD lo = static_cast<DWORD>(LAE_SHM_TOTAL_BYTES & 0xFFFFFFFFull);
    HANDLE hMap = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE, hi, lo, mapName);
    if (!hMap) {
        std::fprintf(stderr, "[FAIL] CreateFileMappingW failed (%lu)\n", GetLastError());
        return 1;
    }
    auto* hdr = reinterpret_cast<LaeShmHeader*>(
        MapViewOfFile(hMap, FILE_MAP_ALL_ACCESS, 0, 0, static_cast<SIZE_T>(LAE_SHM_TOTAL_BYTES)));
    if (!hdr) {
        CloseHandle(hMap);
        return 1;
    }

    HANDLE hReq = CreateEventW(nullptr, FALSE, FALSE, reqName);
    HANDLE hAck = CreateEventW(nullptr, FALSE, FALSE, ackName);
    HANDLE hStop = CreateEventW(nullptr, TRUE, FALSE, nullptr);

    std::memset(hdr, 0, LAE_SHM_HEADER_BYTES);
    hdr->magic = LAE_SHM_MAGIC;
    hdr->version = LAE_SHM_VERSION;
    hdr->header_bytes = LAE_SHM_HEADER_BYTES;
    hdr->slot_bytes = LAE_SHM_SLOT_BYTES;
    hdr->producer_pid = GetCurrentProcessId();
    hdr->latest_width = kW;
    hdr->latest_height = kH;

    // Seed slot 0 with pattern seed=17.
    std::vector<uint8_t> expected0(kFrameBytes);
    writePattern(expected0.data(), kW, kH, 17);
    std::memcpy(lae_shm_slot_ptr(hdr, 0), expected0.data(), kFrameBytes);
    hdr->slots[0].width = kW;
    hdr->slots[0].height = kH;
    hdr->slots[0].stride = kW * 4;
    hdr->slots[0].format = LAE_SHM_FORMAT_RGBA8888_GL;
    hdr->slots[0].post_seq = 1;
    hdr->slots[0].timestamp_ms = GetTickCount64();
    MemoryBarrier();
    hdr->slots[0].frame_seq = 1;
    MemoryBarrier();
    hdr->active_slot = 0;
    hdr->posted_frame_seq = 1;
    hdr->exported_post_seq = 1;
    hdr->frame_seq = 1;

    int rc = 0;
    int handle = api.connect(L"E:\\dummy", kTestIdx);
    if (handle <= 0) {
        std::fprintf(stderr, "[FAIL] nemu_connect returned %d\n", handle);
        rc = 1;
    } else {
        std::printf("[PASS] nemu_connect handle=%d\n", handle);
    }

    int dispId = -1;
    if (rc == 0) {
        dispId = api.get_display_id(handle, "default", 0);
        if (dispId != 0) {
            std::fprintf(stderr, "[FAIL] nemu_get_display_id returned %d\n", dispId);
            rc = 1;
        } else {
            std::printf("[PASS] nemu_get_display_id=%d\n", dispId);
        }
    }

    int w = 0;
    int h = 0;
    if (rc == 0) {
        int probe = api.capture_display(handle, 0, 0, &w, &h, nullptr);
        if (probe != 0 || w != static_cast<int>(kW) || h != static_cast<int>(kH)) {
            std::fprintf(stderr, "[FAIL] probe ret=%d w=%d h=%d\n", probe, w, h);
            rc = 1;
        } else {
            std::printf("[PASS] resolution probe=%dx%d\n", w, h);
        }
    }

    std::vector<uint8_t> buf(kFrameBytes);
    if (rc == 0) {
        std::vector<double> samples;
        samples.reserve(100);
        for (int i = 0; i < 100; ++i) {
            auto t0 = std::chrono::steady_clock::now();
            int cap = api.capture_display(handle, 0, static_cast<int>(buf.size()), &w, &h,
                                          buf.data());
            auto t1 = std::chrono::steady_clock::now();
            if (cap != 0 || w != static_cast<int>(kW) || h != static_cast<int>(kH)) {
                std::fprintf(stderr, "[FAIL] capture[%d] ret=%d\n", i, cap);
                rc = 1;
                break;
            }
            samples.push_back(std::chrono::duration<double, std::milli>(t1 - t0).count());
        }
        if (rc == 0) {
            if (!verifyBottomUpMatchesTopDown(buf.data(), expected0.data(), kW, kH)) {
                std::fprintf(stderr, "[FAIL] captured pixels mismatch expected flipped slot 0\n");
                rc = 1;
            } else {
                std::printf("[PASS] 100x capture exact pixel match (bottom-up for MAA)\n");
                printLatencyStats("self-test 1600x900 RGBA copy+flip", samples);
            }
        }
    }

    // Test static-screen wakeup event (posted_frame_seq > exported_post_seq).
    if (rc == 0) {
        std::vector<uint8_t> expected1(kFrameBytes);
        writePattern(expected1.data(), kW, kH, 91);
        std::atomic<bool> served{false};

        InterlockedIncrement64(reinterpret_cast<volatile LONG64*>(&hdr->posted_frame_seq));

        std::thread mockProducer([&]() {
            HANDLE waits[2] = {hStop, hReq};
            DWORD wr = WaitForMultipleObjects(2, waits, FALSE, 2000);
            if (wr == WAIT_OBJECT_0 + 1) {
                uint32_t nextSlot = (hdr->active_slot + 1u) & 1u;
                std::memcpy(lae_shm_slot_ptr(hdr, nextSlot), expected1.data(), kFrameBytes);
                hdr->slots[nextSlot].width = kW;
                hdr->slots[nextSlot].height = kH;
                hdr->slots[nextSlot].stride = kW * 4;
                hdr->slots[nextSlot].format = LAE_SHM_FORMAT_RGBA8888_GL;
                hdr->slots[nextSlot].post_seq = hdr->posted_frame_seq;
                hdr->slots[nextSlot].timestamp_ms = GetTickCount64();
                MemoryBarrier();
                uint64_t newSeq = hdr->frame_seq + 1;
                hdr->slots[nextSlot].frame_seq = newSeq;
                MemoryBarrier();
                hdr->active_slot = nextSlot;
                hdr->exported_post_seq = hdr->posted_frame_seq;
                hdr->frame_seq = newSeq;
                hdr->handled_request_seq = hdr->request_seq;
                served = true;
                SetEvent(hAck);
            }
        });

        auto t0 = std::chrono::steady_clock::now();
        int cap =
            api.capture_display(handle, 0, static_cast<int>(buf.size()), &w, &h, buf.data());
        auto t1 = std::chrono::steady_clock::now();
        SetEvent(hStop);
        mockProducer.join();

        double wakeMs = std::chrono::duration<double, std::milli>(t1 - t0).count();
        if (cap != 0 || !served ||
            !verifyBottomUpMatchesTopDown(buf.data(), expected1.data(), kW, kH)) {
            std::fprintf(stderr, "[FAIL] wakeup test cap=%d served=%d\n", cap, served ? 1 : 0);
            rc = 1;
        } else {
            std::printf("[PASS] static-screen wakeup event served slot 1 in %.3f ms\n", wakeMs);
        }
    }

    // Test Named Pipe touch/key injection forwarding through external_renderer_ipc.dll.
    if (rc == 0) {
        wchar_t pipeName[128] = {};
        lae_shm_format_ctrl_pipe_name(pipeName, 128, kTestIdx);
        HANDLE hPipe = CreateNamedPipeW(pipeName, PIPE_ACCESS_DUPLEX,
                                        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT, 1, 4096,
                                        4096, 0, nullptr);
        if (hPipe == INVALID_HANDLE_VALUE) {
            std::fprintf(stderr, "[FAIL] CreateNamedPipeW failed (%lu)\n", GetLastError());
            rc = 1;
        } else {
            std::vector<std::string> received;
            std::thread pipeServer([&]() {
                BOOL ok = ConnectNamedPipe(hPipe, nullptr) ||
                          GetLastError() == ERROR_PIPE_CONNECTED;
                if (!ok) {
                    CloseHandle(hPipe);
                    return;
                }
                std::string pending;
                char chunk[1024];
                while (true) {
                    DWORD n = 0;
                    if (!ReadFile(hPipe, chunk, sizeof(chunk), &n, nullptr) || n == 0) {
                        break;
                    }
                    pending.append(chunk, n);
                    size_t nl = std::string::npos;
                    while ((nl = pending.find('\n')) != std::string::npos) {
                        std::string line = pending.substr(0, nl);
                        pending.erase(0, nl + 1);
                        if (!line.empty()) {
                            received.push_back(line);
                            const char* reply = "{\"ok\":true}\n";
                            DWORD written = 0;
                            WriteFile(hPipe, reply, static_cast<DWORD>(std::strlen(reply)),
                                      &written, nullptr);
                            FlushFileBuffers(hPipe);
                        }
                    }
                }
                DisconnectNamedPipe(hPipe);
                CloseHandle(hPipe);
            });

            int r1 = api.touch_down(handle, 0, 111, 222);
            int r2 = api.touch_up(handle, 0);
            int r3 = api.finger_down(handle, 0, 3, 333, 444);
            int r4 = api.finger_up(handle, 0, 3);
            int r5 = api.key_down(handle, 0, 57);
            int r6 = api.key_up(handle, 0, 57);

            // Disconnect closes client pipe handle, allowing mock pipeServer to exit cleanly.
            api.disconnect(handle);
            handle = 0;
            pipeServer.join();

            const std::vector<std::string> expected = {
                R"({"cmd":"touch_down","slot":8,"x":111,"y":222})",
                R"({"cmd":"touch_up","slot":8})",
                R"({"cmd":"touch_down","slot":10,"x":333,"y":444})",
                R"({"cmd":"touch_up","slot":10})",
                R"({"cmd":"key","code":57,"down":true})",
                R"({"cmd":"key","code":57,"down":false})",
            };

            if (r1 != 0 || r2 != 0 || r3 != 0 || r4 != 0 || r5 != 0 || r6 != 0 ||
                received != expected) {
                std::fprintf(stderr,
                             "[FAIL] pipe input test ret=[%d,%d,%d,%d,%d,%d] count=%zu\n", r1, r2,
                             r3, r4, r5, r6, received.size());
                for (size_t i = 0; i < received.size(); ++i) {
                    std::fprintf(stderr, "  got[%zu]=%s\n", i, received[i].c_str());
                }
                rc = 1;
            } else {
                std::printf("[PASS] 6x Named Pipe touch/key IPC commands verified\n");
            }
        }
    }

    if (handle > 0) {
        api.disconnect(handle);
        std::printf("[PASS] nemu_disconnect\n");
    } else if (rc == 0) {
        std::printf("[PASS] nemu_disconnect\n");
    }

    UnmapViewOfFile(hdr);
    CloseHandle(hMap);
    if (hReq) CloseHandle(hReq);
    if (hAck) CloseHandle(hAck);
    if (hStop) CloseHandle(hStop);

    if (rc == 0) {
        std::printf("[OK] M5.1 self-test PASSED (all 11 exports verified)\n");
    }
    return rc;
}

int runLiveBench(const IpcApi& api, int index, int frames, const std::wstring& dumpPath) {
    wchar_t mapName[128] = {};
    lae_shm_format_map_name(mapName, 128, index);

    int handle = api.connect(L"", index);
    if (handle <= 0) {
        std::fwprintf(stderr, L"[FAIL] nemu_connect(index=%d) failed. Is the emulator running?\n",
                      index);
        return 1;
    }

    int w = 0;
    int h = 0;
    int probe = api.capture_display(handle, 0, 0, &w, &h, nullptr);
    if (probe != 0 || w <= 0 || h <= 0) {
        std::fprintf(stderr, "[FAIL] resolution probe failed: ret=%d w=%d h=%d\n", probe, w, h);
        api.disconnect(handle);
        return 1;
    }

    std::printf("[INFO] Connected index=%d handle=%d resolution=%dx%d frames=%d\n", index, handle,
                w, h, frames);

    size_t bufSize = static_cast<size_t>(w) * static_cast<size_t>(h) * 4;
    std::vector<uint8_t> buf(bufSize);

    // Peek SHM frame_seq delta for reporting (match DLL's port-6520 fallback resolution).
    uint64_t seqStart = 0;
    uint64_t seqEnd = 0;
    HANDLE hMap = nullptr;
    int roCandidates[3] = {index, -1, -1};
    int roCount = 1;
    if (index >= 482 && index < 514) {
        roCandidates[roCount++] = index - 482;
    }
    if (index != 0) {
        roCandidates[roCount++] = 0;
    }
    for (int i = 0; i < roCount && !hMap; ++i) {
        wchar_t candName[128] = {};
        if (lae_shm_format_map_name(candName, 128, roCandidates[i]) >= 0) {
            hMap = OpenFileMappingW(FILE_MAP_READ, FALSE, candName);
        }
    }
    LaeShmHeader* roHdr = nullptr;
    if (hMap) {
        roHdr = reinterpret_cast<LaeShmHeader*>(
            MapViewOfFile(hMap, FILE_MAP_READ, 0, 0, LAE_SHM_HEADER_BYTES));
        if (roHdr) {
            seqStart = roHdr->frame_seq;
        }
    }

    // Warm-up 1 frame to activate SHM export if idle.
    int warmRet = api.capture_display(handle, 0, static_cast<int>(bufSize), &w, &h, buf.data());
    if (warmRet != 0) {
        std::fprintf(stderr, "[FAIL] warm-up capture failed: ret=%d\n", warmRet);
        if (roHdr) UnmapViewOfFile(roHdr);
        if (hMap) CloseHandle(hMap);
        api.disconnect(handle);
        return 1;
    }

    std::vector<double> samples;
    samples.reserve(static_cast<size_t>(frames));
    for (int i = 0; i < frames; ++i) {
        auto t0 = std::chrono::steady_clock::now();
        int ret = api.capture_display(handle, 0, static_cast<int>(bufSize), &w, &h, buf.data());
        auto t1 = std::chrono::steady_clock::now();
        if (ret != 0) {
            std::fprintf(stderr, "[FAIL] capture[%d] failed: ret=%d\n", i, ret);
            break;
        }
        samples.push_back(std::chrono::duration<double, std::milli>(t1 - t0).count());
    }

    if (roHdr) {
        seqEnd = roHdr->frame_seq;
        UnmapViewOfFile(roHdr);
    }
    if (hMap) {
        CloseHandle(hMap);
    }

    printLatencyStats("live capture", samples);
    std::printf("[INFO] exported frame_seq delta: %llu -> %llu (+%llu)\n",
                static_cast<unsigned long long>(seqStart), static_cast<unsigned long long>(seqEnd),
                static_cast<unsigned long long>(seqEnd - seqStart));

    size_t totalPixels = static_cast<size_t>(w) * static_cast<size_t>(h);
    size_t nonBlack = 0;
    for (size_t i = 0; i < totalPixels; ++i) {
        if (buf[i * 4 + 0] != 0 || buf[i * 4 + 1] != 0 || buf[i * 4 + 2] != 0) {
            nonBlack++;
        }
    }
    double nonBlackPct =
        totalPixels > 0 ? (100.0 * static_cast<double>(nonBlack) / static_cast<double>(totalPixels))
                        : 0.0;
    std::printf("[INFO] non-black pixels: %.2f%% (%zu / %zu)\n", nonBlackPct, nonBlack, totalPixels);

    if (!dumpPath.empty()) {
        if (writeBmp24FromRgbaGL(dumpPath, w, h, buf.data())) {
            std::fwprintf(stdout, L"[INFO] dumped BMP: %s\n", dumpPath.c_str());
        } else {
            std::fwprintf(stderr, L"[WARN] failed to dump BMP: %s\n", dumpPath.c_str());
        }
    }

    api.disconnect(handle);
    return samples.empty() ? 1 : 0;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
    std::wstring dllPath = L"external_renderer_ipc.dll";
    bool selfTest = false;
    int index = 0;
    int frames = 60;
    std::wstring dumpPath;

    for (int i = 1; i < argc; ++i) {
        std::wstring arg = argv[i];
        if (arg == L"--self-test") {
            selfTest = true;
        } else if (arg == L"--dll" && i + 1 < argc) {
            dllPath = argv[++i];
        } else if (arg == L"--index" && i + 1 < argc) {
            index = _wtoi(argv[++i]);
        } else if (arg == L"--frames" && i + 1 < argc) {
            frames = std::max(1, _wtoi(argv[++i]));
        } else if (arg == L"--dump" && i + 1 < argc) {
            dumpPath = argv[++i];
        } else {
            std::fwprintf(stderr,
                          L"Usage: lae_shm_bench.exe [--dll PATH] [--self-test | --index N "
                          L"--frames K --dump out.bmp]\n");
            return 2;
        }
    }

    IpcApi api;
    if (!loadApi(dllPath, api)) {
        return 1;
    }

    if (selfTest) {
        return runSelfTest(api);
    }
    return runLiveBench(api, index, frames, dumpPath);
}
