#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <unordered_map>

#include "external_renderer_ipc.h"
#include "lae_shm_frame.h"

namespace {

constexpr DWORD kCaptureWakeTimeoutMs = 250;
constexpr int kMaxSeqlockRetries = 4;

struct Connection {
    int index = 0;
    HANDLE hMap = nullptr;
    LaeShmHeader* hdr = nullptr;
    HANDLE hReqEvent = nullptr;
    HANDLE hAckEvent = nullptr;
    HANDLE hProducerProc = nullptr;
    uint32_t producerPid = 0;
    std::mutex pipeMutex;
    HANDLE hCtrlPipe = INVALID_HANDLE_VALUE;

    ~Connection() {
        if (hCtrlPipe != INVALID_HANDLE_VALUE) {
            CloseHandle(hCtrlPipe);
            hCtrlPipe = INVALID_HANDLE_VALUE;
        }
        if (hdr) {
            UnmapViewOfFile(hdr);
            hdr = nullptr;
        }
        if (hMap) {
            CloseHandle(hMap);
            hMap = nullptr;
        }
        if (hReqEvent) {
            CloseHandle(hReqEvent);
            hReqEvent = nullptr;
        }
        if (hAckEvent) {
            CloseHandle(hAckEvent);
            hAckEvent = nullptr;
        }
        if (hProducerProc) {
            CloseHandle(hProducerProc);
            hProducerProc = nullptr;
        }
    }
};

std::mutex g_mutex;
std::unordered_map<int, std::shared_ptr<Connection>> g_conns;
int g_nextHandle = 1;

bool isProducerAlive(const Connection& conn) {
    if (!conn.hdr) {
        return false;
    }
    uint32_t curPid = conn.hdr->producer_pid;
    if (curPid == 0 || curPid != conn.producerPid) {
        return false;
    }
    if (conn.hProducerProc) {
        DWORD res = WaitForSingleObject(conn.hProducerProc, 0);
        return res == WAIT_TIMEOUT;
    }
    return true;
}

std::shared_ptr<Connection> getConnection(int handle) {
    if (handle <= 0) {
        return nullptr;
    }
    std::lock_guard<std::mutex> lock(g_mutex);
    auto it = g_conns.find(handle);
    if (it == g_conns.end()) {
        return nullptr;
    }
    return it->second;
}

inline uint64_t readU64(const volatile uint64_t* ptr) {
    return static_cast<uint64_t>(
        InterlockedCompareExchange64(reinterpret_cast<volatile LONG64*>(const_cast<uint64_t*>(ptr)), 0, 0));
}

inline void writeU64(volatile uint64_t* ptr, uint64_t value) {
    InterlockedExchange64(reinterpret_cast<volatile LONG64*>(ptr), static_cast<LONG64>(value));
}

bool sendControlCommand(Connection& conn, const char* jsonLine) {
    if (!jsonLine) {
        return false;
    }
    const size_t len = std::strlen(jsonLine);
    if (len == 0) {
        return false;
    }

    std::lock_guard<std::mutex> lock(conn.pipeMutex);
    wchar_t pipeName[128] = {};
    if (lae_shm_format_ctrl_pipe_name(pipeName, 128, conn.index) < 0) {
        return false;
    }

    for (int attempt = 0; attempt < 2; ++attempt) {
        if (conn.hCtrlPipe == INVALID_HANDLE_VALUE) {
            conn.hCtrlPipe = CreateFileW(pipeName, GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                                         OPEN_EXISTING, 0, nullptr);
            if (conn.hCtrlPipe == INVALID_HANDLE_VALUE) {
                return false;
            }
        }

        DWORD written = 0;
        BOOL writeOk =
            WriteFile(conn.hCtrlPipe, jsonLine, static_cast<DWORD>(len), &written, nullptr);
        if (!writeOk || written != static_cast<DWORD>(len)) {
            DWORD err = GetLastError();
            CloseHandle(conn.hCtrlPipe);
            conn.hCtrlPipe = INVALID_HANDLE_VALUE;
            if (err == ERROR_BROKEN_PIPE || err == ERROR_NO_DATA ||
                err == ERROR_PIPE_NOT_CONNECTED) {
                continue;
            }
            return false;
        }

        char resp[512] = {};
        size_t pos = 0;
        bool readFailed = false;
        DWORD lastReadErr = 0;
        while (pos + 1 < sizeof(resp)) {
            char ch = 0;
            DWORD bytesRead = 0;
            BOOL ok = ReadFile(conn.hCtrlPipe, &ch, 1, &bytesRead, nullptr);
            if (!ok || bytesRead == 0) {
                readFailed = true;
                lastReadErr = GetLastError();
                break;
            }
            resp[pos++] = ch;
            if (ch == '\n') {
                break;
            }
        }
        if (readFailed) {
            CloseHandle(conn.hCtrlPipe);
            conn.hCtrlPipe = INVALID_HANDLE_VALUE;
            if (lastReadErr == ERROR_BROKEN_PIPE || lastReadErr == ERROR_NO_DATA ||
                lastReadErr == ERROR_PIPE_NOT_CONNECTED) {
                continue;
            }
            return false;
        }
        resp[pos] = '\0';
        return std::strstr(resp, "\"ok\":true") != nullptr;
    }

    return false;
}

}  // namespace

