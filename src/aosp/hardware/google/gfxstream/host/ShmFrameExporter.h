#pragma once

#ifdef _WIN32

#include <atomic>
#include <cstdint>
#include <thread>

struct LaeShmHeader;

namespace gfxstream {

class ColorBuffer;
class FrameBuffer;

// Exports ColorBuffer frames on demand into a double-buffered Windows Named Shared Memory
// mapping (Local\lae-fb-<instance_id>) for low-latency MAA / preview consumption.
// When no reader has pinged within LAE_SHM_ACTIVE_WINDOW_MS and no wakeup request is pending,
// onPost() performs zero GPU work.
class ShmFrameExporter {
   public:
    explicit ShmFrameExporter(FrameBuffer* fb);
    ~ShmFrameExporter();

    ShmFrameExporter(const ShmFrameExporter&) = delete;
    ShmFrameExporter& operator=(const ShmFrameExporter&) = delete;

    // Stops the wakeup waiter thread. Safe to call multiple times.
    // Must be called before acquiring FrameBuffer::m_lock during shutdown.
    void stopWaiter();

    // Deletes GL resources owned by this exporter while the PostWorkerGl context is bound.
    void cleanupGl();

    // Called from PostWorkerGl::postImpl() after setupContext() and before displayGl->post().
    void onPost(ColorBuffer* cb);

   private:
    void waiterLoop();

    FrameBuffer* mFb = nullptr;
    int mInstanceId = 0;

    void* mMapHandle = nullptr;
    LaeShmHeader* mHeader = nullptr;
    void* mReqEvent = nullptr;
    void* mAckEvent = nullptr;
    void* mStopEvent = nullptr;

    std::atomic<bool> mShutdown{false};
    std::atomic<bool> mWaiterStopped{false};
    std::thread mWaiterThread;

    uint32_t mReadFbo = 0;
    uint64_t mLastHandledReqSeq = 0;
    uint64_t mLastExportMs = 0;
};

}  // namespace gfxstream

#endif  // _WIN32
