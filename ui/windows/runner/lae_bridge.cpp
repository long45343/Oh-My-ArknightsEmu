#include "lae_bridge.h"

#include <commdlg.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <wincodec.h>
#include <xinput.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <vector>

#include "lae_shm_frame.h"
#include "win32_window.h"

namespace {

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif
#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif
#ifndef DWMWA_BORDER_COLOR
#define DWMWA_BORDER_COLOR 34
#endif
#ifndef DWMWA_SYSTEMBACKDROP_TYPE
#define DWMWA_SYSTEMBACKDROP_TYPE 38
#endif
#ifndef DWMWCP_ROUND
#define DWMWCP_ROUND 2
#endif
#ifndef DWMSBT_MAINWINDOW
#define DWMSBT_MAINWINDOW 2
#endif

constexpr UINT_PTR kShutdownTimerId = 0x51A1;
constexpr UINT kShutdownTimeoutMs = 30000;
constexpr DWORD kShmWakeTimeoutMs = 250;
constexpr int kMaxSeqlockRetries = 4;
constexpr const wchar_t kTooltipClassName[] = L"LAE_NATIVE_TOOLTIP";
constexpr UINT_PTR kCmdRestartVm = 1;
constexpr UINT_PTR kCmdShutdownExit = 2;

struct TooltipData {
  std::wstring text;
  bool dark = true;
};

LRESULT CALLBACK TooltipWndProc(HWND hwnd,
                                UINT msg,
                                WPARAM wparam,
                                LPARAM lparam) noexcept {
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    return TRUE;
  }
  auto* data = reinterpret_cast<TooltipData*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (msg == WM_PAINT) {
    PAINTSTRUCT ps = {};
    HDC hdc = BeginPaint(hwnd, &ps);
    RECT rc = {};
    GetClientRect(hwnd, &rc);

    const bool dark = data ? data->dark : true;
    const COLORREF bg = dark ? RGB(43, 43, 43) : RGB(255, 255, 255);
    const COLORREF border = dark ? RGB(69, 69, 69) : RGB(212, 212, 212);
    const COLORREF fg = dark ? RGB(243, 243, 243) : RGB(26, 26, 26);

    HBRUSH brush = CreateSolidBrush(bg);
    HPEN pen = CreatePen(PS_SOLID, 1, border);
    HGDIOBJ old_brush = SelectObject(hdc, brush);
    HGDIOBJ old_pen = SelectObject(hdc, pen);
    Rectangle(hdc, rc.left, rc.top, rc.right, rc.bottom);
    SelectObject(hdc, old_brush);
    SelectObject(hdc, old_pen);
    DeleteObject(brush);
    DeleteObject(pen);

    if (data && !data->text.empty()) {
      int dpi = static_cast<int>(GetDeviceCaps(hdc, LOGPIXELSY));
      int font_h = -MulDiv(9, dpi > 0 ? dpi : 96, 72);
      HFONT font = CreateFontW(font_h, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                               DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                               CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                               DEFAULT_PITCH | FF_DONTCARE,
                               L"Microsoft YaHei UI");
      HGDIOBJ old_font = SelectObject(hdc, font);
      SetBkMode(hdc, TRANSPARENT);
      SetTextColor(hdc, fg);
      DrawTextW(hdc, data->text.c_str(), -1, &rc,
                DT_SINGLELINE | DT_VCENTER | DT_CENTER | DT_NOPREFIX);
      SelectObject(hdc, old_font);
      DeleteObject(font);
    }

    EndPaint(hwnd, &ps);
    return 0;
  }
  if (msg == WM_ERASEBKGND) {
    return 1;
  }
  if (msg == WM_NCDESTROY && data) {
    delete data;
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

bool RegisterTooltipClass() {
  static bool registered = false;
  if (registered) {
    return true;
  }
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.style = CS_DROPSHADOW;
  wc.lpfnWndProc = TooltipWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.lpszClassName = kTooltipClassName;
  if (RegisterClassExW(&wc) != 0 ||
      GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
    registered = true;
    return true;
  }
  return false;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return L"";
  }
  int len = MultiByteToWideChar(CP_UTF8, 0, utf8.data(),
                                static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) {
    return L"";
  }
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

std::string WideToUtf8(const std::wstring& wide) {
  if (wide.empty()) {
    return "";
  }
  int len = WideCharToMultiByte(CP_UTF8, 0, wide.data(),
                                static_cast<int>(wide.size()), nullptr, 0,
                                nullptr, nullptr);
  if (len <= 0) {
    return "";
  }
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(CP_UTF8, 0, wide.data(), static_cast<int>(wide.size()),
                      out.data(), len, nullptr, nullptr);
  return out;
}

bool PathExists(const std::wstring& path) {
  if (path.empty()) {
    return false;
  }
  DWORD attrs = GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES;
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

std::wstring ParentDir(const std::wstring& path) {
  size_t pos = path.find_last_of(L"\\/");
  if (pos == std::wstring::npos) {
    return L"";
  }
  return path.substr(0, pos);
}

std::wstring JoinPath(const std::wstring& base, const std::wstring& rel) {
  if (base.empty()) {
    return rel;
  }
  if (base.back() == L'\\' || base.back() == L'/') {
    return base + rel;
  }
  return base + L"\\" + rel;
}

std::wstring ToLowerWide(std::wstring s) {
  for (wchar_t& c : s) {
    if (c >= L'A' && c <= L'Z') {
      c = static_cast<wchar_t>(c - L'A' + L'a');
    }
  }
  return s;
}

bool EndsWithApk(const std::wstring& path) {
  std::wstring low = ToLowerWide(path);
  return low.size() >= 4 && low.compare(low.size() - 4, 4, L".apk") == 0;
}

std::string GetStringArg(const flutter::EncodableMap& map,
                         const char* key,
                         const std::string& fallback = "") {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* s = std::get_if<std::string>(&it->second)) {
      return *s;
    }
  }
  return fallback;
}

int GetIntArg(const flutter::EncodableMap& map, const char* key, int fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* v = std::get_if<int32_t>(&it->second)) {
      return *v;
    }
    if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
      return static_cast<int>(*v64);
    }
  }
  return fallback;
}

double GetDoubleArg(const flutter::EncodableMap& map,
                    const char* key,
                    double fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* d = std::get_if<double>(&it->second)) {
      return *d;
    }
    if (const auto* v = std::get_if<int32_t>(&it->second)) {
      return static_cast<double>(*v);
    }
    if (const auto* v64 = std::get_if<int64_t>(&it->second)) {
      return static_cast<double>(*v64);
    }
  }
  return fallback;
}

bool GetBoolArg(const flutter::EncodableMap& map,
                const char* key,
                bool fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it != map.end()) {
    if (const auto* b = std::get_if<bool>(&it->second)) {
      return *b;
    }
  }
  return fallback;
}

bool SendPipeLine(int instance_id,
                  const std::string& line,
                  std::string& reply_out,
                  double& rtt_ms) {
  wchar_t pipe_name[128] = {};
  if (lae_shm_format_ctrl_pipe_name(pipe_name, 128, instance_id) < 0) {
    return false;
  }

  auto t0 = std::chrono::steady_clock::now();
  HANDLE h_pipe = CreateFileW(pipe_name, GENERIC_READ | GENERIC_WRITE, 0,
                              nullptr, OPEN_EXISTING, 0, nullptr);
  if (h_pipe == INVALID_HANDLE_VALUE) {
    if (GetLastError() == ERROR_PIPE_BUSY) {
      if (!WaitNamedPipeW(pipe_name, 200)) {
        return false;
      }
      h_pipe = CreateFileW(pipe_name, GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                           OPEN_EXISTING, 0, nullptr);
    }
    if (h_pipe == INVALID_HANDLE_VALUE) {
      return false;
    }
  }

  std::string payload = line;
  if (payload.empty() || payload.back() != '\n') {
    payload.push_back('\n');
  }

  DWORD written = 0;
  BOOL write_ok = WriteFile(h_pipe, payload.data(),
                            static_cast<DWORD>(payload.size()), &written,
                            nullptr);
  if (!write_ok || written != static_cast<DWORD>(payload.size())) {
    CloseHandle(h_pipe);
    return false;
  }

  reply_out.clear();
  auto read_start = std::chrono::steady_clock::now();
  while (reply_out.size() < 65536) {
    DWORD avail = 0;
    if (!PeekNamedPipe(h_pipe, nullptr, 0, nullptr, &avail, nullptr)) {
      break;
    }
    if (avail == 0) {
      auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                         std::chrono::steady_clock::now() - read_start)
                         .count();
      if (elapsed >= 1500) {
        break;
      }
      Sleep(2);
      continue;
    }
    char ch = 0;
    DWORD read_bytes = 0;
    if (!ReadFile(h_pipe, &ch, 1, &read_bytes, nullptr) || read_bytes == 0) {
      break;
    }
    if (ch == '\n') {
      break;
    }
    reply_out.push_back(ch);
  }

  CloseHandle(h_pipe);
  auto t1 = std::chrono::steady_clock::now();
  rtt_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();
  return !reply_out.empty();
}

inline uint64_t ReadU64(const volatile uint64_t* ptr) {
  // Aligned 64-bit loads are naturally atomic on x86-64 and must NOT issue
  // lock cmpxchg on FILE_MAP_READ (PAGE_READONLY) shared memory mappings.
  uint64_t v = *ptr;
  MemoryBarrier();
  return v;
}

inline void WriteU64(volatile uint64_t* ptr, uint64_t value) {
  InterlockedExchange64(reinterpret_cast<volatile LONG64*>(ptr),
                        static_cast<LONG64>(value));
}

struct ShmFrameRead {
  bool ok = false;
  uint32_t width = 0;
  uint32_t height = 0;
  uint64_t frame_seq = 0;
  std::vector<uint8_t> rgba;
  std::string error;
};

