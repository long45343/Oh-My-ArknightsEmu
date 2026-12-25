#include "lae_recorder.h"

#include <codecapi.h>
#include <mfapi.h>
#include <mferror.h>
#include <mfidl.h>
#include <mfreadwrite.h>

#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <vector>

#include "lae_shm_frame.h"

namespace {

constexpr DWORD kInitialFrameWakeTimeoutMs = 1500;
constexpr DWORD kSteadyFrameWakeTimeoutMs = 12;
constexpr int kMaxSeqlockRetries = 4;
constexpr int64_t kHnsPerSecond = 10000000LL;

template <typename T>
void ComRelease(T*& ptr) {
  if (ptr) {
    ptr->Release();
    ptr = nullptr;
  }
}

inline uint64_t ReadU64(const volatile uint64_t* ptr) {
  uint64_t v = *ptr;
  MemoryBarrier();
  return v;
}

inline void WriteU64(volatile uint64_t* ptr, uint64_t value) {
  InterlockedExchange64(reinterpret_cast<volatile LONG64*>(ptr),
                        static_cast<LONG64>(value));
}

inline uint8_t ClampByte(int v) {
  if (v < 0) return 0;
  if (v > 255) return 255;
  return static_cast<uint8_t>(v);
}

std::wstring ParentDir(const std::wstring& path) {
  size_t pos = path.find_last_of(L"\\/");
  if (pos == std::wstring::npos) {
    return L"";
  }
  return path.substr(0, pos);
}

bool EnsureDirectoryRecursive(const std::wstring& dir) {
  if (dir.empty()) {
    return false;
  }
  DWORD attrs = GetFileAttributesW(dir.c_str());
  if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY)) {
    return true;
  }
  size_t pos = dir.find_last_of(L"\\/");
  if (pos != std::wstring::npos && pos > 0) {
    std::wstring parent = dir.substr(0, pos);
    if (!(parent.size() == 2 && parent[1] == L':')) {
      if (!EnsureDirectoryRecursive(parent)) {
        return false;
      }
    }
  }
  if (CreateDirectoryW(dir.c_str(), nullptr)) {
    return true;
  }
  return GetLastError() == ERROR_ALREADY_EXISTS;
}

std::string FormatHrError(const char* prefix, HRESULT hr) {
  char buf[128] = {};
  std::snprintf(buf, sizeof(buf), "%s (0x%08lX)", prefix,
                static_cast<unsigned long>(hr));
  return std::string(buf);
}

// Persistent SHM reader handle used throughout a recording session.
struct ShmSession {
  HANDLE h_map = nullptr;
  void* view = nullptr;
  LaeShmHeader* hdr = nullptr;
  HANDLE h_proc = nullptr;
  HANDLE h_req = nullptr;
  HANDLE h_ack = nullptr;
  uint32_t producer_pid = 0;

  ~ShmSession() { Close(); }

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

  bool IsProducerAlive() const {
    if (!hdr || producer_pid == 0 || hdr->producer_pid != producer_pid) {
      return false;
    }
    if (h_proc) {
      return WaitForSingleObject(h_proc, 0) == WAIT_TIMEOUT;
    }
    return true;
  }

  bool Open(int instance_id, std::string* error_out) {
    Close();
    wchar_t map_name[128] = {};
    if (lae_shm_format_map_name(map_name, 128, instance_id) < 0) {
      if (error_out) *error_out = "invalid_instance_id";
      return false;
    }

    h_map = OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, map_name);
    if (!h_map) {
      if (error_out) *error_out = "shm_not_available";
      return false;
    }

    view = MapViewOfFile(h_map, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, 0);
    if (!view) {
      Close();
      if (error_out) *error_out = "shm_map_failed";
      return false;
    }

    MEMORY_BASIC_INFORMATION mbi = {};
    if (VirtualQuery(view, &mbi, sizeof(mbi)) == 0 ||
        mbi.RegionSize < LAE_SHM_HEADER_BYTES) {
      Close();
      if (error_out) *error_out = "shm_invalid_size";
      return false;
    }

    hdr = reinterpret_cast<LaeShmHeader*>(view);
    if (hdr->magic != LAE_SHM_MAGIC || hdr->version != LAE_SHM_VERSION ||
        hdr->header_bytes != LAE_SHM_HEADER_BYTES || hdr->slot_bytes < 4u) {
      Close();
      if (error_out) *error_out = "shm_invalid_header";
      return false;
    }

