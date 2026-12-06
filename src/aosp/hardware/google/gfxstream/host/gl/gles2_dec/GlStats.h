// LongAndroidEmu: temporary GL call-frequency + ASG reply/Type-3/byte stats.
// Enabled only when GFXSTREAM_GL_STATS is set; prints one line per second to
// stderr and changes no behavior.
#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <vector>

namespace gfxstream {
namespace glstats {

constexpr unsigned int kGlSamples = 0x80A9;
constexpr unsigned int kGlMaxColorAttachments = 0x8D57;

constexpr size_t kGlesBase = 2048;
constexpr size_t kGlesSpan = 440;  // 2048..2487
constexpr size_t kRcBase = 10000;
constexpr size_t kRcSpan = 71;   // 10000..10070
constexpr size_t kOtherSlot = 511;
constexpr size_t kNumSlots = 512;

inline uint32_t opToSlot(uint32_t op) {
    if (op >= kGlesBase && op < kGlesBase + kGlesSpan) {
        return static_cast<uint32_t>(op - kGlesBase);
    }
    if (op >= kRcBase && op < kRcBase + kRcSpan) {
        return static_cast<uint32_t>(kGlesSpan + (op - kRcBase));
    }
    return static_cast<uint32_t>(kOtherSlot);
}

inline uint32_t slotToOp(uint32_t slot) {
    if (slot < kGlesSpan) {
        return static_cast<uint32_t>(kGlesBase + slot);
    }
    if (slot < kGlesSpan + kRcSpan) {
        return static_cast<uint32_t>(kRcBase + (slot - kGlesSpan));
    }
    return 0;
}

inline thread_local uint32_t t_curOpcode = 0;

inline std::atomic<uint64_t> g_invalidate{0};
inline std::atomic<uint64_t> g_invalidateSub{0};
inline std::atomic<uint64_t> g_getSamples{0};
inline std::atomic<uint64_t> g_getMaxColorAttachments{0};
inline std::atomic<uint64_t> g_ops{0};
inline std::atomic<uint64_t> g_draws{0};
inline std::atomic<uint64_t> g_replies{0};
inline std::atomic<uint64_t> g_replyBytes{0};
inline std::atomic<uint64_t> g_type3Count{0};
inline std::atomic<uint64_t> g_type3Bytes{0};
inline std::atomic<uint64_t> g_unmapExpCalls{0};
inline std::atomic<uint64_t> g_unmapExpBytes{0};
inline std::atomic<uint64_t> g_unmapWriteCalls{0};
inline std::atomic<uint64_t> g_unmapWriteBytes{0};
inline std::array<std::atomic<uint64_t>, kNumSlots> g_replyBySlot{};
inline std::array<std::atomic<uint64_t>, kNumSlots> g_type3BySlot{};
inline std::array<std::atomic<uint64_t>, kNumSlots> g_opBySlot{};
inline std::array<std::atomic<uint64_t>, kNumSlots> g_bytesBySlot{};
inline std::atomic<int64_t> g_lastLogNs{0};

inline bool enabled() {
    static const bool e = (std::getenv("GFXSTREAM_GL_STATS") != nullptr);
    return e;
}

inline int64_t nowNs() {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

inline void maybeLog() {
    if (!enabled()) {
        return;
    }
    const int64_t now = nowNs();
    int64_t last = g_lastLogNs.load(std::memory_order_relaxed);
    if (now - last < 1000000000LL) {
        return;
    }
    if (!g_lastLogNs.compare_exchange_strong(last, now, std::memory_order_relaxed)) {
        return;
    }
    const uint64_t inv = g_invalidate.exchange(0, std::memory_order_relaxed);
    const uint64_t invSub = g_invalidateSub.exchange(0, std::memory_order_relaxed);
    const uint64_t samples = g_getSamples.exchange(0, std::memory_order_relaxed);
    const uint64_t maxColorAtt =
        g_getMaxColorAttachments.exchange(0, std::memory_order_relaxed);
    const uint64_t ops = g_ops.exchange(0, std::memory_order_relaxed);
    const uint64_t draws = g_draws.exchange(0, std::memory_order_relaxed);
    const uint64_t replies = g_replies.exchange(0, std::memory_order_relaxed);
    const uint64_t replyBytes = g_replyBytes.exchange(0, std::memory_order_relaxed);
    const uint64_t type3 = g_type3Count.exchange(0, std::memory_order_relaxed);
    const uint64_t type3Bytes = g_type3Bytes.exchange(0, std::memory_order_relaxed);
    const uint64_t unmapExpCalls = g_unmapExpCalls.exchange(0, std::memory_order_relaxed);
    const uint64_t unmapExpBytes = g_unmapExpBytes.exchange(0, std::memory_order_relaxed);
    const uint64_t unmapWriteCalls = g_unmapWriteCalls.exchange(0, std::memory_order_relaxed);
    const uint64_t unmapWriteBytes = g_unmapWriteBytes.exchange(0, std::memory_order_relaxed);

    struct Entry {
        uint32_t op;
        uint64_t val;
    };
    std::vector<Entry> topReply;
    std::vector<Entry> topOps;
    std::vector<Entry> topBytes;
    for (uint32_t i = 0; i < kNumSlots; ++i) {
        const uint64_t r = g_replyBySlot[i].exchange(0, std::memory_order_relaxed);
        if (r > 0) topReply.push_back({slotToOp(i), r});
        g_type3BySlot[i].exchange(0, std::memory_order_relaxed);
        const uint64_t oc = g_opBySlot[i].exchange(0, std::memory_order_relaxed);
        if (oc > 0) topOps.push_back({slotToOp(i), oc});
        const uint64_t ob = g_bytesBySlot[i].exchange(0, std::memory_order_relaxed);
        if (ob > 0) topBytes.push_back({slotToOp(i), ob});
    }
    auto byDesc = [](const Entry& a, const Entry& b) { return a.val > b.val; };
    std::sort(topReply.begin(), topReply.end(), byDesc);
    std::sort(topOps.begin(), topOps.end(), byDesc);
    std::sort(topBytes.begin(), topBytes.end(), byDesc);

    auto formatEntries = [](char* dst, size_t cap, const std::vector<Entry>& vec, size_t maxN,
                            uint64_t div) {
        dst[0] = '\0';
        size_t pos = 0;
        const size_t n = std::min(vec.size(), maxN);
        for (size_t i = 0; i < n && pos < cap - 1; ++i) {
            int w = std::snprintf(dst + pos, cap - pos, "%s%u:%llu", i ? "," : "", vec[i].op,
                                  (unsigned long long)(vec[i].val / div));
            if (w > 0) pos += static_cast<size_t>(w);
        }
    };

    char replyBuf[192];
    char opsBuf[192];
    char bytesBuf[192];
    formatEntries(replyBuf, sizeof(replyBuf), topReply, 6, 1);
    formatEntries(opsBuf, sizeof(opsBuf), topOps, 6, 1);
    formatEntries(bytesBuf, sizeof(bytesBuf), topBytes, 6, 1024ULL);

    std::fprintf(
        stderr,
        "[GLSTATS] ops=%llu draws=%llu inv=%llu+%llu smp=%llu maxCA=%llu "
        "replies=%llu(%lluKB) type3=%llu(%lluKB) unmapExp=%llu(%lluKB) unmapW=%llu(%lluKB) topReply=[%s] topOps=[%s] topBytes=[%s]\n",
        (unsigned long long)ops, (unsigned long long)draws,
        (unsigned long long)inv, (unsigned long long)invSub,
        (unsigned long long)samples, (unsigned long long)maxColorAtt,
        (unsigned long long)replies, (unsigned long long)(replyBytes / 1024ULL),
        (unsigned long long)type3, (unsigned long long)(type3Bytes / 1024ULL),
        (unsigned long long)unmapExpCalls, (unsigned long long)(unmapExpBytes / 1024ULL),
        (unsigned long long)unmapWriteCalls, (unsigned long long)(unmapWriteBytes / 1024ULL),
        replyBuf, opsBuf, bytesBuf);
}

inline void countOp(uint32_t opcode = 0, uint32_t packetLen = 0) {
    if (!enabled()) return;
    t_curOpcode = opcode;
    const uint32_t slot = opToSlot(opcode);
    g_ops.fetch_add(1, std::memory_order_relaxed);
    g_opBySlot[slot].fetch_add(1, std::memory_order_relaxed);
    g_bytesBySlot[slot].fetch_add(packetLen, std::memory_order_relaxed);
}

inline void setCurrentOp(uint32_t opcode, uint32_t packetLen = 0) {
    if (!enabled()) return;
    t_curOpcode = opcode;
    const uint32_t slot = opToSlot(opcode);
    g_opBySlot[slot].fetch_add(1, std::memory_order_relaxed);
    g_bytesBySlot[slot].fetch_add(packetLen, std::memory_order_relaxed);
}

inline void countDraw() {
    if (!enabled()) return;
    g_draws.fetch_add(1, std::memory_order_relaxed);
}

inline void countReply(size_t bytes) {
    if (!enabled()) return;
    g_replies.fetch_add(1, std::memory_order_relaxed);
    g_replyBytes.fetch_add(bytes, std::memory_order_relaxed);
    g_replyBySlot[opToSlot(t_curOpcode)].fetch_add(1, std::memory_order_relaxed);
    maybeLog();
}

inline void countType3(size_t bytes, uint32_t firstOpcode) {
    if (!enabled()) return;
    g_type3Count.fetch_add(1, std::memory_order_relaxed);
    g_type3Bytes.fetch_add(bytes, std::memory_order_relaxed);
    if (firstOpcode != 0) {
        g_type3BySlot[opToSlot(firstOpcode)].fetch_add(1, std::memory_order_relaxed);
    }
    maybeLog();
}

inline void countUnmap(bool flushExplicit, size_t bytes) {
    if (!enabled()) return;
    if (flushExplicit) {
        g_unmapExpCalls.fetch_add(1, std::memory_order_relaxed);
        g_unmapExpBytes.fetch_add(bytes, std::memory_order_relaxed);
    } else {
        g_unmapWriteCalls.fetch_add(1, std::memory_order_relaxed);
        g_unmapWriteBytes.fetch_add(bytes, std::memory_order_relaxed);
    }
    maybeLog();
}

inline void countInvalidate(bool sub) {
    if (!enabled()) {
        return;
    }
    if (sub) {
        g_invalidateSub.fetch_add(1, std::memory_order_relaxed);
    } else {
        g_invalidate.fetch_add(1, std::memory_order_relaxed);
    }
    maybeLog();
}

inline void countGet(unsigned int pname) {
    if (!enabled()) {
        return;
    }
    if (pname == kGlSamples) {
        g_getSamples.fetch_add(1, std::memory_order_relaxed);
    } else if (pname == kGlMaxColorAttachments) {
        g_getMaxColorAttachments.fetch_add(1, std::memory_order_relaxed);
    }
    maybeLog();
}

}  // namespace glstats
}  // namespace gfxstream