ShmFrameRead ReadShmFrameInternal(int instance_id) {
  ShmFrameRead out;
  wchar_t map_name[128] = {};
  if (lae_shm_format_map_name(map_name, 128, instance_id) < 0) {
    out.error = "invalid_instance_id";
    return out;
  }

  HANDLE h_map =
      OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, map_name);
  if (!h_map) {
    out.error = "shm_not_available";
    return out;
  }

  void* view = MapViewOfFile(h_map, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, 0);
  if (!view) {
    CloseHandle(h_map);
    out.error = "shm_map_failed";
    return out;
  }

  MEMORY_BASIC_INFORMATION mbi = {};
  if (VirtualQuery(view, &mbi, sizeof(mbi)) == 0 ||
      mbi.RegionSize < LAE_SHM_HEADER_BYTES) {
    UnmapViewOfFile(view);
    CloseHandle(h_map);
    out.error = "shm_invalid_size";
    return out;
  }

  auto* hdr = reinterpret_cast<LaeShmHeader*>(view);
  if (hdr->magic != LAE_SHM_MAGIC || hdr->version != LAE_SHM_VERSION ||
      hdr->header_bytes != LAE_SHM_HEADER_BYTES || hdr->slot_bytes < 4u) {
    UnmapViewOfFile(view);
    CloseHandle(h_map);
    out.error = "shm_invalid_header";
    return out;
  }

  uint64_t required = static_cast<uint64_t>(hdr->header_bytes) +
                      2ull * static_cast<uint64_t>(hdr->slot_bytes);
  if (mbi.RegionSize < required) {
    UnmapViewOfFile(view);
    CloseHandle(h_map);
    out.error = "shm_truncated";
    return out;
  }

  uint32_t pid = hdr->producer_pid;
  HANDLE h_proc = pid != 0 ? OpenProcess(SYNCHRONIZE, FALSE, pid) : nullptr;
  auto producer_alive = [&]() -> bool {
    if (hdr->producer_pid == 0 || hdr->producer_pid != pid) {
      return false;
    }
    if (h_proc) {
      return WaitForSingleObject(h_proc, 0) == WAIT_TIMEOUT;
    }
    return pid != 0;
  };

  if (!producer_alive()) {
    if (h_proc) CloseHandle(h_proc);
    UnmapViewOfFile(view);
    CloseHandle(h_map);
    out.error = "producer_not_alive";
    return out;
  }

  wchar_t req_name[128] = {};
  wchar_t ack_name[128] = {};
  HANDLE h_req = nullptr;
  HANDLE h_ack = nullptr;
  if (lae_shm_format_req_event_name(req_name, 128, instance_id) >= 0) {
    h_req = OpenEventW(EVENT_MODIFY_STATE, FALSE, req_name);
  }
  if (lae_shm_format_ack_event_name(ack_name, 128, instance_id) >= 0) {
    h_ack = OpenEventW(SYNCHRONIZE, FALSE, ack_name);
  }

  WriteU64(&hdr->last_reader_ping_ms, GetTickCount64());

  uint64_t posted = ReadU64(&hdr->posted_frame_seq);
  uint64_t exported = ReadU64(&hdr->exported_post_seq);
  uint64_t fseq = ReadU64(&hdr->frame_seq);
  if (fseq == 0 || exported < posted) {
    InterlockedIncrement64(
        reinterpret_cast<volatile LONG64*>(&hdr->request_seq));
    if (h_req) {
      SetEvent(h_req);
    }
    uint64_t start_ms = GetTickCount64();
    while ((GetTickCount64() - start_ms) < kShmWakeTimeoutMs) {
      if (!producer_alive()) {
        break;
      }
      uint64_t cur_exp = ReadU64(&hdr->exported_post_seq);
      uint64_t cur_fseq = ReadU64(&hdr->frame_seq);
      if ((fseq == 0 && cur_fseq > 0) || (fseq != 0 && cur_exp >= posted)) {
        break;
      }
      if (h_ack) {
        WaitForSingleObject(h_ack, 10);
      } else {
        Sleep(2);
      }
    }
  }

  if (ReadU64(&hdr->frame_seq) == 0) {
    out.error = "no_frame_yet";
  } else {
    for (int attempt = 0; attempt < kMaxSeqlockRetries; ++attempt) {
      uint32_t slot = hdr->active_slot & 1u;
      const LaeShmSlotMeta* meta = &hdr->slots[slot];
      uint64_t seq1 = ReadU64(&meta->frame_seq);
      MemoryBarrier();

      uint32_t w = meta->width;
      uint32_t h = meta->height;
      uint64_t need = static_cast<uint64_t>(w) * static_cast<uint64_t>(h) * 4ull;
      if (w == 0 || h == 0 || need > hdr->slot_bytes) {
        continue;
      }

      const uint8_t* src = lae_shm_slot_ptr_const(hdr, slot);
      out.rgba.resize(static_cast<size_t>(need));
      std::memcpy(out.rgba.data(), src, static_cast<size_t>(need));

      MemoryBarrier();
      uint64_t seq2 = ReadU64(&meta->frame_seq);
      if (seq1 != 0 && seq1 == seq2) {
        out.ok = true;
        out.width = w;
        out.height = h;
        out.frame_seq = seq2;
        out.error.clear();
        break;
      }
    }
    if (!out.ok && out.error.empty()) {
      out.error = "seqlock_busy";
    }
  }

  if (h_req) CloseHandle(h_req);
  if (h_ack) CloseHandle(h_ack);
  if (h_proc) CloseHandle(h_proc);
  UnmapViewOfFile(view);
  CloseHandle(h_map);
  return out;
}

bool EncodeRgbaToPngFile(const std::wstring& output_path,
                         uint32_t width,
                         uint32_t height,
                         const std::vector<uint8_t>& rgba,
                         std::string& error_out) {
  std::wstring dir = ParentDir(output_path);
  if (!dir.empty() && !EnsureDirectoryRecursive(dir)) {
    error_out = "create_dir_failed";
    return false;
  }

  HRESULT co_hr = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  bool need_uninit = (co_hr == S_OK || co_hr == S_FALSE);

  IWICImagingFactory* factory = nullptr;
  IWICStream* stream = nullptr;
  IWICBitmapEncoder* encoder = nullptr;
  IWICBitmapFrameEncode* frame = nullptr;

  auto cleanup = [&]() {
    if (frame) frame->Release();
    if (encoder) encoder->Release();
    if (stream) stream->Release();
    if (factory) factory->Release();
    if (need_uninit) CoUninitialize();
  };

  HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&factory));
  if (FAILED(hr) || !factory) {
    error_out = "wic_factory_failed";
    cleanup();
    return false;
  }

  hr = factory->CreateStream(&stream);
  if (FAILED(hr) || !stream) {
    error_out = "wic_stream_failed";
    cleanup();
    return false;
  }

  hr = stream->InitializeFromFilename(output_path.c_str(), GENERIC_WRITE);
  if (FAILED(hr)) {
    error_out = "wic_open_file_failed";
    cleanup();
    return false;
  }

  hr = factory->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder);
  if (FAILED(hr) || !encoder) {
    error_out = "wic_encoder_failed";
    cleanup();
    return false;
  }

  hr = encoder->Initialize(stream, WICBitmapEncoderNoCache);
  if (FAILED(hr)) {
    error_out = "wic_encoder_init_failed";
    cleanup();
    return false;
  }

  hr = encoder->CreateNewFrame(&frame, nullptr);
  if (FAILED(hr) || !frame) {
    error_out = "wic_frame_failed";
    cleanup();
    return false;
  }

  hr = frame->Initialize(nullptr);
  if (FAILED(hr)) {
    error_out = "wic_frame_init_failed";
    cleanup();
    return false;
  }

  hr = frame->SetSize(width, height);
  if (FAILED(hr)) {
    error_out = "wic_set_size_failed";
    cleanup();
    return false;
  }

  WICPixelFormatGUID format = GUID_WICPixelFormat32bppRGBA;
  hr = frame->SetPixelFormat(&format);
  if (FAILED(hr)) {
    error_out = "wic_set_format_failed";
    cleanup();
    return false;
  }

  UINT stride = width * 4u;
  UINT total_bytes = static_cast<UINT>(rgba.size());
  if (IsEqualGUID(format, GUID_WICPixelFormat32bppRGBA)) {
    hr = frame->WritePixels(height, stride, total_bytes,
                            const_cast<BYTE*>(rgba.data()));
  } else if (IsEqualGUID(format, GUID_WICPixelFormat32bppBGRA)) {
    std::vector<uint8_t> bgra(rgba);
    for (size_t i = 0; i + 3 < bgra.size(); i += 4) {
      std::swap(bgra[i], bgra[i + 2]);
    }
    hr = frame->WritePixels(height, stride, total_bytes, bgra.data());
  } else {
    error_out = "wic_unsupported_pixel_format";
    cleanup();
    return false;
  }

  if (FAILED(hr)) {
    error_out = "wic_write_pixels_failed";
    cleanup();
    return false;
  }

  hr = frame->Commit();
  if (FAILED(hr)) {
    error_out = "wic_frame_commit_failed";
    cleanup();
    return false;
  }

  hr = encoder->Commit();
  if (FAILED(hr)) {
    error_out = "wic_encoder_commit_failed";
    cleanup();
    return false;
  }

  cleanup();
  return true;
}

std::vector<wchar_t> BuildEnvBlock(
    const std::vector<std::pair<std::wstring, std::wstring>>& overrides,
    const std::vector<std::wstring>& removals) {
  struct CaseInsensitiveLess {
    bool operator()(const std::wstring& a, const std::wstring& b) const {
      return _wcsicmp(a.c_str(), b.c_str()) < 0;
    }
  };
  std::map<std::wstring, std::wstring, CaseInsensitiveLess> env_map;

  LPWCH raw = GetEnvironmentStringsW();
  if (raw) {
    const wchar_t* p = raw;
    while (*p != L'\0') {
      std::wstring entry(p);
      size_t len = entry.size();
      p += len + 1;
      size_t eq = entry.find(L'=');
      if (eq != std::wstring::npos && eq > 0) {
        env_map[entry.substr(0, eq)] = entry.substr(eq + 1);
      }
    }
    FreeEnvironmentStringsW(raw);
  }

  for (const auto& k : removals) {
    env_map.erase(k);
  }
  for (const auto& kv : overrides) {
    env_map[kv.first] = kv.second;
  }

  std::vector<wchar_t> block;
  for (const auto& kv : env_map) {
    std::wstring line = kv.first + L"=" + kv.second;
    block.insert(block.end(), line.begin(), line.end());
    block.push_back(L'\0');
  }
  block.push_back(L'\0');
  return block;
}

}  // namespace

void LaeBridge::SharedState::PostToUi(std::function<void()> fn) {
  HWND target = nullptr;
  {
    std::lock_guard<std::mutex> lock(cb_mutex);
    if (!alive.load()) {
      return;
    }
    target = hwnd.load();
    if (!target) {
      return;
    }
    cb_queue.push_back(std::move(fn));
  }
  PostMessageW(target, WM_LAE_POST_CALLBACK, 0, 0);
}