    const uint64_t required = static_cast<uint64_t>(hdr->header_bytes) +
                              2ull * static_cast<uint64_t>(hdr->slot_bytes);
    if (mbi.RegionSize < required) {
      Close();
      if (error_out) *error_out = "shm_truncated";
      return false;
    }

    producer_pid = hdr->producer_pid;
    if (producer_pid == 0) {
      Close();
      if (error_out) *error_out = "producer_not_alive";
      return false;
    }

    h_proc = OpenProcess(SYNCHRONIZE, FALSE, producer_pid);
    if (!IsProducerAlive()) {
      Close();
      if (error_out) *error_out = "producer_not_alive";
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

  // Returns true if a valid frame is available. If `frame_seq` equals
  // `last_seq` and `out_changed` is provided, skips memcpy and sets
  // `*out_changed = false` so the caller can reuse the previously converted
  // NV12 buffer on static screens.
  bool CaptureFrame(DWORD wake_timeout_ms,
                    uint64_t last_seq,
                    std::vector<uint8_t>& rgba_buf,
                    uint32_t* out_w,
                    uint32_t* out_h,
                    uint64_t* out_seq,
                    bool* out_changed,
                    std::string* error_out) {
    if (!IsProducerAlive()) {
      if (error_out) *error_out = "producer_exited";
      return false;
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
      while ((GetTickCount64() - start_ms) < wake_timeout_ms) {
        if (!IsProducerAlive()) {
          if (error_out) *error_out = "producer_exited";
          return false;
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

    const uint64_t cur_global_seq = ReadU64(&hdr->frame_seq);
    if (cur_global_seq == 0) {
      if (error_out) *error_out = "no_frame_yet";
      return false;
    }

    if (last_seq != 0 && cur_global_seq == last_seq && !rgba_buf.empty()) {
      if (out_seq) *out_seq = last_seq;
      if (out_changed) *out_changed = false;
      return true;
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
      rgba_buf.resize(static_cast<size_t>(need));
      std::memcpy(rgba_buf.data(), src, static_cast<size_t>(need));

      MemoryBarrier();
      const uint64_t seq2 = ReadU64(&meta->frame_seq);
      if (seq1 != 0 && seq1 == seq2) {
        if (out_w) *out_w = w;
        if (out_h) *out_h = h;
        if (out_seq) *out_seq = seq2;
        if (out_changed) *out_changed = true;
        return true;
      }
    }

    if (error_out) *error_out = "seqlock_busy";
    return false;
  }
};

// Converts top-down RGBA8888 (src_w x src_h) to top-down limited-range BT.709
// NV12 (dst_w x dst_h, both even). If source dimensions differ from destination
// dimensions (e.g. guest display mode change mid-recording), scales cleanly
// with nearest-neighbor sampling so the encoder never stalls.
void ConvertRgbaToNv12(const uint8_t* rgba,
                       uint32_t src_w,
                       uint32_t src_h,
                       uint8_t* nv12,
                       uint32_t dst_w,
                       uint32_t dst_h) {
  uint8_t* y_plane = nv12;
  uint8_t* uv_plane = nv12 + static_cast<size_t>(dst_w) * dst_h;
  const uint32_t src_stride = src_w * 4u;

  if (src_w >= dst_w && src_h >= dst_h &&
      (src_w - dst_w) <= 1u && (src_h - dst_h) <= 1u) {
    // Fast path: 1:1 pixel mapping (handles exact match and odd-to-even 1px trim).
    for (uint32_t y = 0; y < dst_h; y += 2) {
      const uint8_t* row0 = rgba + static_cast<size_t>(y) * src_stride;
      const uint8_t* row1 = rgba + static_cast<size_t>(y + 1u) * src_stride;
      uint8_t* y_dst0 = y_plane + static_cast<size_t>(y) * dst_w;
      uint8_t* y_dst1 = y_plane + static_cast<size_t>(y + 1u) * dst_w;
      uint8_t* uv_dst = uv_plane + static_cast<size_t>(y / 2u) * dst_w;

      for (uint32_t x = 0; x < dst_w; x += 2) {
        const size_t off0 = static_cast<size_t>(x) * 4u;
        const size_t off1 = off0 + 4u;

        const int r00 = row0[off0 + 0];
        const int g00 = row0[off0 + 1];
        const int b00 = row0[off0 + 2];

        const int r01 = row0[off1 + 0];
        const int g01 = row0[off1 + 1];
        const int b01 = row0[off1 + 2];

        const int r10 = row1[off0 + 0];
        const int g10 = row1[off0 + 1];
        const int b10 = row1[off0 + 2];

        const int r11 = row1[off1 + 0];
        const int g11 = row1[off1 + 1];
        const int b11 = row1[off1 + 2];

        // BT.709 limited-range luma (16..235).
        y_dst0[x] = ClampByte(((47 * r00 + 157 * g00 + 16 * b00 + 128) >> 8) + 16);
        y_dst0[x + 1u] = ClampByte(((47 * r01 + 157 * g01 + 16 * b01 + 128) >> 8) + 16);
        y_dst1[x] = ClampByte(((47 * r10 + 157 * g10 + 16 * b10 + 128) >> 8) + 16);
        y_dst1[x + 1u] = ClampByte(((47 * r11 + 157 * g11 + 16 * b11 + 128) >> 8) + 16);

        // 2x2 box-averaged BT.709 chroma (16..240).
        const int r_avg = (r00 + r01 + r10 + r11 + 2) >> 2;
        const int g_avg = (g00 + g01 + g10 + g11 + 2) >> 2;
        const int b_avg = (b00 + b01 + b10 + b11 + 2) >> 2;

        const int u = ((-26 * r_avg - 86 * g_avg + 112 * b_avg + 128) >> 8) + 128;
        const int v = ((112 * r_avg - 102 * g_avg - 10 * b_avg + 128) >> 8) + 128;

        uv_dst[x] = ClampByte(u);
        uv_dst[x + 1u] = ClampByte(v);
      }
    }
    return;
  }

  // Fallback path if guest resolution changed mid-recording.
  for (uint32_t y = 0; y < dst_h; y += 2) {
    const uint32_t sy0 =
        std::min(src_h - 1u, static_cast<uint32_t>((static_cast<uint64_t>(y) * src_h) / dst_h));
    const uint32_t sy1 =
        std::min(src_h - 1u, static_cast<uint32_t>((static_cast<uint64_t>(y + 1u) * src_h) / dst_h));
    const uint8_t* row0 = rgba + static_cast<size_t>(sy0) * src_stride;
    const uint8_t* row1 = rgba + static_cast<size_t>(sy1) * src_stride;
    uint8_t* y_dst0 = y_plane + static_cast<size_t>(y) * dst_w;
    uint8_t* y_dst1 = y_plane + static_cast<size_t>(y + 1u) * dst_w;
    uint8_t* uv_dst = uv_plane + static_cast<size_t>(y / 2u) * dst_w;

    for (uint32_t x = 0; x < dst_w; x += 2) {
      const uint32_t sx0 =
          std::min(src_w - 1u, static_cast<uint32_t>((static_cast<uint64_t>(x) * src_w) / dst_w));
      const uint32_t sx1 =
          std::min(src_w - 1u, static_cast<uint32_t>((static_cast<uint64_t>(x + 1u) * src_w) / dst_w));
      const size_t off0 = static_cast<size_t>(sx0) * 4u;
      const size_t off1 = static_cast<size_t>(sx1) * 4u;

      const int r00 = row0[off0 + 0];
      const int g00 = row0[off0 + 1];
      const int b00 = row0[off0 + 2];

      const int r01 = row0[off1 + 0];
      const int g01 = row0[off1 + 1];
      const int b01 = row0[off1 + 2];

      const int r10 = row1[off0 + 0];
      const int g10 = row1[off0 + 1];
      const int b10 = row1[off0 + 2];

      const int r11 = row1[off1 + 0];
      const int g11 = row1[off1 + 1];
      const int b11 = row1[off1 + 2];

      y_dst0[x] = ClampByte(((47 * r00 + 157 * g00 + 16 * b00 + 128) >> 8) + 16);
      y_dst0[x + 1u] = ClampByte(((47 * r01 + 157 * g01 + 16 * b01 + 128) >> 8) + 16);
      y_dst1[x] = ClampByte(((47 * r10 + 157 * g10 + 16 * b10 + 128) >> 8) + 16);
      y_dst1[x + 1u] = ClampByte(((47 * r11 + 157 * g11 + 16 * b11 + 128) >> 8) + 16);

      const int r_avg = (r00 + r01 + r10 + r11 + 2) >> 2;
      const int g_avg = (g00 + g01 + g10 + g11 + 2) >> 2;
      const int b_avg = (b00 + b01 + b10 + b11 + 2) >> 2;

      uv_dst[x] = ClampByte(((-26 * r_avg - 86 * g_avg + 112 * b_avg + 128) >> 8) + 128);
      uv_dst[x + 1u] = ClampByte(((112 * r_avg - 102 * g_avg - 10 * b_avg + 128) >> 8) + 128);
    }
  }
}

bool CreateConfiguredSinkWriter(const std::wstring& output_path,
                                uint32_t enc_w,
                                uint32_t enc_h,
                                uint32_t fps,
                                uint32_t bitrate_bps,
                                bool enable_hw,
                                IMFSinkWriter** out_writer,
                                DWORD* out_stream_index,
                                std::string* error_out) {
  IMFAttributes* attrs = nullptr;
  IMFSinkWriter* writer = nullptr;
  IMFMediaType* out_type = nullptr;
  IMFMediaType* in_type = nullptr;
  DWORD stream_idx = 0;

  auto cleanup_all = [&]() {
    ComRelease(in_type);
    ComRelease(out_type);
    ComRelease(writer);
    ComRelease(attrs);
  };

  HRESULT hr = MFCreateAttributes(&attrs, 4);
  if (FAILED(hr) || !attrs) {
    if (error_out) *error_out = FormatHrError("mf_create_attributes_failed", hr);
    cleanup_all();
    return false;
  }

  attrs->SetUINT32(MF_READWRITE_ENABLE_HARDWARE_TRANSFORMS,
                   enable_hw ? TRUE : FALSE);
  attrs->SetUINT32(MF_SINK_WRITER_DISABLE_THROTTLING, TRUE);
  attrs->SetGUID(MF_TRANSCODE_CONTAINERTYPE, MFTranscodeContainerType_MPEG4);

  hr = MFCreateSinkWriterFromURL(output_path.c_str(), nullptr, attrs, &writer);
  if (FAILED(hr) || !writer) {
    if (error_out) *error_out = FormatHrError("mf_create_sink_writer_failed", hr);
    cleanup_all();
    return false;
  }

  // Output H.264 stream type.
  hr = MFCreateMediaType(&out_type);
  if (FAILED(hr) || !out_type) {
    if (error_out) *error_out = FormatHrError("mf_create_out_type_failed", hr);
    cleanup_all();
    return false;
  }
  out_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  out_type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_H264);
  out_type->SetUINT32(MF_MT_AVG_BITRATE, bitrate_bps);
  out_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  out_type->SetUINT32(MF_MT_MPEG2_PROFILE,
                      enable_hw ? static_cast<UINT32>(eAVEncH264VProfile_High)
                                : static_cast<UINT32>(eAVEncH264VProfile_Main));
  MFSetAttributeSize(out_type, MF_MT_FRAME_SIZE, enc_w, enc_h);
  MFSetAttributeRatio(out_type, MF_MT_FRAME_RATE, fps, 1);
  MFSetAttributeRatio(out_type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
  out_type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
  out_type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
  out_type->SetUINT32(MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709);
  out_type->SetUINT32(MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709);

  hr = writer->AddStream(out_type, &stream_idx);
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHrError("mf_add_stream_failed", hr);
    cleanup_all();
    return false;
  }

  // Input top-down NV12 stream type (accepted directly by VCN/NVENC/QSV/MS-SW).
  hr = MFCreateMediaType(&in_type);
  if (FAILED(hr) || !in_type) {
    if (error_out) *error_out = FormatHrError("mf_create_in_type_failed", hr);
    cleanup_all();
    return false;
  }
  in_type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
  in_type->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
  in_type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
  in_type->SetUINT32(MF_MT_DEFAULT_STRIDE, enc_w);
  MFSetAttributeSize(in_type, MF_MT_FRAME_SIZE, enc_w, enc_h);
  MFSetAttributeRatio(in_type, MF_MT_FRAME_RATE, fps, 1);
  MFSetAttributeRatio(in_type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
  in_type->SetUINT32(MF_MT_YUV_MATRIX, MFVideoTransferMatrix_BT709);
  in_type->SetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, MFNominalRange_16_235);
  in_type->SetUINT32(MF_MT_VIDEO_PRIMARIES, MFVideoPrimaries_BT709);
  in_type->SetUINT32(MF_MT_TRANSFER_FUNCTION, MFVideoTransFunc_709);

  hr = writer->SetInputMediaType(stream_idx, in_type, nullptr);
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHrError("mf_set_input_type_failed", hr);
    cleanup_all();
    return false;
  }

  hr = writer->BeginWriting();
  if (FAILED(hr)) {
    if (error_out) *error_out = FormatHrError("mf_begin_writing_failed", hr);
    cleanup_all();
    return false;
  }

  ComRelease(in_type);
  ComRelease(out_type);
  ComRelease(attrs);
  *out_writer = writer;
  *out_stream_index = stream_idx;
  return true;
}

HRESULT WriteNv12Sample(IMFSinkWriter* writer,
                        DWORD stream_index,
                        const uint8_t* nv12_data,
                        DWORD nv12_bytes,
                        int64_t timestamp_hns,
                        int64_t duration_hns) {
  IMFMediaBuffer* media_buf = nullptr;
  IMFSample* sample = nullptr;

  HRESULT hr = MFCreateMemoryBuffer(nv12_bytes, &media_buf);
  if (FAILED(hr) || !media_buf) {
    return FAILED(hr) ? hr : E_OUTOFMEMORY;
  }

  BYTE* dst = nullptr;
  hr = media_buf->Lock(&dst, nullptr, nullptr);
  if (SUCCEEDED(hr) && dst) {
    std::memcpy(dst, nv12_data, nv12_bytes);
    media_buf->Unlock();
    hr = media_buf->SetCurrentLength(nv12_bytes);
  }

  if (SUCCEEDED(hr)) {
    hr = MFCreateSample(&sample);
  }
  if (SUCCEEDED(hr) && sample) {
    hr = sample->AddBuffer(media_buf);
  }
  if (SUCCEEDED(hr) && sample) {
    hr = sample->SetSampleTime(timestamp_hns);
  }
  if (SUCCEEDED(hr) && sample) {
    hr = sample->SetSampleDuration(duration_hns);
  }
  if (SUCCEEDED(hr) && sample) {
    hr = writer->WriteSample(stream_index, sample);
  }

  ComRelease(sample);
  ComRelease(media_buf);
  return hr;
}

}  // namespace

struct LaeRecorder::InitHandshake {
  std::mutex mutex;
  std::condition_variable cv;
  bool done = false;
  bool ok = false;
  std::string error;
};

LaeRecorder::LaeRecorder() = default;

LaeRecorder::~LaeRecorder() {
  Stop();
}

bool LaeRecorder::Start(int instance_id,
                        const std::wstring& output_path,
                        int fps,
                        int bitrate_mbps,
                        std::string* error_out) {
  if (error_out) {
    error_out->clear();
  }

  if (output_path.empty()) {
    if (error_out) *error_out = "empty_output_path";
    return false;
  }

  if (worker_.joinable()) {
    bool is_recording = false;
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      is_recording = status_.recording;
    }
    if (is_recording) {
      if (error_out) *error_out = "already_recording";
      return false;
    }
    worker_.join();
  }