extern "C" {

HANDLE openShmForIndex(int index, int& resolvedIndex) {
    int candidates[3] = {index, -1, -1};
    int count = 1;
    // Map MAA's default port formula `(port - 5555) / 2` for LongAndroidEmu's 6520+ ports.
    if (index >= 482 && index < 514) {
        candidates[count++] = index - 482;
    }
    if (index != 0) {
        candidates[count++] = 0;
    }

    for (int i = 0; i < count; ++i) {
        int cand = candidates[i];
        bool duplicate = false;
        for (int j = 0; j < i; ++j) {
            if (candidates[j] == cand) {
                duplicate = true;
                break;
            }
        }
        if (duplicate) {
            continue;
        }
        wchar_t mapName[128] = {};
        if (lae_shm_format_map_name(mapName, 128, cand) < 0) {
            continue;
        }
        HANDLE hMap = OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, mapName);
        if (hMap) {
            resolvedIndex = cand;
            return hMap;
        }
    }
    return nullptr;
}

int nemu_connect(const wchar_t* /*path*/, int index) {
    if (index < 0) {
        return 0;
    }

    int resolvedIndex = index;
    HANDLE hMap = openShmForIndex(index, resolvedIndex);
    if (!hMap) {
        return 0;
    }

    void* view = MapViewOfFile(hMap, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, 0);
    if (!view) {
        CloseHandle(hMap);
        return 0;
    }

    MEMORY_BASIC_INFORMATION mbi = {};
    if (VirtualQuery(view, &mbi, sizeof(mbi)) == 0 || mbi.RegionSize < LAE_SHM_HEADER_BYTES) {
        UnmapViewOfFile(view);
        CloseHandle(hMap);
        return 0;
    }

    auto* hdr = reinterpret_cast<LaeShmHeader*>(view);
    if (hdr->magic != LAE_SHM_MAGIC || hdr->version != LAE_SHM_VERSION ||
        hdr->header_bytes != LAE_SHM_HEADER_BYTES || hdr->slot_bytes < 4u) {
        UnmapViewOfFile(view);
        CloseHandle(hMap);
        return 0;
    }

    uint64_t requiredSize =
        static_cast<uint64_t>(hdr->header_bytes) + 2ull * static_cast<uint64_t>(hdr->slot_bytes);
    if (mbi.RegionSize < requiredSize) {
        UnmapViewOfFile(view);
        CloseHandle(hMap);
        return 0;
    }

    uint32_t pid = hdr->producer_pid;
    if (pid == 0) {
        UnmapViewOfFile(view);
        CloseHandle(hMap);
        return 0;
    }

    HANDLE hProc = OpenProcess(SYNCHRONIZE, FALSE, pid);
    if (hProc) {
        if (WaitForSingleObject(hProc, 0) != WAIT_TIMEOUT) {
            CloseHandle(hProc);
            UnmapViewOfFile(view);
            CloseHandle(hMap);
            return 0;
        }
    } else if (GetLastError() == ERROR_INVALID_PARAMETER) {
        UnmapViewOfFile(view);
        CloseHandle(hMap);
        return 0;
    }

    auto conn = std::make_shared<Connection>();
    conn->index = resolvedIndex;
    conn->hMap = hMap;
    conn->hdr = hdr;
    conn->hProducerProc = hProc;
    conn->producerPid = pid;

    wchar_t reqName[128] = {};
    if (lae_shm_format_req_event_name(reqName, 128, resolvedIndex) >= 0) {
        conn->hReqEvent = OpenEventW(EVENT_MODIFY_STATE, FALSE, reqName);
    }
    wchar_t ackName[128] = {};
    if (lae_shm_format_ack_event_name(ackName, 128, resolvedIndex) >= 0) {
        conn->hAckEvent = OpenEventW(SYNCHRONIZE, FALSE, ackName);
    }

    writeU64(&hdr->last_reader_ping_ms, GetTickCount64());

    std::lock_guard<std::mutex> lock(g_mutex);
    int handle = g_nextHandle++;
    if (handle <= 0) {
        g_nextHandle = 1;
        handle = g_nextHandle++;
    }
    g_conns.emplace(handle, std::move(conn));
    return handle;
}