LaeBridge::LaeBridge(Win32Window* host_window,
                     flutter::BinaryMessenger* messenger,
                     flutter::TextureRegistrar* texture_registrar)
    : host_window_(host_window),
      shared_(std::make_shared<SharedState>()),
      recorder_(std::make_shared<LaeRecorder>()),
      recorder_op_mutex_(std::make_shared<std::mutex>()),
      shm_texture_(std::make_unique<LaeShmTexture>(texture_registrar)),
      hud_overlay_(std::make_unique<LaeHudOverlay>()) {
  HWND hwnd = host_window_->GetHandle();
  shared_->hwnd.store(hwnd);

  std::wstring repo_root = FindRepoRoot();
  if (!repo_root.empty() &&
      GetEnvironmentVariableW(L"ADB_VENDOR_KEYS", nullptr, 0) == 0) {
    std::wstring adbkey = JoinPath(repo_root, L"bin\\adbkey");
    if (PathExists(adbkey)) {
      SetEnvironmentVariableW(L"ADB_VENDOR_KEYS", adbkey.c_str());
    }
  }

  DragAcceptFiles(hwnd, TRUE);
  ApplyTheme(true);
  if (hud_overlay_ && hwnd) {
    hud_overlay_->Create(hwnd);
  }

  channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "lae/native",
          &flutter::StandardMethodCodec::GetInstance());

  channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        HandleMethodCall(call, std::move(result));
      });

  rect_worker_ = std::thread([this]() { RectWorkerLoop(); });
}

LaeBridge::~LaeBridge() {
  ShutdownForDestroy();
}

void LaeBridge::ShutdownForDestroy() {
  if (!shared_->alive.exchange(false)) {
    return;
  }

  if (host_window_) {
    host_window_->SetKeyForwardTarget(nullptr);
  }

  HWND hwnd = shared_->hwnd.load();
  if (hwnd && shutdown_timer_id_ != 0) {
    KillTimer(hwnd, shutdown_timer_id_);
    shutdown_timer_id_ = 0;
  }

  if (tooltip_hwnd_) {
    DestroyWindow(tooltip_hwnd_);
    tooltip_hwnd_ = nullptr;
  }

  if (hud_overlay_) {
    hud_overlay_->Destroy();
    hud_overlay_.reset();
  }

  if (shm_texture_) {
    shm_texture_->Stop();
    shm_texture_.reset();
  }

  if (recorder_ && recorder_op_mutex_) {
    std::lock_guard<std::mutex> lock(*recorder_op_mutex_);
    recorder_->Stop();
  }

  {
    std::lock_guard<std::mutex> lock(shared_->rect_mutex);
    shared_->stop_rect_worker = true;
  }
  shared_->rect_cv.notify_all();
  if (rect_worker_.joinable()) {
    rect_worker_.join();
  }

  ForceTerminateJob();

  if (child_thread_) {
    CloseHandle(child_thread_);
    child_thread_ = nullptr;
  }
  if (child_process_) {
    CloseHandle(child_process_);
    child_process_ = nullptr;
  }

  if (channel_) {
    channel_->SetMethodCallHandler(nullptr);
    channel_.reset();
  }
}

void LaeBridge::DrainCallbacks() {
  std::deque<std::function<void()>> batch;
  {
    std::lock_guard<std::mutex> lock(shared_->cb_mutex);
    batch.swap(shared_->cb_queue);
  }
  for (auto& fn : batch) {
    if (!shared_->alive.load()) {
      break;
    }
    if (fn) {
      fn();
    }
  }
}

void LaeBridge::InvokeDart(const std::string& method,
                           const flutter::EncodableValue& arg) {
  if (!channel_ || !shared_->alive.load()) {
    return;
  }
  channel_->InvokeMethod(method,
                         std::make_unique<flutter::EncodableValue>(arg));
}

void LaeBridge::NotifyMaximizedState() {
  HWND hwnd = host_window_->GetHandle();
  if (!hwnd) {
    return;
  }
  bool zoomed = IsZoomed(hwnd) != 0;
  if (zoomed != last_maximized_) {
    last_maximized_ = zoomed;
    InvokeDart("onMaximizedChanged", flutter::EncodableValue(zoomed));
  }
}

bool LaeBridge::HandleWindowMessage(HWND hwnd,
                                    UINT message,
                                    WPARAM wparam,
                                    LPARAM lparam,
                                    LRESULT* out_result) noexcept {
  switch (message) {
    case WM_LAE_POST_CALLBACK:
      DrainCallbacks();
      *out_result = 0;
      return true;

    case WM_LAE_CHILD_EXITED:
      OnChildExited(static_cast<DWORD>(wparam));
      *out_result = 0;
      return true;

    case WM_TIMER:
      if (wparam == kShutdownTimerId) {
        KillTimer(hwnd, kShutdownTimerId);
        shutdown_timer_id_ = 0;
        if (shutting_down_ && IsVmRunning()) {
          ForceTerminateJob();
        }
        *out_result = 0;
        return true;
      }
      break;

    case WM_SIZE:
      HideNativeTooltip();
      NotifyMaximizedState();
      if (wparam == SIZE_MINIMIZED) {
        if (hud_overlay_) {
          hud_overlay_->SetVisible(false);
        }
      } else {
        if (show_vm_ && IsVmRunning()) {
          if (!SyncCrosvmRectDirect(false, true)) {
            QueueCurrentRect(false, true);
          }
        }
        SyncHudOverlayState();
      }
      return false;

    case WM_SIZING:
      if (!IsZoomed(hwnd) && show_vm_) {
        EnforceAspectRatioOnSizing(hwnd, wparam, lparam);
        *out_result = TRUE;
        return true;
      }
      return false;

    case WM_ENTERSIZEMOVE:
      HideNativeTooltip();
      in_size_move_ = true;
      if (HWND child = ResolveCrosvmHwnd()) {
        PostMessageW(child, WM_ENTERSIZEMOVE, 0, 0);
      }
      return false;

    case WM_EXITSIZEMOVE:
      in_size_move_ = false;
      if (show_vm_ && IsVmRunning()) {
        if (!SyncCrosvmRectDirect(false, true)) {
          QueueCurrentRect(false, true);
        }
        if (HWND child = ResolveCrosvmHwnd()) {
          PostMessageW(child, WM_EXITSIZEMOVE, 0, 0);
        }
      }
      SyncHudOverlayState();
      return false;

    case WM_MOVE:
      HideNativeTooltip();
      SyncHudOverlayState();
      return false;

    case WM_SHOWWINDOW:
      if (wparam == FALSE) {
        if (hud_overlay_) {
          hud_overlay_->SetVisible(false);
        }
      } else {
        SyncHudOverlayState();
      }
      return false;

    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE) {
        HideNativeTooltip();
        if (HWND child = ResolveCrosvmHwnd()) {
          PostMessageW(child, WM_ACTIVATE, WA_INACTIVE, 0);
        }
      }
      return false;

    case WM_PARENTNOTIFY:
      if (LOWORD(wparam) == WM_CREATE) {
        HWND created = reinterpret_cast<HWND>(lparam);
        if (created && created != host_window_->GetChildContent()) {
          crosvm_hwnd_ = created;
          UpdateKeyForwardTarget();
        }
        if (!show_vm_) {
          auto state = shared_;
          state->PostToUi([this, state]() {
            if (state->alive.load() && !show_vm_) {
              UpdateFlutterZOrder(false);
            }
          });
        }
      }
      return false;

    case WM_DROPFILES: {
      HDROP hdrop = reinterpret_cast<HDROP>(wparam);
      UINT count = DragQueryFileW(hdrop, 0xFFFFFFFF, nullptr, 0);
      flutter::EncodableList apks;
      for (UINT i = 0; i < count; ++i) {
        UINT chars = DragQueryFileW(hdrop, i, nullptr, 0);
        if (chars == 0 || chars > 4096) {
          continue;
        }
        std::wstring path(chars, L'\0');
        DragQueryFileW(hdrop, i, path.data(), chars + 1);
        if (EndsWithApk(path)) {
          apks.push_back(flutter::EncodableValue(WideToUtf8(path)));
        }
      }
      DragFinish(hdrop);
      if (!apks.empty()) {
        InvokeDart("onApkFilesDropped", flutter::EncodableValue(apks));
      }
      *out_result = 0;
      return true;
    }

    case WM_CLOSE:
      HideNativeTooltip();
      if (IsVmRunning()) {
        if (!shutting_down_) {
          close_on_exit_ = true;
          ShutdownVm(false, false);
          *out_result = 0;
          return true;
        }
        // Second close click while shutting down: force terminate immediately.
        ForceTerminateJob();
      }
      return false;
  }

  return false;
}

void LaeBridge::ApplyTheme(bool dark) {
  tooltip_dark_ = dark;
  if (tooltip_hwnd_) {
    auto* data = reinterpret_cast<TooltipData*>(
        GetWindowLongPtrW(tooltip_hwnd_, GWLP_USERDATA));
    if (data) {
      data->dark = dark;
    }
    InvalidateRect(tooltip_hwnd_, nullptr, TRUE);
  }
  HWND hwnd = host_window_->GetHandle();
  if (!hwnd) {
    return;
  }
  BOOL use_dark = dark ? TRUE : FALSE;
  DwmSetWindowAttribute(hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &use_dark,
                        sizeof(use_dark));

  DWORD corner_pref = DWMWCP_ROUND;
  DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner_pref,
                        sizeof(corner_pref));

  DWORD backdrop = DWMSBT_MAINWINDOW;
  DwmSetWindowAttribute(hwnd, DWMWA_SYSTEMBACKDROP_TYPE, &backdrop,
                        sizeof(backdrop));

  COLORREF border_color = dark ? RGB(52, 52, 52) : RGB(212, 212, 212);
  DwmSetWindowAttribute(hwnd, DWMWA_BORDER_COLOR, &border_color,
                        sizeof(border_color));
}

void LaeBridge::EnsureTooltipWindow() {
  if (tooltip_hwnd_) {
    return;
  }
  HWND owner = host_window_->GetHandle();
  if (!owner || !RegisterTooltipClass()) {
    return;
  }
  auto* data = new TooltipData();
  data->dark = tooltip_dark_;
  tooltip_hwnd_ = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT,
      kTooltipClassName, L"", WS_POPUP, 0, 0, 10, 10, owner, nullptr,
      GetModuleHandleW(nullptr), data);
  if (!tooltip_hwnd_) {
    delete data;
    return;
  }
  DWORD corner_pref = DWMWCP_ROUND;
  DwmSetWindowAttribute(tooltip_hwnd_, DWMWA_WINDOW_CORNER_PREFERENCE,
                        &corner_pref, sizeof(corner_pref));
}

