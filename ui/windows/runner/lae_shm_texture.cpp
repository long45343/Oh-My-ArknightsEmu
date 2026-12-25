#include "lae_shm_texture.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstring>
#include <mutex>
#include <vector>

#include "lae_shm_frame.h"

namespace {

constexpr DWORD kWakeTimeoutMs = 15;
constexpr int kMaxSeqlockRetries = 4;
constexpr size_t kSlotCount = 3;

inline uint64_t ReadU64(const volatile uint64_t* ptr) {
  uint64_t v = *ptr;
  MemoryBarrier();
  return v;
}

inline void WriteU64(volatile uint64_t* ptr, uint64_t value) {
  InterlockedExchange64(reinterpret_cast<volatile LONG64*>(ptr),
                        static_cast<LONG64>(value));
}

struct ShmReader {
  HANDLE h_map = nullptr;
  void* view = nullptr;
  LaeShmHeader* hdr = nullptr;
  HANDLE h_proc = nullptr;
  HANDLE h_req = nullptr;
  HANDLE h_ack = nullptr;
  uint32_t producer_pid = 0;

  ~ShmReader() { Close(); }

  void Close() {
    if (h_req) {
      CloseHandle(h_req);
      h_req = nullptr;
    }
    if (h_ack) {
      CloseHandle(h_ack);
      h_ack = nullptr;
    }
    if (h_proc) {
      CloseHandle(h_proc);
      h_proc = nullptr;
    }
    if (view) {
      UnmapViewOfFile(view);
      view = nullptr;
    }
    hdr = nullptr;
    if (h_map) {
      CloseHandle(h_map);
      h_map = nullptr;
    }
    producer_pid = 0;
  }

  bool IsAlive() const {
    if (!hdr || producer_pid == 0 || hdr->producer_pid != producer_pid) {
      return false;
    }
    if (h_proc) {
      return WaitForSingleObject(h_proc, 0) == WAIT_TIMEOUT;
    }
    return true;
  }

  bool TryOpen(int instance_id) {
    Close();
    wchar_t map_name[128] = {};
    if (lae_shm_format_map_name(map_name, 128, instance_id) < 0) {
      return false;
    }
    h_map = OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, map_name);
    if (!h_map) {
      return false;
    }
    view = MapViewOfFile(h_map, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, 0);
    if (!view) {
      Close();
      return false;
    }
    MEMORY_BASIC_INFORMATION mbi = {};
    if (VirtualQuery(view, &mbi, sizeof(mbi)) == 0 ||
        mbi.RegionSize < LAE_SHM_HEADER_BYTES) {
      Close();
      return false;
    }
    hdr = reinterpret_cast<LaeShmHeader*>(view);
    if (hdr->magic != LAE_SHM_MAGIC || hdr->version != LAE_SHM_VERSION ||
        hdr->header_bytes != LAE_SHM_HEADER_BYTES || hdr->slot_bytes < 4u) {
      Close();
      return false;
    }
    const uint64_t required = static_cast<uint64_t>(hdr->header_bytes) +
                              2ull * static_cast<uint64_t>(hdr->slot_bytes);
    if (mbi.RegionSize < required || hdr->producer_pid == 0) {
      Close();
      return false;
    }
    producer_pid = hdr->producer_pid;
    h_proc = OpenProcess(SYNCHRONIZE, FALSE, producer_pid);
    if (!IsAlive()) {
      Close();
      return false;
    }

    wchar_t req_name[128] = {};
    wchar_t ack_name[128] = {};
    if (lae_shm_format_req_event_name(req_name, 128, instance_id) >= 0) {
      h_req = OpenEventW(EVENT_MODIFY_STATE, FALSE, req_name);
    }
    if (lae_shm_format_ack_event_name(ack_name, 128, instance_id) >= 0) {
      h_ack = OpenEventW(SYNCHRONIZE, FALSE, ack_name);
    }
    return true;
  }