void nemu_disconnect(int handle) {
    if (handle <= 0) {
        return;
    }
    std::shared_ptr<Connection> conn;
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        auto it = g_conns.find(handle);
        if (it == g_conns.end()) {
            return;
        }
        conn = std::move(it->second);
        g_conns.erase(it);
    }
    // Connection closes handles and unmaps view on scope exit outside g_mutex.
}

int nemu_get_display_id(int handle, const char* /*pkg*/, int /*appIndex*/) {
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return -1;
    }
    return 0;
}

int nemu_capture_display(int handle, unsigned int displayid, int buffer_size, int* width,
                         int* height, unsigned char* pixels) {
    if (displayid != 0 || !width || !height) {
        return 1;
    }

    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }

    LaeShmHeader* hdr = conn->hdr;
    writeU64(&hdr->last_reader_ping_ms, GetTickCount64());

    // Resolution probe mode.
    if (buffer_size == 0 || pixels == nullptr) {
        uint32_t w = hdr->latest_width;
        uint32_t h = hdr->latest_height;
        if (w == 0 || h == 0) {
            uint32_t s = hdr->active_slot & 1u;
            w = hdr->slots[s].width;
            h = hdr->slots[s].height;
        }
        if (w == 0 || h == 0) {
            return 2;
        }
        *width = static_cast<int>(w);
        *height = static_cast<int>(h);
        return 0;
    }

    if (buffer_size < 0) {
        return 5;
    }

    // Wake producer if no frame has been exported yet or a newer posted frame hasn't been exported.
    uint64_t posted = readU64(&hdr->posted_frame_seq);
    uint64_t exported = readU64(&hdr->exported_post_seq);
    uint64_t fseq = readU64(&hdr->frame_seq);
    if (fseq == 0 || exported < posted) {
        InterlockedIncrement64(reinterpret_cast<volatile LONG64*>(&hdr->request_seq));
        if (conn->hReqEvent) {
            SetEvent(conn->hReqEvent);
        }

        uint64_t startMs = GetTickCount64();
        while ((GetTickCount64() - startMs) < kCaptureWakeTimeoutMs) {
            if (!isProducerAlive(*conn)) {
                return 1;
            }
            uint64_t curExported = readU64(&hdr->exported_post_seq);
            uint64_t curFseq = readU64(&hdr->frame_seq);
            if ((fseq == 0 && curFseq > 0) || (fseq != 0 && curExported >= posted)) {
                break;
            }
            if (conn->hAckEvent) {
                WaitForSingleObject(conn->hAckEvent, 10);
            } else {
                Sleep(1);
            }
        }

        if (readU64(&hdr->frame_seq) == 0) {
            return 3;
        }
    }

    for (int attempt = 0; attempt < kMaxSeqlockRetries; ++attempt) {
        uint32_t s = hdr->active_slot & 1u;
        const LaeShmSlotMeta* meta = &hdr->slots[s];
        uint64_t seq1 = readU64(&meta->frame_seq);
        MemoryBarrier();

        uint32_t w = meta->width;
        uint32_t h = meta->height;
        uint64_t need = static_cast<uint64_t>(w) * static_cast<uint64_t>(h) * 4ull;
        if (w == 0 || h == 0 || need > hdr->slot_bytes) {
            continue;
        }
        if (static_cast<uint64_t>(buffer_size) < need) {
            *width = static_cast<int>(w);
            *height = static_cast<int>(h);
            return 5;
        }

        const uint8_t* srcBase = lae_shm_slot_ptr_const(hdr, s);
        const size_t rowBytes = static_cast<size_t>(w) * 4u;
        // SHM stores top-down RGBA8888; reverse rows to bottom-up for MuMu12/MAA cv::flip(..., 0).
        for (uint32_t y = 0; y < h; ++y) {
            std::memcpy(pixels + static_cast<size_t>(y) * rowBytes,
                        srcBase + static_cast<size_t>(h - 1u - y) * rowBytes, rowBytes);
        }
        MemoryBarrier();

        uint64_t seq2 = readU64(&meta->frame_seq);
        if (seq1 == seq2 && seq1 != 0) {
            *width = static_cast<int>(w);
            *height = static_cast<int>(h);
            return 0;
        }
    }

    return 6;
}