void LaeBridge::ShowNativeTooltip(const flutter::EncodableMap& args) {
  std::wstring text = Utf8ToWide(GetStringArg(args, "text"));
  if (text.empty()) {
    HideNativeTooltip();
    return;
  }
  EnsureTooltipWindow();
  if (!tooltip_hwnd_) {
    return;
  }
  HWND owner = host_window_->GetHandle();
  if (!owner) {
    return;
  }

  double x_log = GetDoubleArg(args, "x", 0.0);
  double y_log = GetDoubleArg(args, "y", 0.0);
  double w_log = GetDoubleArg(args, "w", 0.0);
  double h_log = GetDoubleArg(args, "h", 0.0);
  std::string placement = GetStringArg(args, "placement", "left");

  const double scale = host_window_->GetDpiScale();
  RECT anchor = {};
  anchor.left = static_cast<LONG>(x_log * scale);
  anchor.top = static_cast<LONG>(y_log * scale);
  anchor.right = static_cast<LONG>((x_log + w_log) * scale);
  anchor.bottom = static_cast<LONG>((y_log + h_log) * scale);
  MapWindowPoints(owner, nullptr, reinterpret_cast<POINT*>(&anchor), 2);

  auto* data = reinterpret_cast<TooltipData*>(
      GetWindowLongPtrW(tooltip_hwnd_, GWLP_USERDATA));
  if (data) {
    data->text = text;
    data->dark = tooltip_dark_;
  }
  tooltip_text_ = text;

  HDC hdc = GetDC(tooltip_hwnd_);
  int font_dpi = static_cast<int>(96.0 * scale);
  int font_h = -MulDiv(9, font_dpi > 0 ? font_dpi : 96, 72);
  HFONT font = CreateFontW(font_h, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE,
                           DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                           CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                           DEFAULT_PITCH | FF_DONTCARE, L"Microsoft YaHei UI");
  HGDIOBJ old_font = SelectObject(hdc, font);
  RECT calc = {0, 0, 0, 0};
  DrawTextW(hdc, text.c_str(), -1, &calc,
            DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
  SelectObject(hdc, old_font);
  DeleteObject(font);
  ReleaseDC(tooltip_hwnd_, hdc);

  const int pad_x = static_cast<int>(10.0 * scale + 0.5);
  const int pad_y = static_cast<int>(5.0 * scale + 0.5);
  const int gap = static_cast<int>(6.0 * scale + 0.5);
  const int tip_w = (calc.right - calc.left) + pad_x * 2;
  const int tip_h = (calc.bottom - calc.top) + pad_y * 2;

  int tip_x = 0;
  int tip_y = 0;
  if (placement == "below") {
    tip_x = (anchor.left + anchor.right - tip_w) / 2;
    tip_y = anchor.bottom + static_cast<int>(4.0 * scale + 0.5);
  } else {
    tip_x = anchor.left - gap - tip_w;
    tip_y = (anchor.top + anchor.bottom - tip_h) / 2;
  }

  HMONITOR mon = MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST);
  MONITORINFO mi = {};
  mi.cbSize = sizeof(mi);
  if (GetMonitorInfoW(mon, &mi)) {
    const int margin = 4;
    if (tip_x < mi.rcWork.left + margin) tip_x = mi.rcWork.left + margin;
    if (tip_y < mi.rcWork.top + margin) tip_y = mi.rcWork.top + margin;
    if (tip_x + tip_w > mi.rcWork.right - margin) {
      tip_x = mi.rcWork.right - margin - tip_w;
    }
    if (tip_y + tip_h > mi.rcWork.bottom - margin) {
      tip_y = mi.rcWork.bottom - margin - tip_h;
    }
  }

  SetWindowPos(tooltip_hwnd_, HWND_TOPMOST, tip_x, tip_y, tip_w, tip_h,
               SWP_NOACTIVATE | SWP_SHOWWINDOW);
  InvalidateRect(tooltip_hwnd_, nullptr, TRUE);
}

void LaeBridge::HideNativeTooltip() {
  if (tooltip_hwnd_) {
    ShowWindow(tooltip_hwnd_, SW_HIDE);
  }
}

void LaeBridge::ShowNativePowerMenu(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  HideNativeTooltip();
  HWND hwnd = host_window_->GetHandle();
  if (!hwnd) {
    result->Success(flutter::EncodableValue());
    return;
  }

  double x_log = GetDoubleArg(args, "x", 0.0);
  double y_log = GetDoubleArg(args, "y", 0.0);
  const double scale = host_window_->GetDpiScale();
  POINT pt = {static_cast<LONG>(x_log * scale),
              static_cast<LONG>(y_log * scale)};
  ClientToScreen(hwnd, &pt);

  HMENU menu = CreatePopupMenu();
  if (!menu) {
    result->Success(flutter::EncodableValue());
    return;
  }
  AppendMenuW(menu, MF_STRING, kCmdRestartVm, L"\u91cd\u542f\u6a21\u62df\u5668");
  AppendMenuW(menu, MF_STRING, kCmdShutdownExit,
              L"\u5b89\u5168\u5173\u673a\u5e76\u9000\u51fa");

  SetForegroundWindow(hwnd);
  UINT chosen = static_cast<UINT>(TrackPopupMenuEx(
      menu, TPM_RIGHTALIGN | TPM_TOPALIGN | TPM_RETURNCMD | TPM_NONOTIFY,
      pt.x, pt.y, hwnd, nullptr));
  PostMessageW(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);

  if (chosen == kCmdRestartVm) {
    result->Success(flutter::EncodableValue(std::string("restart")));
  } else if (chosen == kCmdShutdownExit) {
    result->Success(flutter::EncodableValue(std::string("shutdown")));
  } else {
    result->Success(flutter::EncodableValue());
  }
}

std::wstring LaeBridge::FindRepoRoot() const {
  wchar_t env_root[MAX_PATH] = {};
  DWORD env_len = GetEnvironmentVariableW(L"LAE_ROOT", env_root, MAX_PATH);
  if (env_len > 0 && env_len < MAX_PATH) {
    std::wstring cand(env_root);
    if (PathExists(JoinPath(cand, L"scripts\\launch\\common.ps1"))) {
      return cand;
    }
  }

  wchar_t exe_path[MAX_PATH] = {};
  if (GetModuleFileNameW(nullptr, exe_path, MAX_PATH) > 0) {
    std::wstring cur = ParentDir(exe_path);
    for (int depth = 0; depth < 10 && !cur.empty(); ++depth) {
      if (PathExists(JoinPath(cur, L"scripts\\launch\\common.ps1"))) {
        return cur;
      }
      std::wstring next = ParentDir(cur);
      if (next == cur) break;
      cur = next;
    }
  }

  wchar_t cwd[MAX_PATH] = {};
  if (GetCurrentDirectoryW(MAX_PATH, cwd) > 0) {
    std::wstring cur(cwd);
    for (int depth = 0; depth < 6 && !cur.empty(); ++depth) {
      if (PathExists(JoinPath(cur, L"scripts\\launch\\common.ps1"))) {
        return cur;
      }
      std::wstring next = ParentDir(cur);
      if (next == cur) break;
      cur = next;
    }
  }

  return L"";
}

std::wstring LaeBridge::ResolveBinDir(const std::wstring& repo_root) const {
  if (repo_root.empty()) {
    return L"";
  }
  std::wstring portable_bin = JoinPath(repo_root, L"bin");
  if (PathExists(JoinPath(portable_bin, L"crosvm.exe"))) {
    return portable_bin;
  }
  return JoinPath(repo_root, L"build\\crosvm-target\\release");
}

std::wstring LaeBridge::FindAdbExe(const std::wstring& repo_root) const {
  wchar_t env_adb[MAX_PATH] = {};
  DWORD env_len = GetEnvironmentVariableW(L"ADB_EXE", env_adb, MAX_PATH);
  if (env_len > 0 && env_len < MAX_PATH && PathExists(env_adb)) {
    return std::wstring(env_adb);
  }

  if (!repo_root.empty()) {
    std::wstring portable_adb = JoinPath(repo_root, L"bin\\adb.exe");
    if (PathExists(portable_adb)) {
      return portable_adb;
    }
  }

  wchar_t found[MAX_PATH] = {};
  if (SearchPathW(nullptr, L"adb.exe", nullptr, MAX_PATH, found, nullptr) > 0) {
    return std::wstring(found);
  }

  if (!repo_root.empty()) {
    std::wstring bundled =
        JoinPath(repo_root, L"toolchain\\platform-tools\\adb.exe");
    if (PathExists(bundled)) {
      return bundled;
    }
  }

  wchar_t local_app[MAX_PATH] = {};
  if (GetEnvironmentVariableW(L"LOCALAPPDATA", local_app, MAX_PATH) > 0) {
    std::wstring sdk_adb =
        JoinPath(local_app, L"Android\\Sdk\\platform-tools\\adb.exe");
    if (PathExists(sdk_adb)) {
      return sdk_adb;
    }
  }

  return L"";
}

