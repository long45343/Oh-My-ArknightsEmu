#ifdef _WIN32

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include "ShmFrameExporter.h"

#include <cstdlib>
#include <cstring>
#include <utility>

#include "ColorBuffer.h"
#include "FrameBuffer.h"
#include "OpenGLESDispatch/DispatchTables.h"
#include "OpenGLESDispatch/GLESv2Dispatch.h"
#include "host-common/logging.h"
#include "lae_shm_frame.h"

namespace gfxstream {
namespace {

using gl::s_gles2;

int readInstanceIdFromEnv() {
    char buf[32] = {};
    DWORD n = GetEnvironmentVariableA("LAE_INSTANCE_ID", buf, static_cast<DWORD>(sizeof(buf)));
    if (n == 0 || n >= sizeof(buf)) {
        return 0;
    }
    int id = std::atoi(buf);
    return id >= 0 ? id : 0;
}

bool isShmDisabledByEnv() {
    char buf[16] = {};
    DWORD n = GetEnvironmentVariableA("LAE_SHM_DISABLE", buf, static_cast<DWORD>(sizeof(buf)));
    return n > 0 && buf[0] == '1';
}

inline uint64_t readVolatileU64(const volatile uint64_t* ptr) {
    return static_cast<uint64_t>(InterlockedCompareExchange64(
        reinterpret_cast<volatile LONG64*>(const_cast<uint64_t*>(ptr)), 0, 0));
}

inline uint64_t incVolatileU64(volatile uint64_t* ptr) {
    return static_cast<uint64_t>(
        InterlockedIncrement64(reinterpret_cast<volatile LONG64*>(ptr)));
}

inline void swapRedBlueInPlace(uint8_t* pixels, uint32_t width, uint32_t height) {
    const size_t count = static_cast<size_t>(width) * static_cast<size_t>(height);
    for (size_t i = 0; i < count; ++i) {
        uint8_t* p = pixels + i * 4;
        std::swap(p[0], p[2]);
    }
}

}  // namespace

ShmFrameExporter::ShmFrameExporter(FrameBuffer* fb) : mFb(fb) {
    if (!mFb || isShmDisabledByEnv()) {
        return;
    }

    mInstanceId = readInstanceIdFromEnv();

    wchar_t mapName[128] = {};
    wchar_t reqName[128] = {};
    wchar_t ackName[128] = {};
    lae_shm_format_map_name(mapName, 128, mInstanceId);
    lae_shm_format_req_event_name(reqName, 128, mInstanceId);
    lae_shm_format_ack_event_name(ackName, 128, mInstanceId);

    const DWORD hi = static_cast<DWORD>(LAE_SHM_TOTAL_BYTES >> 32);
    const DWORD lo = static_cast<DWORD>(LAE_SHM_TOTAL_BYTES & 0xFFFFFFFFull);
    HANDLE hMap = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE, hi, lo, mapName);
    if (!hMap) {
        ERR("ShmFrameExporter: CreateFileMappingW failed (%lu) for instance %d", GetLastError(),
            mInstanceId);
        return;
    }

    void* view = MapViewOfFile(hMap, FILE_MAP_ALL_ACCESS, 0, 0,
                               static_cast<SIZE_T>(LAE_SHM_TOTAL_BYTES));
    if (!view) {
        ERR("ShmFrameExporter: MapViewOfFile failed (%lu) for instance %d", GetLastError(),
            mInstanceId);
        CloseHandle(hMap);
        return;
    }

    mMapHandle = hMap;
    mHeader = reinterpret_cast<LaeShmHeader*>(view);
    std::memset(mHeader, 0, LAE_SHM_HEADER_BYTES);
    mHeader->magic = LAE_SHM_MAGIC;
    mHeader->version = LAE_SHM_VERSION;
    mHeader->header_bytes = LAE_SHM_HEADER_BYTES;
    mHeader->slot_bytes = LAE_SHM_SLOT_BYTES;
    MemoryBarrier();
    mHeader->producer_pid = GetCurrentProcessId();

    mReqEvent = CreateEventW(nullptr, FALSE, FALSE, reqName);
    mAckEvent = CreateEventW(nullptr, FALSE, FALSE, ackName);
    mStopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);

    if (mReqEvent && mStopEvent) {
        mWaiterThread = std::thread([this]() { waiterLoop(); });
    }

    INFO("ShmFrameExporter: ready on instance %d (slot=%u bytes, total=%llu bytes)", mInstanceId,
         LAE_SHM_SLOT_BYTES, static_cast<unsigned long long>(LAE_SHM_TOTAL_BYTES));
}

ShmFrameExporter::~ShmFrameExporter() {
    stopWaiter();

    if (mHeader) {
        mHeader->producer_pid = 0;
        MemoryBarrier();
        UnmapViewOfFile(mHeader);
        mHeader = nullptr;
    }
    if (mMapHandle) {
        CloseHandle(static_cast<HANDLE>(mMapHandle));
        mMapHandle = nullptr;
    }
    if (mReqEvent) {
        CloseHandle(static_cast<HANDLE>(mReqEvent));
        mReqEvent = nullptr;
    }
    if (mAckEvent) {
        CloseHandle(static_cast<HANDLE>(mAckEvent));
        mAckEvent = nullptr;
    }
    if (mStopEvent) {
        CloseHandle(static_cast<HANDLE>(mStopEvent));
        mStopEvent = nullptr;
    }
}