  // Returns:
  //  1 = new frame copied into `dst_rgba`
  //  0 = no new frame since `last_seq` (producer alive, nothing to upload)
  // -1 = producer died / disconnected
  int ReadLatestFrame(uint64_t last_seq,
                      std::vector<uint8_t>& dst_rgba,
                      uint32_t* out_w,
                      uint32_t* out_h,
                      uint64_t* out_seq) {
    if (!IsAlive()) {
      return -1;
    }

    WriteU64(&hdr->last_reader_ping_ms, GetTickCount64());

    const uint64_t posted = ReadU64(&hdr->posted_frame_seq);
    const uint64_t exported = ReadU64(&hdr->exported_post_seq);
    const uint64_t fseq = ReadU64(&hdr->frame_seq);

    if (fseq == 0 || exported < posted) {
      InterlockedIncrement64(
          reinterpret_cast<volatile LONG64*>(&hdr->request_seq));
      if (h_req) {
        SetEvent(h_req);
      }
      const uint64_t start_ms = GetTickCount64();
      while ((GetTickCount64() - start_ms) < kWakeTimeoutMs) {
        if (!IsAlive()) {
          return -1;
        }
        const uint64_t cur_exp = ReadU64(&hdr->exported_post_seq);
        const uint64_t cur_fseq = ReadU64(&hdr->frame_seq);
        if ((fseq == 0 && cur_fseq > 0) || (fseq != 0 && cur_exp >= posted)) {
          break;
        }
        if (h_ack) {
          WaitForSingleObject(h_ack, 4);
        } else {
          Sleep(1);
        }
      }
    }

    const uint64_t cur_fseq = ReadU64(&hdr->frame_seq);
    if (cur_fseq == 0 || cur_fseq == last_seq) {
      return 0;
    }

    for (int attempt = 0; attempt < kMaxSeqlockRetries; ++attempt) {
      const uint32_t slot = hdr->active_slot & 1u;
      const LaeShmSlotMeta* meta = &hdr->slots[slot];
      const uint64_t seq1 = ReadU64(&meta->frame_seq);
      MemoryBarrier();

      const uint32_t w = meta->width;
      const uint32_t h = meta->height;
      const uint64_t need =
          static_cast<uint64_t>(w) * static_cast<uint64_t>(h) * 4ull;
      if (w == 0 || h == 0 || need > hdr->slot_bytes) {
        continue;
      }

      const uint8_t* src = lae_shm_slot_ptr_const(hdr, slot);
      dst_rgba.resize(static_cast<size_t>(need));
      std::memcpy(dst_rgba.data(), src, static_cast<size_t>(need));

      MemoryBarrier();
      const uint64_t seq2 = ReadU64(&meta->frame_seq);
      if (seq1 != 0 && seq1 == seq2) {
        *out_w = w;
        *out_h = h;
        *out_seq = seq2;
        return 1;
      }
    }

    return 0;
  }
};

}  // namespace

// Triple-buffered pixel storage with per-slot in-flight refcount so Flutter's
// render thread never blocks on SHM I/O, never tears, and never reads freed
// memory during async UnregisterTexture().
struct LaeShmTexture::SharedBufferState {
  struct Slot {
    std::vector<uint8_t> rgba;
    uint32_t width = 0;
    uint32_t height = 0;
    uint32_t refcount = 0;
    FlutterDesktopPixelBuffer descriptor{};
  };

  struct ReleaseContext {
    SharedBufferState* owner = nullptr;
    size_t slot_index = 0;
  };

  std::mutex mutex;
  std::array<Slot, kSlotCount> slots;
  std::array<ReleaseContext, kSlotCount> release_contexts;
  int latest_slot = -1;
  std::unique_ptr<flutter::TextureVariant> texture_variant;

  SharedBufferState() {
    for (size_t i = 0; i < kSlotCount; ++i) {
      release_contexts[i].owner = this;
      release_contexts[i].slot_index = i;
    }
  }

  static void ReleaseSlotCallback(void* context) {
    auto* rc = reinterpret_cast<ReleaseContext*>(context);
    if (!rc || !rc->owner) {
      return;
    }
    std::lock_guard<std::mutex> lock(rc->owner->mutex);
    auto& slot = rc->owner->slots[rc->slot_index];
    if (slot.refcount > 0) {
      --slot.refcount;
    }
  }

  // Picks a slot that is neither currently published as `latest_slot` nor held
  // in-flight by Flutter's render thread.
  int AcquireWriteSlot() {
    std::lock_guard<std::mutex> lock(mutex);
    for (int i = 0; i < static_cast<int>(kSlotCount); ++i) {
      if (i != latest_slot && slots[static_cast<size_t>(i)].refcount == 0) {
        return i;
      }
    }
    return -1;
  }

  void PublishSlot(int slot_idx, uint32_t width, uint32_t height) {
    std::lock_guard<std::mutex> lock(mutex);
    auto& slot = slots[static_cast<size_t>(slot_idx)];
    slot.width = width;
    slot.height = height;
    slot.descriptor.buffer = slot.rgba.data();
    slot.descriptor.width = static_cast<size_t>(width);
    slot.descriptor.height = static_cast<size_t>(height);
    slot.descriptor.release_callback = &SharedBufferState::ReleaseSlotCallback;
    slot.descriptor.release_context =
        &release_contexts[static_cast<size_t>(slot_idx)];
    latest_slot = slot_idx;
  }