flutter::EncodableMap LaeBridge::GetEnvironmentInfo() const {
  std::wstring repo_root = FindRepoRoot();
  std::wstring adb_exe = FindAdbExe(repo_root);
  std::wstring bin_dir = ResolveBinDir(repo_root);
  bool is_portable = !repo_root.empty() &&
                     PathExists(JoinPath(repo_root, L"bin\\crosvm.exe"));

  bool has_crdroid13 =
      !repo_root.empty() &&
      (PathExists(JoinPath(repo_root, L"guest\\crdroid13\\crdroid13-disk.qcow2")) ||
       PathExists(JoinPath(repo_root, L"guest\\crdroid13\\crdroid13-disk.img")) ||
       PathExists(JoinPath(repo_root, L"images\\disk.qcow2")) ||
       PathExists(JoinPath(repo_root, L"images\\disk.img")));

  wchar_t sys_dir[MAX_PATH] = {};
  bool has_whpx = false;
  if (GetSystemDirectoryW(sys_dir, MAX_PATH) > 0) {
    has_whpx = PathExists(JoinPath(sys_dir, L"winhvplatform.dll"));
  }

  int64_t host_ram_mb = 0;
  MEMORYSTATUSEX ms = {};
  ms.dwLength = sizeof(ms);
  if (GlobalMemoryStatusEx(&ms)) {
    host_ram_mb = static_cast<int64_t>(ms.ullTotalPhys / (1024ULL * 1024ULL));
  }

  flutter::EncodableMap info;
  info[flutter::EncodableValue("repoRoot")] =
      flutter::EncodableValue(WideToUtf8(repo_root));
  info[flutter::EncodableValue("adbExe")] =
      flutter::EncodableValue(WideToUtf8(adb_exe));
  info[flutter::EncodableValue("mumuCompatPath")] =
      flutter::EncodableValue(WideToUtf8(bin_dir));
  info[flutter::EncodableValue("hasCrosvm")] = flutter::EncodableValue(
      !bin_dir.empty() && PathExists(JoinPath(bin_dir, L"crosvm.exe")));
  info[flutter::EncodableValue("hasIpcDll")] = flutter::EncodableValue(
      !bin_dir.empty() &&
      PathExists(JoinPath(bin_dir, L"shell\\sdk\\external_renderer_ipc.dll")));
  info[flutter::EncodableValue("hasMuMuManager")] = flutter::EncodableValue(
      !bin_dir.empty() &&
      PathExists(JoinPath(bin_dir, L"shell\\MuMuManager.exe")));
  info[flutter::EncodableValue("hasCrdroid13")] =
      flutter::EncodableValue(has_crdroid13);
  info[flutter::EncodableValue("hasAndroid17")] = flutter::EncodableValue(
      !repo_root.empty() &&
      PathExists(JoinPath(repo_root, L"guest\\android17\\cf-disk17.img")));
  info[flutter::EncodableValue("isPortable")] =
      flutter::EncodableValue(is_portable);
  info[flutter::EncodableValue("hasWhpx")] = flutter::EncodableValue(has_whpx);
  info[flutter::EncodableValue("hostRamMb")] =
      flutter::EncodableValue(host_ram_mb);
  return info;
}

bool LaeBridge::IsVmRunning() const {
  if (!child_process_) {
    return false;
  }
  return WaitForSingleObject(child_process_, 0) == WAIT_TIMEOUT;
}

void LaeBridge::ForceTerminateJob() {
  if (job_handle_) {
    TerminateJobObject(job_handle_, 1);
    CloseHandle(job_handle_);
    job_handle_ = nullptr;
  } else if (child_process_) {
    TerminateProcess(child_process_, 1);
  }
}

bool LaeBridge::ComputeViewportPhysicalRect(int* out_x,
                                            int* out_y,
                                            int* out_w,
                                            int* out_h) const {
  RECT rc = host_window_->GetClientArea();
  const double scale = host_window_->GetDpiScale();
  const int top_px = static_cast<int>(titlebar_h_logical_ * scale + 0.5);
  const int rail_px = static_cast<int>(rail_w_logical_ * scale + 0.5);
  const int cw = rc.right - rc.left;
  const int ch = rc.bottom - rc.top;
  const int vw = cw - rail_px;
  const int vh = ch - top_px;
  if (vw < 1 || vh < 1) {
    return false;
  }
  *out_x = 0;
  *out_y = top_px;
  *out_w = vw;
  *out_h = vh;
  return true;
}