// Input APIs routed directly to crosvm's Named Pipe control server (\\.\pipe\lae-ctrl-<id>).
int nemu_input_text(int /*handle*/, int /*size*/, const char* /*buf*/) { return 1; }

int nemu_input_event_touch_down(int handle, int displayid, int x_point, int y_point) {
    if (displayid != 0) {
        return 1;
    }
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }
    char cmd[128] = {};
    std::snprintf(cmd, sizeof(cmd), "{\"cmd\":\"touch_down\",\"slot\":8,\"x\":%d,\"y\":%d}\n",
                  x_point, y_point);
    return sendControlCommand(*conn, cmd) ? 0 : 1;
}

int nemu_input_event_touch_up(int handle, int displayid) {
    if (displayid != 0) {
        return 1;
    }
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }
    return sendControlCommand(*conn, "{\"cmd\":\"touch_up\",\"slot\":8}\n") ? 0 : 1;
}

int nemu_input_event_key_down(int handle, int displayid, int key_code) {
    if (displayid != 0) {
        return 1;
    }
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }
    char cmd[128] = {};
    std::snprintf(cmd, sizeof(cmd), "{\"cmd\":\"key\",\"code\":%d,\"down\":true}\n", key_code);
    return sendControlCommand(*conn, cmd) ? 0 : 1;
}

int nemu_input_event_key_up(int handle, int displayid, int key_code) {
    if (displayid != 0) {
        return 1;
    }
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }
    char cmd[128] = {};
    std::snprintf(cmd, sizeof(cmd), "{\"cmd\":\"key\",\"code\":%d,\"down\":false}\n", key_code);
    return sendControlCommand(*conn, cmd) ? 0 : 1;
}

int nemu_input_event_finger_touch_down(int handle, int displayid, int finger_id, int x_point,
                                       int y_point) {
    if (displayid != 0) {
        return 1;
    }
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }
    const int fid = std::clamp(finger_id, 1, 10);
    const int slot = 7 + fid;
    char cmd[128] = {};
    std::snprintf(cmd, sizeof(cmd), "{\"cmd\":\"touch_down\",\"slot\":%d,\"x\":%d,\"y\":%d}\n",
                  slot, x_point, y_point);
    return sendControlCommand(*conn, cmd) ? 0 : 1;
}

int nemu_input_event_finger_touch_up(int handle, int displayid, int slot_id) {
    if (displayid != 0) {
        return 1;
    }
    auto conn = getConnection(handle);
    if (!conn || !isProducerAlive(*conn)) {
        return 1;
    }
    const int fid = std::clamp(slot_id, 1, 10);
    const int slot = 7 + fid;
    char cmd[128] = {};
    std::snprintf(cmd, sizeof(cmd), "{\"cmd\":\"touch_up\",\"slot\":%d}\n", slot);
    return sendControlCommand(*conn, cmd) ? 0 : 1;
}

}  // extern "C"