  const FlutterDesktopPixelBuffer* CopyPixelBuffer(size_t /*width*/,
                                                   size_t /*height*/) {
    std::lock_guard<std::mutex> lock(mutex);
    if (latest_slot < 0) {
      return nullptr;
    }
    auto& slot = slots[static_cast<size_t>(latest_slot)];
    if (slot.width == 0 || slot.height == 0 || slot.rgba.empty()) {
      return nullptr;
    }
    ++slot.refcount;
    return &slot.descriptor;
  }
};

LaeShmTexture::LaeShmTexture(flutter::TextureRegistrar* registrar)
    : registrar_(registrar) {}

LaeShmTexture::~LaeShmTexture() {
  Stop();
}

int64_t LaeShmTexture::Start(int instance_id, int target_fps) {
  if (!registrar_) {
    return -1;
  }

  Stop();

  const int clamped_fps = std::clamp(target_fps, 5, 60);
  auto state = std::make_shared<SharedBufferState>();
  SharedBufferState* raw_state = state.get();

  state->texture_variant = std::make_unique<flutter::TextureVariant>(
      flutter::PixelBufferTexture(
          [raw_state](size_t width,
                      size_t height) -> const FlutterDesktopPixelBuffer* {
            return raw_state->CopyPixelBuffer(width, height);
          }));

  const int64_t tid = registrar_->RegisterTexture(state->texture_variant.get());
  if (tid < 0) {
    return -1;
  }

  state_ = std::move(state);
  texture_id_.store(tid, std::memory_order_release);
  stop_requested_.store(false, std::memory_order_release);
  running_.store(true, std::memory_order_release);

  worker_ = std::thread(&LaeShmTexture::CaptureLoop, this, state_, instance_id,
                        clamped_fps, tid);
  return tid;
}

void LaeShmTexture::Stop() {
  stop_requested_.store(true, std::memory_order_release);
  if (worker_.joinable()) {
    worker_.join();
  }
  running_.store(false, std::memory_order_release);

  const int64_t tid = texture_id_.exchange(-1, std::memory_order_acq_rel);
  auto state_keepalive = std::move(state_);
  if (tid >= 0 && registrar_) {
    // Keep SharedBufferState (and its TextureVariant + pixel buffers) alive
    // until Flutter finishes asynchronous unregistration on the render thread.
    registrar_->UnregisterTexture(tid, [state_keepalive]() {});
  }
}

bool LaeShmTexture::IsRunning() const {
  return running_.load(std::memory_order_acquire);
}

int64_t LaeShmTexture::texture_id() const {
  return texture_id_.load(std::memory_order_acquire);
}

void LaeShmTexture::CaptureLoop(std::shared_ptr<SharedBufferState> state,
                                int instance_id,
                                int target_fps,
                                int64_t tid) {
  ShmReader reader;
  uint64_t last_seq = 0;
  const auto frame_period =
      std::chrono::milliseconds(std::max(1, 1000 / target_fps));

  while (!stop_requested_.load(std::memory_order_acquire)) {
    const auto tick_start = std::chrono::steady_clock::now();

    if (!reader.IsAlive()) {
      reader.Close();
      last_seq = 0;
      if (!reader.TryOpen(instance_id)) {
        // SHM not up yet (e.g. VM booting); retry gently without busy spin.
        for (int i = 0; i < 10 && !stop_requested_.load(std::memory_order_acquire);
             ++i) {
          Sleep(20);
        }
        continue;
      }
    }

    const int write_slot = state->AcquireWriteSlot();
    if (write_slot >= 0) {
      uint32_t w = 0;
      uint32_t h = 0;
      uint64_t seq = last_seq;
      const int rc = reader.ReadLatestFrame(
          last_seq, state->slots[static_cast<size_t>(write_slot)].rgba, &w, &h,
          &seq);
      if (rc > 0) {
        last_seq = seq;
        state->PublishSlot(write_slot, w, h);
        if (!stop_requested_.load(std::memory_order_acquire) && registrar_) {
          registrar_->MarkTextureFrameAvailable(tid);
        }
      } else if (rc < 0) {
        reader.Close();
        last_seq = 0;
      }
    }

    const auto elapsed = std::chrono::steady_clock::now() - tick_start;
    if (elapsed < frame_period) {
      const auto remain_ms =
          std::chrono::duration_cast<std::chrono::milliseconds>(frame_period -
                                                                elapsed)
              .count();
      if (remain_ms > 0) {
        Sleep(static_cast<DWORD>(remain_ms));
      }
    }
  }

  reader.Close();
}