void ShmFrameExporter::stopWaiter() {
    bool expected = false;
    if (!mWaiterStopped.compare_exchange_strong(expected, true)) {
        return;
    }
    mShutdown.store(true, std::memory_order_release);
    if (mStopEvent) {
        SetEvent(static_cast<HANDLE>(mStopEvent));
    }
    if (mWaiterThread.joinable()) {
        mWaiterThread.join();
    }
}

void ShmFrameExporter::cleanupGl() {
    if (mReadFbo != 0) {
        s_gles2.glDeleteFramebuffers(1, &mReadFbo);
        mReadFbo = 0;
    }
}

void ShmFrameExporter::waiterLoop() {
    HANDLE waits[2] = {static_cast<HANDLE>(mStopEvent), static_cast<HANDLE>(mReqEvent)};
    uint64_t lastRepostMs = 0;

    while (!mShutdown.load(std::memory_order_acquire)) {
        DWORD wr = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (wr != WAIT_OBJECT_0 + 1 || mShutdown.load(std::memory_order_acquire)) {
            break;
        }
        if (!mHeader || !mFb) {
            continue;
        }

        uint64_t exportedPost = readVolatileU64(&mHeader->exported_post_seq);
        uint64_t posted = readVolatileU64(&mHeader->posted_frame_seq);
        uint64_t frameSeq = readVolatileU64(&mHeader->frame_seq);
        if (frameSeq != 0 && exportedPost >= posted) {
            continue;
        }

        uint64_t nowMs = GetTickCount64();
        if (lastRepostMs != 0 && (nowMs - lastRepostMs) < 25) {
            continue;
        }
        lastRepostMs = nowMs;

        // Wake the PostWorkerGl thread so a static screen exports its latest ColorBuffer.
        mFb->repost(/*needLockAndBind=*/true);
    }
}

void ShmFrameExporter::onPost(ColorBuffer* cb) {
    if (!mHeader || !cb) {
        return;
    }

    const uint32_t w = cb->getWidth();
    const uint32_t h = cb->getHeight();

    // Always keep latest display size and post counter fresh (negligible CPU cost).
    mHeader->latest_width = w;
    mHeader->latest_height = h;
    const uint64_t postSeq = incVolatileU64(&mHeader->posted_frame_seq);

    const uint64_t nowMs = GetTickCount64();
    const uint64_t lastPing = readVolatileU64(&mHeader->last_reader_ping_ms);
    const uint64_t reqSeq = readVolatileU64(&mHeader->request_seq);

    const bool explicitReq = (reqSeq != mLastHandledReqSeq);
    const bool readerActive =
        (lastPing != 0 && nowMs >= lastPing && (nowMs - lastPing) <= LAE_SHM_ACTIVE_WINDOW_MS);

    if (!explicitReq && !readerActive) {
        return;
    }

    // Throttle passive exports to ~66 Hz while explicit requests bypass throttling.
    if (!explicitReq && mLastExportMs != 0 && (nowMs - mLastExportMs) < 15) {
        return;
    }

    if (w == 0 || h == 0 || w > LAE_SHM_MAX_W || h > LAE_SHM_MAX_H) {
        return;
    }

#if GFXSTREAM_ENABLE_HOST_GLES
    cb->glOpWaitSync();
    const GLuint tex = cb->glOpGetTexture();
    const bool brSwizzle = cb->glOpIsBRSwizzled();
    if (tex == 0) {
        return;
    }

    GLint prevFbo = 0;
    GLint prevAlign = 4;
    s_gles2.glGetIntegerv(GL_FRAMEBUFFER_BINDING, &prevFbo);
    s_gles2.glGetIntegerv(GL_PACK_ALIGNMENT, &prevAlign);

    if (mReadFbo == 0) {
        s_gles2.glGenFramebuffers(1, &mReadFbo);
    }

    s_gles2.glBindFramebuffer(GL_FRAMEBUFFER, mReadFbo);
    s_gles2.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);

    if (s_gles2.glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE) {
        const uint32_t nextSlot = (mHeader->active_slot + 1u) & 1u;
        uint8_t* dst = lae_shm_slot_ptr(mHeader, nextSlot);

        s_gles2.glPixelStorei(GL_PACK_ALIGNMENT, 1);
        s_gles2.glReadPixels(0, 0, static_cast<GLsizei>(w), static_cast<GLsizei>(h), GL_RGBA,
                             GL_UNSIGNED_BYTE, dst);
        if (brSwizzle) {
            swapRedBlueInPlace(dst, w, h);
        }

        LaeShmSlotMeta& meta = mHeader->slots[nextSlot];
        meta.width = w;
        meta.height = h;
        meta.stride = w * 4u;
        meta.format = LAE_SHM_FORMAT_RGBA8888_GL;
        meta.post_seq = postSeq;
        meta.timestamp_ms = nowMs;
        MemoryBarrier();

        const uint64_t newFrameSeq = mHeader->frame_seq + 1ull;
        meta.frame_seq = newFrameSeq;
        MemoryBarrier();

        mHeader->active_slot = nextSlot;
        mHeader->exported_post_seq = postSeq;
        mHeader->frame_seq = newFrameSeq;
        mHeader->handled_request_seq = reqSeq;

        mLastHandledReqSeq = reqSeq;
        mLastExportMs = nowMs;

        if (mAckEvent) {
            SetEvent(static_cast<HANDLE>(mAckEvent));
        }
    }

    s_gles2.glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, 0, 0);
    s_gles2.glPixelStorei(GL_PACK_ALIGNMENT, prevAlign);
    s_gles2.glBindFramebuffer(GL_FRAMEBUFFER, static_cast<GLuint>(prevFbo));
#else
    (void)postSeq;
    (void)reqSeq;
#endif
}

}  // namespace gfxstream

#endif  // _WIN32