void LaeBridge::UpdateFlutterZOrder(bool show_vm) {
  HWND flutter_hwnd = host_window_->GetChildContent();
  if (!flutter_hwnd) {
    return;
  }
  SetWindowPos(flutter_hwnd, show_vm ? HWND_BOTTOM : HWND_TOP, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
}

void LaeBridge::UpdateKeyForwardTarget() {
  if (!host_window_) {
    return;
  }
  if (show_vm_ && IsVmRunning()) {
    host_window_->SetKeyForwardTarget(ResolveCrosvmHwnd());
  } else {
    host_window_->SetKeyForwardTarget(nullptr);
  }
}

void LaeBridge::SyncHudOverlayState() {
  if (!hud_overlay_ || !host_window_) {
    return;
  }
  HWND host = host_window_->GetHandle();
  if (!host || IsIconic(host) || !IsWindowVisible(host)) {
    hud_overlay_->SetVisible(false);
    return;
  }
  const bool should_show =
      hud_requested_visible_ && show_vm_ && IsVmRunning() && !shutting_down_;
  if (!should_show) {
    hud_overlay_->SetVisible(false);
    return;
  }
  int vx = 0;
  int vy = 0;
  int vw = 0;
  int vh = 0;
  if (!ComputeViewportPhysicalRect(&vx, &vy, &vw, &vh)) {
    hud_overlay_->SetVisible(false);
    return;
  }
  RECT rc = {vx, vy, vx + vw, vy + vh};
  MapWindowPoints(host, nullptr, reinterpret_cast<POINT*>(&rc), 2);
  hud_overlay_->UpdateBounds(rc);
  hud_overlay_->SetVisible(true);
}

HWND LaeBridge::ResolveCrosvmHwnd() {
  if (crosvm_hwnd_ && IsWindow(crosvm_hwnd_)) {
    return crosvm_hwnd_;
  }
  crosvm_hwnd_ = nullptr;
  HWND host = host_window_->GetHandle();
  HWND flutter_hwnd = host_window_->GetChildContent();
  if (!host) {
    return nullptr;
  }
  for (HWND child = GetWindow(host, GW_CHILD); child != nullptr;
       child = GetWindow(child, GW_HWNDNEXT)) {
    if (child != flutter_hwnd && IsWindow(child)) {
      crosvm_hwnd_ = child;
      return child;
    }
  }
  return nullptr;
}

bool LaeBridge::SyncCrosvmRectDirect(bool include_visible, bool visible) {
  HWND child = ResolveCrosvmHwnd();
  if (!child) {
    return false;
  }
  int x = 0;
  int y = 0;
  int w = 1;
  int h = 1;
  if (!ComputeViewportPhysicalRect(&x, &y, &w, &h)) {
    return true;
  }
  UINT flags = SWP_NOZORDER | SWP_NOACTIVATE | SWP_ASYNCWINDOWPOS;
  if (include_visible) {
    flags |= visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW;
  }
  SetWindowPos(child, nullptr, x, y, w, h, flags);
  UpdateKeyForwardTarget();
  return true;
}

void LaeBridge::EnforceAspectRatioOnSizing(HWND hwnd,
                                           WPARAM edge,
                                           LPARAM lparam) {
  if (guest_display_w_ <= 0 || guest_display_h_ <= 0 || lparam == 0) {
    return;
  }
  auto* wr = reinterpret_cast<RECT*>(lparam);
  RECT cur_wr = {};
  RECT cur_cr = {};
  if (!GetWindowRect(hwnd, &cur_wr) || !GetClientRect(hwnd, &cur_cr)) {
    return;
  }

  const double scale = host_window_->GetDpiScale();
  const int nc_w = std::max(0, static_cast<int>((cur_wr.right - cur_wr.left) -
                                                (cur_cr.right - cur_cr.left)));
  const int nc_h = std::max(0, static_cast<int>((cur_wr.bottom - cur_wr.top) -
                                                (cur_cr.bottom - cur_cr.top)));
  const int extra_w = nc_w + static_cast<int>(rail_w_logical_ * scale + 0.5);
  const int extra_h = nc_h + static_cast<int>(titlebar_h_logical_ * scale + 0.5);

  const double aspect =
      static_cast<double>(guest_display_w_) / static_cast<double>(guest_display_h_);
  int vp_w = std::max(1, static_cast<int>(wr->right - wr->left) - extra_w);
  int vp_h = std::max(1, static_cast<int>(wr->bottom - wr->top) - extra_h);

  const int min_vp_h = std::max(180, static_cast<int>(360.0 * scale + 0.5));
  const int min_vp_w = std::max(180, static_cast<int>(min_vp_h * aspect + 0.5));

  const bool adjust_width = (edge == WMSZ_TOP || edge == WMSZ_BOTTOM);
  if (adjust_width) {
    vp_w = static_cast<int>(vp_h * aspect + 0.5);
    if (vp_w < min_vp_w) {
      vp_w = min_vp_w;
      vp_h = static_cast<int>(vp_w / aspect + 0.5);
    }
    if (vp_h < min_vp_h) {
      vp_h = min_vp_h;
      vp_w = static_cast<int>(vp_h * aspect + 0.5);
    }
  } else {
    vp_h = static_cast<int>(vp_w / aspect + 0.5);
    if (vp_h < min_vp_h) {
      vp_h = min_vp_h;
      vp_w = static_cast<int>(vp_h * aspect + 0.5);
    }
    if (vp_w < min_vp_w) {
      vp_w = min_vp_w;
      vp_h = static_cast<int>(vp_w / aspect + 0.5);
    }
  }

  const int target_w = vp_w + extra_w;
  const int target_h = vp_h + extra_h;

  switch (static_cast<UINT>(edge)) {
    case WMSZ_LEFT:
      wr->left = wr->right - target_w;
      wr->bottom = wr->top + target_h;
      break;
    case WMSZ_RIGHT:
      wr->right = wr->left + target_w;
      wr->bottom = wr->top + target_h;
      break;
    case WMSZ_TOP:
      wr->top = wr->bottom - target_h;
      wr->right = wr->left + target_w;
      break;
    case WMSZ_BOTTOM:
      wr->bottom = wr->top + target_h;
      wr->right = wr->left + target_w;
      break;
    case WMSZ_TOPLEFT:
      wr->left = wr->right - target_w;
      wr->top = wr->bottom - target_h;
      break;
    case WMSZ_TOPRIGHT:
      wr->right = wr->left + target_w;
      wr->top = wr->bottom - target_h;
      break;
    case WMSZ_BOTTOMLEFT:
      wr->left = wr->right - target_w;
      wr->bottom = wr->top + target_h;
      break;
    case WMSZ_BOTTOMRIGHT:
      wr->right = wr->left + target_w;
      wr->bottom = wr->top + target_h;
      break;
    default:
      break;
  }
}

void LaeBridge::EnqueueRectRequest(const RectRequest& req) {
  {
    std::lock_guard<std::mutex> lock(shared_->rect_mutex);
    // Do not let a stale resize overwrite a pending shutdown command.
    if (shared_->has_rect_req && shared_->pending_rect.is_shutdown &&
        !req.is_shutdown) {
      return;
    }
    shared_->pending_rect = req;
    shared_->has_rect_req = true;
  }
  shared_->rect_cv.notify_one();
}

void LaeBridge::QueueCurrentRect(bool include_visible, bool visible) {
  int x = 0;
  int y = 0;
  int w = 1;
  int h = 1;
  if (!ComputeViewportPhysicalRect(&x, &y, &w, &h)) {
    return;
  }
  RectRequest req;
  req.instance_id = active_instance_id_;
  req.x = x;
  req.y = y;
  req.w = w;
  req.h = h;
  req.has_visible = include_visible;
  req.visible = visible;
  EnqueueRectRequest(req);
}

void LaeBridge::RectWorkerLoop() {
  for (;;) {
    RectRequest req;
    {
      std::unique_lock<std::mutex> lock(shared_->rect_mutex);
      shared_->rect_cv.wait(lock, [this]() {
        return shared_->stop_rect_worker || shared_->has_rect_req;
      });
      if (shared_->stop_rect_worker) {
        return;
      }
      req = shared_->pending_rect;
      shared_->has_rect_req = false;
    }

    std::string reply;
    double rtt = 0.0;
    if (req.is_shutdown) {
      SendPipeLine(req.instance_id, R"({"cmd":"shutdown"})", reply, rtt);
      continue;
    }

    char cmd[192] = {};
    if (req.has_visible) {
      snprintf(
          cmd, sizeof(cmd),
          R"({"cmd":"set_rect","x":%d,"y":%d,"w":%d,"h":%d,"show":%s})",
          req.x, req.y, req.w, req.h, req.visible ? "true" : "false");
    } else {
      snprintf(cmd, sizeof(cmd),
               R"({"cmd":"set_rect","x":%d,"y":%d,"w":%d,"h":%d})", req.x,
               req.y, req.w, req.h);
    }
    SendPipeLine(req.instance_id, cmd, reply, rtt);

    if (req.has_visible && !req.visible) {
      SendPipeLine(req.instance_id, R"({"cmd":"set_visible","visible":false})",
                   reply, rtt);
    }
  }
}

void LaeBridge::StartVm(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (IsVmRunning()) {
    result->Error("already_running", "VM process is already running.");
    return;
  }

  std::wstring repo_root = FindRepoRoot();
  if (repo_root.empty()) {
    result->Error("repo_not_found", "Could not locate scripts\\launch\\common.ps1.");
    return;
  }

  std::string script_rel = GetStringArg(args, "scriptRel");
  if (script_rel.empty()) {
    result->Error("invalid_args", "Missing scriptRel parameter.");
    return;
  }
  std::wstring script_path = JoinPath(repo_root, Utf8ToWide(script_rel));
  if (!PathExists(script_path)) {
    result->Error("script_not_found", "Launch script does not exist.");
    return;
  }

  active_instance_id_ = GetIntArg(args, "instanceId", 0);
  int adb_port = GetIntArg(args, "adbPort", 6520);
  int cpus = GetIntArg(args, "cpus", 4);
  bool no_smt = GetBoolArg(args, "noSmt", true);
  bool pin_cores = GetBoolArg(args, "pinCores", true);
  int mem_mb = GetIntArg(args, "memMb", 8192);
  int display_w = GetIntArg(args, "displayW", 1600);
  int display_h = GetIntArg(args, "displayH", 900);
  int display_r = GetIntArg(args, "displayR", 60);
  std::string keymap_path = GetStringArg(args, "keymapPath");

  titlebar_h_logical_ = GetDoubleArg(args, "titlebarH", 32.0);
  rail_w_logical_ = GetDoubleArg(args, "railW", 44.0);
  guest_display_w_ = display_w > 0 ? display_w : 1600;
  guest_display_h_ = display_h > 0 ? display_h : 900;
  crosvm_hwnd_ = nullptr;
  show_vm_ = false;
  in_size_move_ = false;
  shutting_down_ = false;
  restart_pending_ = false;
  close_on_exit_ = false;

  UpdateFlutterZOrder(false);
  UpdateKeyForwardTarget();
  SyncHudOverlayState();

  int vx = 0;
  int vy = 0;
  int vw = 1280;
  int vh = 720;
  ComputeViewportPhysicalRect(&vx, &vy, &vw, &vh);

  wchar_t hwnd_buf[64] = {};
  swprintf_s(hwnd_buf, L"0x%llX",
             static_cast<unsigned long long>(
                 reinterpret_cast<uintptr_t>(host_window_->GetHandle())));
  wchar_t rect_buf[64] = {};
  swprintf_s(rect_buf, L"%d,%d,%d,%d", vx, vy, vw, vh);

  std::vector<std::pair<std::wstring, std::wstring>> overrides = {
      {L"LAE_INSTANCE_ID", std::to_wstring(active_instance_id_)},
      {L"LAE_PARENT_HWND", hwnd_buf},
      {L"LAE_CHILD_RECT", rect_buf},
      {L"CPUS", std::to_wstring(cpus)},
      {L"LAE_NO_SMT", no_smt ? L"1" : L"0"},
      {L"LAE_PIN_CORES", pin_cores ? L"1" : L"0"},
      {L"MEM_MB", std::to_wstring(mem_mb)},
      {L"DISPLAY_W", std::to_wstring(display_w)},
      {L"DISPLAY_H", std::to_wstring(display_h)},
      {L"DISPLAY_R", std::to_wstring(display_r)},
  };
  std::vector<std::wstring> removals;
  if (!keymap_path.empty()) {
    overrides.emplace_back(L"LAE_KEYMAP_PATH", Utf8ToWide(keymap_path));
  } else {
    removals.emplace_back(L"LAE_KEYMAP_PATH");
  }

  std::vector<wchar_t> env_block = BuildEnvBlock(overrides, removals);

  std::wstring cmd =
      L"powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"" +
      script_path + L"\" -AdbPort " + std::to_wstring(adb_port);
  std::vector<wchar_t> cmd_buf(cmd.begin(), cmd.end());
  cmd_buf.push_back(L'\0');

  if (job_handle_) {
    CloseHandle(job_handle_);
    job_handle_ = nullptr;
  }
  job_handle_ = CreateJobObjectW(nullptr, nullptr);
  if (job_handle_) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli = {};
    jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
    SetInformationJobObject(job_handle_, JobObjectExtendedLimitInformation,
                            &jeli, sizeof(jeli));
  }

  STARTUPINFOW si = {};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi = {};
  BOOL ok = CreateProcessW(
      nullptr, cmd_buf.data(), nullptr, nullptr, FALSE,
      CREATE_NO_WINDOW | CREATE_UNICODE_ENVIRONMENT, env_block.data(),
      repo_root.c_str(), &si, &pi);
  if (!ok) {
    DWORD err = GetLastError();
    if (job_handle_) {
      CloseHandle(job_handle_);
      job_handle_ = nullptr;
    }
    char msg[96] = {};
    snprintf(msg, sizeof(msg), "CreateProcessW failed (error %lu).", err);
    result->Error("spawn_failed", msg);
    return;
  }

  if (job_handle_) {
    AssignProcessToJobObject(job_handle_, pi.hProcess);
  }

  if (child_thread_) CloseHandle(child_thread_);
  if (child_process_) CloseHandle(child_process_);
  child_process_ = pi.hProcess;
  child_thread_ = pi.hThread;

  HANDLE h_wait = nullptr;
  if (DuplicateHandle(GetCurrentProcess(), child_process_, GetCurrentProcess(),
                      &h_wait, SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION,
                      FALSE, 0)) {
    auto state = shared_;
    std::thread([state, h_wait]() {
      WaitForSingleObject(h_wait, INFINITE);
      DWORD exit_code = 0;
      GetExitCodeProcess(h_wait, &exit_code);
      CloseHandle(h_wait);
      HWND target = state->hwnd.load();
      if (state->alive.load() && target) {
        PostMessageW(target, WM_LAE_CHILD_EXITED,
                     static_cast<WPARAM>(exit_code), 0);
      }
    }).detach();
  }

  flutter::EncodableMap res;
  res[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
  res[flutter::EncodableValue("pid")] =
      flutter::EncodableValue(static_cast<int64_t>(pi.dwProcessId));
  res[flutter::EncodableValue("instanceId")] =
      flutter::EncodableValue(active_instance_id_);
  result->Success(flutter::EncodableValue(res));
}

void LaeBridge::SetViewportState(const flutter::EncodableMap& args) {
  titlebar_h_logical_ = GetDoubleArg(args, "titlebarH", titlebar_h_logical_);
  rail_w_logical_ = GetDoubleArg(args, "railW", rail_w_logical_);
  const bool prev_show_vm = show_vm_;
  bool show_vm = GetBoolArg(args, "showVm", show_vm_);
  show_vm_ = show_vm;

  if (prev_show_vm && !show_vm_) {
    if (HWND child = ResolveCrosvmHwnd()) {
      PostMessageW(child, WM_ACTIVATE, WA_INACTIVE, 0);
    }
  }

  UpdateFlutterZOrder(show_vm_);
  UpdateKeyForwardTarget();
  if (IsVmRunning()) {
    if (!SyncCrosvmRectDirect(true, show_vm_)) {
      QueueCurrentRect(true, show_vm_);
    }
  }
  SyncHudOverlayState();
}

void LaeBridge::ShutdownVm(bool restart, bool force) {
  if (!IsVmRunning()) {
    if (close_on_exit_) {
      HWND hwnd = host_window_->GetHandle();
      if (hwnd) DestroyWindow(hwnd);
    }
    return;
  }

  shutting_down_ = true;
  restart_pending_ = restart;
  if (!restart) {
    close_on_exit_ = true;
  }
  show_vm_ = false;
  UpdateFlutterZOrder(false);
  UpdateKeyForwardTarget();
  SyncHudOverlayState();

  if (shm_texture_) {
    shm_texture_->Stop();
  }

  if (recorder_ && recorder_op_mutex_ && recorder_->GetStatus().recording) {
    auto rec = recorder_;
    auto mtx = recorder_op_mutex_;
    std::thread([rec, mtx]() {
      std::lock_guard<std::mutex> lock(*mtx);
      rec->Stop();
    }).detach();
  }

  if (force) {
    ForceTerminateJob();
    return;
  }

  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("restart")] =
      flutter::EncodableValue(restart);
  InvokeDart("onShuttingDown", flutter::EncodableValue(payload));

  if (HWND child = ResolveCrosvmHwnd()) {
    PostMessageW(child, WM_CLOSE, 0, 0);
  } else {
    RectRequest req;
    req.instance_id = active_instance_id_;
    req.is_shutdown = true;
    EnqueueRectRequest(req);
  }

  HWND hwnd = host_window_->GetHandle();
  if (hwnd) {
    if (shutdown_timer_id_ != 0) {
      KillTimer(hwnd, shutdown_timer_id_);
    }
    shutdown_timer_id_ = SetTimer(hwnd, kShutdownTimerId, kShutdownTimeoutMs, nullptr);
  }
}