  const int clamped_fps = std::clamp(fps, 15, 60);
  const int clamped_mbps = std::clamp(bitrate_mbps, 1, 50);

  std::wstring dir = ParentDir(output_path);
  if (!dir.empty() && !EnsureDirectoryRecursive(dir)) {
    if (error_out) *error_out = "create_dir_failed";
    return false;
  }

  stop_requested_.store(false, std::memory_order_release);

  InitHandshake handshake;
  worker_ = std::thread(&LaeRecorder::WorkerMain, this, instance_id,
                        output_path, clamped_fps, clamped_mbps, &handshake);

  {
    std::unique_lock<std::mutex> lock(handshake.mutex);
    handshake.cv.wait(lock, [&handshake]() { return handshake.done; });
  }

  if (!handshake.ok) {
    if (worker_.joinable()) {
      worker_.join();
    }
    if (error_out) {
      *error_out = handshake.error;
    }
    return false;
  }

  return true;
}

LaeRecorder::Status LaeRecorder::Stop() {
  stop_requested_.store(true, std::memory_order_release);
  if (worker_.joinable()) {
    worker_.join();
  }
  return GetStatus();
}

LaeRecorder::Status LaeRecorder::GetStatus() const {
  std::lock_guard<std::mutex> lock(status_mutex_);
  Status copy = status_;
  if (copy.recording && start_tick_ms_ != 0) {
    const uint64_t now_ms = GetTickCount64();
    copy.elapsed_ms = (now_ms >= start_tick_ms_) ? (now_ms - start_tick_ms_) : 0;
  }
  return copy;
}

