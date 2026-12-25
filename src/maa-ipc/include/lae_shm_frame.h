#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef _WIN32
#include <stdio.h>
#include <wchar.h>
#endif

#define LAE_SHM_MAGIC 0x4645414Cu /* "LAEF" */
#define LAE_SHM_VERSION 1u
#define LAE_SHM_FORMAT_RGBA8888_GL 1u /* SHM stores top-down RGBA8888; external_renderer_ipc.dll flips rows to bottom-up for MuMu12/MAA cv::flip(..., 0) */

#define LAE_SHM_MAX_W 3840u
#define LAE_SHM_MAX_H 2160u
#define LAE_SHM_SLOT_BYTES (LAE_SHM_MAX_W * LAE_SHM_MAX_H * 4u) /* 33,177,600 bytes */
#define LAE_SHM_HEADER_BYTES 4096u
#define LAE_SHM_TOTAL_BYTES ((uint64_t)LAE_SHM_HEADER_BYTES + 2ull * (uint64_t)LAE_SHM_SLOT_BYTES)

#define LAE_SHM_ACTIVE_WINDOW_MS 2000u

#ifdef __cplusplus
extern "C" {
#endif

#pragma pack(push, 8)
typedef struct LaeShmSlotMeta {
    volatile uint32_t width;
    volatile uint32_t height;
    volatile uint32_t stride;       /* width * 4 */
    volatile uint32_t format;       /* LAE_SHM_FORMAT_RGBA8888_GL */
    volatile uint64_t frame_seq;    /* monotonic, written AFTER pixels + MemoryBarrier */
    volatile uint64_t post_seq;     /* producer posted_frame_seq at capture time */
    volatile uint64_t timestamp_ms; /* GetTickCount64() */
} LaeShmSlotMeta;

typedef struct LaeShmHeader {
    uint32_t magic;
    uint32_t version;
    uint32_t header_bytes;
    uint32_t slot_bytes;
    volatile uint32_t producer_pid;
    volatile uint32_t active_slot;         /* 0 or 1 */
    volatile uint32_t latest_width;        /* updated every postImpl (0 GPU cost) */
    volatile uint32_t latest_height;       /* updated every postImpl (0 GPU cost) */
    volatile uint64_t posted_frame_seq;    /* incremented every postImpl (0 GPU cost) */
    volatile uint64_t exported_post_seq;   /* posted_frame_seq of last exported frame */
    volatile uint64_t frame_seq;           /* total exported frames */
    volatile uint64_t last_reader_ping_ms; /* updated by reader (GetTickCount64) */
    volatile uint64_t request_seq;         /* incremented by reader to request immediate frame */
    volatile uint64_t handled_request_seq; /* updated by producer after serving request */
    LaeShmSlotMeta slots[2];
} LaeShmHeader;
#pragma pack(pop)

#ifdef __cplusplus
static_assert(sizeof(LaeShmHeader) <= LAE_SHM_HEADER_BYTES, "LaeShmHeader exceeds 4096 bytes");
static_assert(LAE_SHM_SLOT_BYTES == 33177600u, "Unexpected LAE_SHM_SLOT_BYTES");
#else
_Static_assert(sizeof(LaeShmHeader) <= LAE_SHM_HEADER_BYTES, "LaeShmHeader exceeds 4096 bytes");
#endif

static inline uint8_t* lae_shm_slot_ptr(LaeShmHeader* hdr, uint32_t slot) {
    return ((uint8_t*)hdr) + hdr->header_bytes + (size_t)(slot & 1u) * (size_t)hdr->slot_bytes;
}

static inline const uint8_t* lae_shm_slot_ptr_const(const LaeShmHeader* hdr, uint32_t slot) {
    return ((const uint8_t*)hdr) + hdr->header_bytes + (size_t)(slot & 1u) * (size_t)hdr->slot_bytes;
}

#ifdef _WIN32
static inline int lae_shm_format_map_name(wchar_t* buf, size_t count, int instance_id) {
    return swprintf_s(buf, count, L"Local\\lae-fb-%d", instance_id);
}

static inline int lae_shm_format_req_event_name(wchar_t* buf, size_t count, int instance_id) {
    return swprintf_s(buf, count, L"Local\\lae-fb-req-%d", instance_id);
}

static inline int lae_shm_format_ack_event_name(wchar_t* buf, size_t count, int instance_id) {
    return swprintf_s(buf, count, L"Local\\lae-fb-ack-%d", instance_id);
}

static inline int lae_shm_format_ctrl_pipe_name(wchar_t* buf, size_t count, int instance_id) {
    return swprintf_s(buf, count, L"\\\\.\\pipe\\lae-ctrl-%d", instance_id);
}
#endif

#ifdef __cplusplus
}
#endif