void LaeBridge::OnChildExited(DWORD exit_code) {
  HWND hwnd = host_window_->GetHandle();
  if (hwnd && shutdown_timer_id_ != 0) {
    KillTimer(hwnd, shutdown_timer_id_);
    shutdown_timer_id_ = 0;
  }

  if (tooltip_hwnd_) {
    DestroyWindow(tooltip_hwnd_);
    tooltip_hwnd_ = nullptr;
  }

  if (child_thread_) {
    CloseHandle(child_thread_);
    child_thread_ = nullptr;
  }
  if (child_process_) {
    CloseHandle(child_process_);
    child_process_ = nullptr;
  }
  if (job_handle_) {
    CloseHandle(job_handle_);
    job_handle_ = nullptr;
  }

  const bool was_restart = restart_pending_;
  const bool should_close = close_on_exit_ && !was_restart;
  crosvm_hwnd_ = nullptr;
  shutting_down_ = false;
  restart_pending_ = false;
  show_vm_ = false;
  in_size_move_ = false;
  UpdateFlutterZOrder(false);
  UpdateKeyForwardTarget();
  SyncHudOverlayState();

  if (shm_texture_) {
    shm_texture_->Stop();
  }
  if (recorder_ && recorder_op_mutex_ && recorder_->GetStatus().recording) {
    auto rec = recorder_;
    auto mtx = recorder_op_mutex_;
    std::thread([rec, mtx]() {
      std::lock_guard<std::mutex> lock(*mtx);
      rec->Stop();
    }).detach();
  }

  if (should_close && hwnd) {
    DestroyWindow(hwnd);
    return;
  }

  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("exitCode")] =
      flutter::EncodableValue(static_cast<int64_t>(exit_code));
  payload[flutter::EncodableValue("wasRestart")] =
      flutter::EncodableValue(was_restart);
  InvokeDart("onVmExited", flutter::EncodableValue(payload));
}