void LaeRecorder::WorkerMain(int instance_id,
                             std::wstring output_path,
                             int fps,
                             int bitrate_mbps,
                             InitHandshake* handshake) {
  auto signal_init = [&](bool ok, const std::string& err) {
    if (!handshake) return;
    {
      std::lock_guard<std::mutex> lock(handshake->mutex);
      if (handshake->done) return;
      handshake->ok = ok;
      handshake->error = err;
      handshake->done = true;
    }
    handshake->cv.notify_all();
  };

  HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool need_co_uninit = (co_hr == S_OK || co_hr == S_FALSE);

  HRESULT mf_hr = MFStartup(MF_VERSION, MFSTARTUP_NOSOCKET);
  if (FAILED(mf_hr)) {
    std::string err = FormatHrError("mf_startup_failed", mf_hr);
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      status_.recording = false;
      status_.last_error = err;
    }
    signal_init(false, err);
    if (need_co_uninit) CoUninitialize();
    return;
  }

  ShmSession shm;
  std::string err;
  if (!shm.Open(instance_id, &err)) {
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      status_.recording = false;
      status_.last_error = err;
    }
    signal_init(false, err);
    MFShutdown();
    if (need_co_uninit) CoUninitialize();
    return;
  }

  std::vector<uint8_t> rgba_buf;
  uint32_t src_w = 0;
  uint32_t src_h = 0;
  uint64_t last_seq = 0;
  bool changed = false;

  if (!shm.CaptureFrame(kInitialFrameWakeTimeoutMs, 0, rgba_buf, &src_w, &src_h,
                        &last_seq, &changed, &err)) {
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      status_.recording = false;
      status_.last_error = err;
    }
    signal_init(false, err);
    shm.Close();
    MFShutdown();
    if (need_co_uninit) CoUninitialize();
    return;
  }

  const uint32_t enc_w = src_w & ~1u;
  const uint32_t enc_h = src_h & ~1u;
  if (enc_w < 2u || enc_h < 2u) {
    err = "invalid_frame_dimensions";
    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      status_.recording = false;
      status_.last_error = err;
    }
    signal_init(false, err);
    shm.Close();
    MFShutdown();
    if (need_co_uninit) CoUninitialize();
    return;
  }

  const uint32_t u_fps = static_cast<uint32_t>(fps);
  const uint32_t bitrate_bps = static_cast<uint32_t>(bitrate_mbps) * 1000000u;

  IMFSinkWriter* writer = nullptr;
  DWORD stream_index = 0;
  bool hw_used = true;
  if (!CreateConfiguredSinkWriter(output_path, enc_w, enc_h, u_fps, bitrate_bps,
                                  true, &writer, &stream_index, &err)) {
    // Hardware MFT unavailable or incompatible -- fall back cleanly to software MFT.
    hw_used = false;
    std::string sw_err;
    if (!CreateConfiguredSinkWriter(output_path, enc_w, enc_h, u_fps,
                                    bitrate_bps, false, &writer, &stream_index,
                                    &sw_err)) {
      err = sw_err.empty() ? err : sw_err;
      {
        std::lock_guard<std::mutex> lock(status_mutex_);
        status_.recording = false;
        status_.last_error = err;
      }
      signal_init(false, err);
      shm.Close();
      MFShutdown();
      if (need_co_uninit) CoUninitialize();
      return;
    }
    err.clear();
  }

  const size_t nv12_size =
      static_cast<size_t>(enc_w) * static_cast<size_t>(enc_h) * 3u / 2u;
  std::vector<uint8_t> nv12_buf(nv12_size, 0);
  ConvertRgbaToNv12(rgba_buf.data(), src_w, src_h, nv12_buf.data(), enc_w,
                    enc_h);

  const uint64_t start_tick = GetTickCount64();
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    status_.recording = true;
    status_.elapsed_ms = 0;
    status_.frames_written = 0;
    status_.width = enc_w;
    status_.height = enc_h;
    status_.output_path = output_path;
    status_.last_error.clear();
    start_tick_ms_ = start_tick;
    hardware_accelerated_ = hw_used;
  }

  signal_init(true, "");

  const int64_t frame_duration_hns = kHnsPerSecond / static_cast<int64_t>(u_fps);
  const auto frame_period =
      std::chrono::nanoseconds(1000000000LL / static_cast<int64_t>(u_fps));
  const auto record_start = std::chrono::steady_clock::now();
  auto next_frame_tp = record_start;

  uint64_t frames_written = 0;
  int64_t last_sample_time_hns = -1;
  std::string runtime_error;
  bool have_first_frame_ready = true;

  while (!stop_requested_.load(std::memory_order_acquire)) {
    const auto now = std::chrono::steady_clock::now();
    if (now < next_frame_tp) {
      const auto remain_ms =
          std::chrono::duration_cast<std::chrono::milliseconds>(next_frame_tp -
                                                                now)
              .count();
      if (remain_ms > 2) {
        Sleep(static_cast<DWORD>(std::min<int64_t>(remain_ms - 1, 15)));
        continue;
      }
      if (remain_ms > 0) {
        Sleep(1);
        continue;
      }
    }

    if (!have_first_frame_ready) {
      uint32_t cur_w = src_w;
      uint32_t cur_h = src_h;
      uint64_t cur_seq = last_seq;
      bool frame_changed = false;
      std::string cap_err;
      if (!shm.CaptureFrame(kSteadyFrameWakeTimeoutMs, last_seq, rgba_buf,
                            &cur_w, &cur_h, &cur_seq, &frame_changed,
                            &cap_err)) {
        if (cap_err == "producer_exited") {
          runtime_error = cap_err;
          break;
        }
        // Transient seqlock busy: reuse previous NV12 frame rather than failing.
      } else if (frame_changed) {
        src_w = cur_w;
        src_h = cur_h;
        last_seq = cur_seq;
        ConvertRgbaToNv12(rgba_buf.data(), src_w, src_h, nv12_buf.data(), enc_w,
                          enc_h);
      }
    } else {
      have_first_frame_ready = false;
    }

    const auto sample_now = std::chrono::steady_clock::now();
    int64_t sample_time_hns =
        std::chrono::duration_cast<std::chrono::nanoseconds>(sample_now -
                                                             record_start)
            .count() /
        100LL;
    if (frames_written == 0) {
      sample_time_hns = 0;
    } else if (sample_time_hns <= last_sample_time_hns) {
      sample_time_hns = last_sample_time_hns + 1;
    }

    HRESULT whr = WriteNv12Sample(writer, stream_index, nv12_buf.data(),
                                  static_cast<DWORD>(nv12_buf.size()),
                                  sample_time_hns, frame_duration_hns);
    if (FAILED(whr)) {
      runtime_error = FormatHrError("mf_write_sample_failed", whr);
      break;
    }

    last_sample_time_hns = sample_time_hns;
    ++frames_written;

    {
      std::lock_guard<std::mutex> lock(status_mutex_);
      status_.frames_written = frames_written;
      const uint64_t now_tick = GetTickCount64();
      status_.elapsed_ms =
          (now_tick >= start_tick_ms_) ? (now_tick - start_tick_ms_) : 0;
    }

    next_frame_tp += frame_period;
    const auto after_write = std::chrono::steady_clock::now();
    if (next_frame_tp + frame_period * 2 < after_write) {
      next_frame_tp = after_write;
    }
  }

  // Finalize MP4 container so the moov atom is flushed and immediately playable.
  if (writer) {
    HRESULT fin_hr = writer->Finalize();
    if (FAILED(fin_hr) && runtime_error.empty()) {
      runtime_error = FormatHrError("mf_finalize_failed", fin_hr);
    }
    ComRelease(writer);
  }

  shm.Close();
  MFShutdown();
  if (need_co_uninit) {
    CoUninitialize();
  }

  const uint64_t end_tick = GetTickCount64();
  {
    std::lock_guard<std::mutex> lock(status_mutex_);
    status_.recording = false;
    status_.frames_written = frames_written;
    status_.elapsed_ms =
        (end_tick >= start_tick_ms_) ? (end_tick - start_tick_ms_) : 0;
    if (!runtime_error.empty()) {
      status_.last_error = runtime_error;
    }
  }
}