void LaeBridge::HandlePipeCommand(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  int instance_id = GetIntArg(args, "instanceId", active_instance_id_);
  std::string json = GetStringArg(args, "json");
  auto state = shared_;
  auto* raw_result = result.release();

  std::thread([state, raw_result, instance_id, json]() {
    std::string reply;
    double rtt = 0.0;
    bool ok = SendPipeLine(instance_id, json, reply, rtt);
    state->PostToUi([raw_result, ok, reply, rtt]() {
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res(
          raw_result);
      flutter::EncodableMap map;
      map[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
      map[flutter::EncodableValue("reply")] = flutter::EncodableValue(reply);
      map[flutter::EncodableValue("rttMs")] = flutter::EncodableValue(rtt);
      res->Success(flutter::EncodableValue(map));
    });
  }).detach();
}

void LaeBridge::HandleGetShmInfo(
    int instance_id,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  auto state = shared_;
  auto* raw_result = result.release();

  std::thread([state, raw_result, instance_id]() {
    bool available = false;
    int width = 0;
    int height = 0;
    int64_t frame_seq = 0;
    int64_t posted_seq = 0;

    wchar_t map_name[128] = {};
    if (lae_shm_format_map_name(map_name, 128, instance_id) >= 0) {
      HANDLE h_map = OpenFileMappingW(FILE_MAP_READ, FALSE, map_name);
      if (h_map) {
        void* view = MapViewOfFile(h_map, FILE_MAP_READ, 0, 0, LAE_SHM_HEADER_BYTES);
        if (view) {
          const auto* hdr = reinterpret_cast<const LaeShmHeader*>(view);
          if (hdr->magic == LAE_SHM_MAGIC &&
              hdr->version == LAE_SHM_VERSION &&
              hdr->header_bytes == LAE_SHM_HEADER_BYTES) {
            available = hdr->producer_pid != 0;
            width = static_cast<int>(hdr->latest_width);
            height = static_cast<int>(hdr->latest_height);
            frame_seq = static_cast<int64_t>(ReadU64(&hdr->frame_seq));
            posted_seq = static_cast<int64_t>(ReadU64(&hdr->posted_frame_seq));
            if (width == 0 || height == 0) {
              uint32_t s = hdr->active_slot & 1u;
              width = static_cast<int>(hdr->slots[s].width);
              height = static_cast<int>(hdr->slots[s].height);
            }
          }
          UnmapViewOfFile(view);
        }
        CloseHandle(h_map);
      }
    }

    state->PostToUi([raw_result, available, width, height, frame_seq, posted_seq]() {
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res(
          raw_result);
      flutter::EncodableMap map;
      map[flutter::EncodableValue("available")] =
          flutter::EncodableValue(available);
      map[flutter::EncodableValue("width")] = flutter::EncodableValue(width);
      map[flutter::EncodableValue("height")] = flutter::EncodableValue(height);
      map[flutter::EncodableValue("frameSeq")] =
          flutter::EncodableValue(frame_seq);
      map[flutter::EncodableValue("postedFrameSeq")] =
          flutter::EncodableValue(posted_seq);
      res->Success(flutter::EncodableValue(map));
    });
  }).detach();
}

void LaeBridge::HandleCaptureShmSnapshot(
    int instance_id,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  auto state = shared_;
  auto* raw_result = result.release();

  std::thread([state, raw_result, instance_id]() {
    ShmFrameRead frame = ReadShmFrameInternal(instance_id);
    state->PostToUi([raw_result, frame = std::move(frame)]() mutable {
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res(
          raw_result);
      if (!frame.ok) {
        res->Success(flutter::EncodableValue());
        return;
      }
      flutter::EncodableMap map;
      map[flutter::EncodableValue("width")] =
          flutter::EncodableValue(static_cast<int>(frame.width));
      map[flutter::EncodableValue("height")] =
          flutter::EncodableValue(static_cast<int>(frame.height));
      map[flutter::EncodableValue("rgba")] =
          flutter::EncodableValue(std::move(frame.rgba));
      res->Success(flutter::EncodableValue(map));
    });
  }).detach();
}

void LaeBridge::HandleSaveShmScreenshot(
    int instance_id,
    const std::wstring& output_path,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  auto state = shared_;
  auto* raw_result = result.release();

  std::thread([state, raw_result, instance_id, output_path]() {
    ShmFrameRead frame = ReadShmFrameInternal(instance_id);
    std::string err = frame.error;
    bool ok = false;
    if (frame.ok) {
      ok = EncodeRgbaToPngFile(output_path, frame.width, frame.height,
                               frame.rgba, err);
    }
    state->PostToUi([raw_result, ok, output_path, w = frame.width,
                     h = frame.height, err]() {
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res(
          raw_result);
      flutter::EncodableMap map;
      map[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
      map[flutter::EncodableValue("path")] =
          flutter::EncodableValue(WideToUtf8(output_path));
      map[flutter::EncodableValue("width")] =
          flutter::EncodableValue(static_cast<int>(w));
      map[flutter::EncodableValue("height")] =
          flutter::EncodableValue(static_cast<int>(h));
      map[flutter::EncodableValue("error")] = flutter::EncodableValue(err);
      res->Success(flutter::EncodableValue(map));
    });
  }).detach();
}

void LaeBridge::HandlePickApkFile(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  wchar_t file_buf[MAX_PATH * 2] = {};
  OPENFILENAMEW ofn = {};
  ofn.lStructSize = sizeof(ofn);
  ofn.hwndOwner = host_window_->GetHandle();
  ofn.lpstrFilter = L"Android APK (*.apk)\0*.apk\0All Files (*.*)\0*.*\0";
  ofn.lpstrFile = file_buf;
  ofn.nMaxFile = static_cast<DWORD>(sizeof(file_buf) / sizeof(file_buf[0]));
  ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
  if (GetOpenFileNameW(&ofn)) {
    result->Success(flutter::EncodableValue(WideToUtf8(file_buf)));
  } else {
    result->Success(flutter::EncodableValue());
  }
}

bool LaeBridge::OpenFolder(const std::wstring& path) {
  if (path.empty()) {
    return false;
  }
  EnsureDirectoryRecursive(path);
  HINSTANCE res = ShellExecuteW(host_window_->GetHandle(), L"open",
                                path.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(res) > 32;
}

void LaeBridge::HandleStartRecording(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!recorder_ || !recorder_op_mutex_) {
    result->Error("unavailable", "Recorder not initialized.");
    return;
  }
  int instance_id = GetIntArg(args, "instanceId", active_instance_id_);
  std::wstring output_path = Utf8ToWide(GetStringArg(args, "outputPath"));
  int fps = GetIntArg(args, "fps", 60);
  int bitrate_mbps = GetIntArg(args, "bitrateMbps", 16);
  if (output_path.empty()) {
    result->Error("invalid_args", "Missing outputPath.");
    return;
  }

  auto state = shared_;
  auto rec = recorder_;
  auto mtx = recorder_op_mutex_;
  auto* raw_result = result.release();

  std::thread([state, rec, mtx, raw_result, instance_id, output_path, fps,
               bitrate_mbps]() {
    std::string err;
    bool ok = false;
    LaeRecorder::Status status;
    {
      std::lock_guard<std::mutex> lock(*mtx);
      ok = rec->Start(instance_id, output_path, fps, bitrate_mbps, &err);
      status = rec->GetStatus();
    }
    state->PostToUi([raw_result, ok, err, status, output_path]() {
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res(
          raw_result);
      flutter::EncodableMap map;
      map[flutter::EncodableValue("ok")] = flutter::EncodableValue(ok);
      map[flutter::EncodableValue("recording")] =
          flutter::EncodableValue(status.recording);
      map[flutter::EncodableValue("elapsedMs")] =
          flutter::EncodableValue(static_cast<int64_t>(status.elapsed_ms));
      map[flutter::EncodableValue("framesWritten")] =
          flutter::EncodableValue(static_cast<int64_t>(status.frames_written));
      map[flutter::EncodableValue("width")] =
          flutter::EncodableValue(static_cast<int32_t>(status.width));
      map[flutter::EncodableValue("height")] =
          flutter::EncodableValue(static_cast<int32_t>(status.height));
      map[flutter::EncodableValue("outputPath")] =
          flutter::EncodableValue(WideToUtf8(
              status.output_path.empty() ? output_path : status.output_path));
      map[flutter::EncodableValue("error")] =
          flutter::EncodableValue(err.empty() ? status.last_error : err);
      res->Success(flutter::EncodableValue(map));
    });
  }).detach();
}

void LaeBridge::HandleStopRecording(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!recorder_ || !recorder_op_mutex_) {
    flutter::EncodableMap map;
    map[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
    map[flutter::EncodableValue("recording")] = flutter::EncodableValue(false);
    result->Success(flutter::EncodableValue(map));
    return;
  }

  auto state = shared_;
  auto rec = recorder_;
  auto mtx = recorder_op_mutex_;
  auto* raw_result = result.release();

  std::thread([state, rec, mtx, raw_result]() {
    LaeRecorder::Status status;
    {
      std::lock_guard<std::mutex> lock(*mtx);
      status = rec->Stop();
    }
    state->PostToUi([raw_result, status]() {
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> res(
          raw_result);
      flutter::EncodableMap map;
      map[flutter::EncodableValue("ok")] =
          flutter::EncodableValue(status.last_error.empty());
      map[flutter::EncodableValue("recording")] =
          flutter::EncodableValue(status.recording);
      map[flutter::EncodableValue("elapsedMs")] =
          flutter::EncodableValue(static_cast<int64_t>(status.elapsed_ms));
      map[flutter::EncodableValue("framesWritten")] =
          flutter::EncodableValue(static_cast<int64_t>(status.frames_written));
      map[flutter::EncodableValue("width")] =
          flutter::EncodableValue(static_cast<int32_t>(status.width));
      map[flutter::EncodableValue("height")] =
          flutter::EncodableValue(static_cast<int32_t>(status.height));
      map[flutter::EncodableValue("outputPath")] =
          flutter::EncodableValue(WideToUtf8(status.output_path));
      map[flutter::EncodableValue("error")] =
          flutter::EncodableValue(status.last_error);
      res->Success(flutter::EncodableValue(map));
    });
  }).detach();
}

void LaeBridge::HandleGetRecordingStatus(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  LaeRecorder::Status status;
  if (recorder_) {
    status = recorder_->GetStatus();
  }
  flutter::EncodableMap map;
  map[flutter::EncodableValue("recording")] =
      flutter::EncodableValue(status.recording);
  map[flutter::EncodableValue("elapsedMs")] =
      flutter::EncodableValue(static_cast<int64_t>(status.elapsed_ms));
  map[flutter::EncodableValue("framesWritten")] =
      flutter::EncodableValue(static_cast<int64_t>(status.frames_written));
  map[flutter::EncodableValue("width")] =
      flutter::EncodableValue(static_cast<int32_t>(status.width));
  map[flutter::EncodableValue("height")] =
      flutter::EncodableValue(static_cast<int32_t>(status.height));
  map[flutter::EncodableValue("outputPath")] =
      flutter::EncodableValue(WideToUtf8(status.output_path));
  map[flutter::EncodableValue("error")] =
      flutter::EncodableValue(status.last_error);
  result->Success(flutter::EncodableValue(map));
}

void LaeBridge::HandleStartShmTexture(
    const flutter::EncodableMap& args,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (!shm_texture_) {
    result->Success(flutter::EncodableValue(static_cast<int64_t>(-1)));
    return;
  }
  int instance_id = GetIntArg(args, "instanceId", active_instance_id_);
  int fps = GetIntArg(args, "fps", 30);
  int64_t tid = shm_texture_->Start(instance_id, fps);
  result->Success(flutter::EncodableValue(tid));
}

void LaeBridge::HandleStopShmTexture(
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  if (shm_texture_) {
    shm_texture_->Stop();
  }
  result->Success(flutter::EncodableValue(true));
}

void LaeBridge::HandleUpdateHudOverlay(const flutter::EncodableMap& args) {
  if (!hud_overlay_) {
    return;
  }
  hud_requested_visible_ = GetBoolArg(args, "visible", false);
  double opacity = GetDoubleArg(args, "opacity", 0.55);

  std::vector<LaeHudOverlay::HudItem> items;
  auto it = args.find(flutter::EncodableValue("items"));
  if (it != args.end()) {
    if (const auto* list = std::get_if<flutter::EncodableList>(&it->second)) {
      items.reserve(list->size());
      for (const auto& entry : *list) {
        const auto* m = std::get_if<flutter::EncodableMap>(&entry);
        if (!m) {
          continue;
        }
        LaeHudOverlay::HudItem item;
        item.kind = Utf8ToWide(GetStringArg(*m, "kind", "tap"));
        std::string key_label = GetStringArg(*m, "keyLabel");
        if (key_label.empty()) {
          key_label = GetStringArg(*m, "key_label");
        }
        item.key_label = Utf8ToWide(key_label);
        item.caption = Utf8ToWide(GetStringArg(*m, "caption"));
        item.x = static_cast<float>(GetDoubleArg(*m, "x", 0.0));
        item.y = static_cast<float>(GetDoubleArg(*m, "y", 0.0));
        item.x2 = static_cast<float>(GetDoubleArg(*m, "x2", 0.0));
        item.y2 = static_cast<float>(GetDoubleArg(*m, "y2", 0.0));
        item.radius = static_cast<float>(GetDoubleArg(*m, "radius", 0.0));
        items.push_back(std::move(item));
      }
    }
  }

  hud_overlay_->SetItems(std::move(items), static_cast<float>(opacity));
  SyncHudOverlayState();
}

bool LaeBridge::IsGamepadConnected() const {
  using XInputGetStateFn = DWORD(WINAPI*)(DWORD, XINPUT_STATE*);
  static XInputGetStateFn s_xinput_get_state = nullptr;
  static bool s_loaded = false;
  if (!s_loaded) {
    s_loaded = true;
    HMODULE mod = LoadLibraryW(L"xinput1_4.dll");
    if (!mod) {
      mod = LoadLibraryW(L"xinput9_1_0.dll");
    }
    if (mod) {
      s_xinput_get_state = reinterpret_cast<XInputGetStateFn>(
          GetProcAddress(mod, "XInputGetState"));
    }
  }
  if (!s_xinput_get_state) {
    return false;
  }
  for (DWORD idx = 0; idx < 4; ++idx) {
    XINPUT_STATE state = {};
    if (s_xinput_get_state(idx, &state) == ERROR_SUCCESS) {
      return true;
    }
  }
  return false;
}

void LaeBridge::HandleMethodCall(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const std::string& method = call.method_name();
  const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());

  if (method == "applyTheme") {
    bool dark = args ? GetBoolArg(*args, "dark", true) : true;
    ApplyTheme(dark);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "showTooltip" && args) {
    ShowNativeTooltip(*args);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "hideTooltip") {
    HideNativeTooltip();
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "showPowerMenu" && args) {
    ShowNativePowerMenu(*args, std::move(result));
    return;
  }

  if (method == "windowMinimize") {
    ShowWindow(host_window_->GetHandle(), SW_MINIMIZE);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "windowToggleMaximize") {
    HWND hwnd = host_window_->GetHandle();
    ShowWindow(hwnd, IsZoomed(hwnd) ? SW_RESTORE : SW_MAXIMIZE);
    NotifyMaximizedState();
    result->Success(flutter::EncodableValue(IsZoomed(hwnd) != 0));
    return;
  }

  if (method == "windowStartDrag") {
    HWND hwnd = host_window_->GetHandle();
    if (hwnd) {
      ReleaseCapture();
      SendMessageW(hwnd, WM_NCLBUTTONDOWN, HTCAPTION, 0);
    }
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "windowRequestClose") {
    PostMessageW(host_window_->GetHandle(), WM_CLOSE, 0, 0);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "isWindowMaximized") {
    result->Success(
        flutter::EncodableValue(IsZoomed(host_window_->GetHandle()) != 0));
    return;
  }

  if (method == "setTitlebarReserve") {
    double width = args ? GetDoubleArg(*args, "width", 138.0) : 138.0;
    host_window_->SetTitlebarReserveLogical(width);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "getEnvironmentInfo") {
    result->Success(flutter::EncodableValue(GetEnvironmentInfo()));
    return;
  }

  if (method == "startVm" && args) {
    StartVm(*args, std::move(result));
    return;
  }

  if (method == "setViewportState" && args) {
    SetViewportState(*args);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "shutdownVm") {
    bool restart = args ? GetBoolArg(*args, "restart", false) : false;
    bool force = args ? GetBoolArg(*args, "force", false) : false;
    ShutdownVm(restart, force);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  if (method == "pipeCommand" && args) {
    HandlePipeCommand(*args, std::move(result));
    return;
  }

  if (method == "getShmInfo") {
    int id = args ? GetIntArg(*args, "instanceId", active_instance_id_)
                  : active_instance_id_;
    HandleGetShmInfo(id, std::move(result));
    return;
  }

  if (method == "captureShmSnapshot") {
    int id = args ? GetIntArg(*args, "instanceId", active_instance_id_)
                  : active_instance_id_;
    HandleCaptureShmSnapshot(id, std::move(result));
    return;
  }

  if (method == "saveShmScreenshot" && args) {
    int id = GetIntArg(*args, "instanceId", active_instance_id_);
    std::wstring path = Utf8ToWide(GetStringArg(*args, "outputPath"));
    if (path.empty()) {
      result->Error("invalid_args", "Missing outputPath.");
      return;
    }
    HandleSaveShmScreenshot(id, path, std::move(result));
    return;
  }

  if (method == "pickApkFile") {
    HandlePickApkFile(std::move(result));
    return;
  }

  if (method == "openFolder" && args) {
    std::wstring path = Utf8ToWide(GetStringArg(*args, "path"));
    bool ok = OpenFolder(path);
    result->Success(flutter::EncodableValue(ok));
    return;
  }

  if (method == "isGamepadConnected") {
    result->Success(flutter::EncodableValue(IsGamepadConnected()));
    return;
  }

  if (method == "startRecording" && args) {
    HandleStartRecording(*args, std::move(result));
    return;
  }

  if (method == "stopRecording") {
    HandleStopRecording(std::move(result));
    return;
  }

  if (method == "getRecordingStatus") {
    HandleGetRecordingStatus(std::move(result));
    return;
  }

  if (method == "startShmTexture") {
    flutter::EncodableMap empty;
    HandleStartShmTexture(args ? *args : empty, std::move(result));
    return;
  }

  if (method == "stopShmTexture") {
    HandleStopShmTexture(std::move(result));
    return;
  }

  if (method == "updateHudOverlay" && args) {
    HandleUpdateHudOverlay(*args);
    result->Success(flutter::EncodableValue(true));
    return;
  }

  result->NotImplemented();
}
