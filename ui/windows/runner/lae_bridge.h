#ifndef RUNNER_LAE_BRIDGE_H_
#define RUNNER_LAE_BRIDGE_H_

#include <windows.h>

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter/texture_registrar.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

#include "lae_hud_overlay.h"
#include "lae_recorder.h"
#include "lae_shm_texture.h"

class Win32Window;

constexpr UINT WM_LAE_CHILD_EXITED = WM_APP + 10;
constexpr UINT WM_LAE_POST_CALLBACK = WM_APP + 11;

class LaeBridge {
 public:
  LaeBridge(Win32Window* host_window,
            flutter::BinaryMessenger* messenger,
            flutter::TextureRegistrar* texture_registrar);
  ~LaeBridge();

  // Returns true if message was fully handled and |out_result| should be returned.
  bool HandleWindowMessage(HWND hwnd,
                           UINT message,
                           WPARAM wparam,
                           LPARAM lparam,
                           LRESULT* out_result) noexcept;

  void ShutdownForDestroy();

 private:
  struct RectRequest {
    int instance_id = 0;
    int x = 0;
    int y = 0;
    int w = 1;
    int h = 1;
    bool has_visible = false;
    bool visible = true;
    bool is_shutdown = false;
  };

  struct SharedState {
    std::atomic<bool> alive{true};
    std::atomic<HWND> hwnd{nullptr};
    std::mutex cb_mutex;
    std::deque<std::function<void()>> cb_queue;

    std::mutex rect_mutex;
    std::condition_variable rect_cv;
    bool stop_rect_worker = false;
    bool has_rect_req = false;
    RectRequest pending_rect;

    void PostToUi(std::function<void()> fn);
  };

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  void ApplyTheme(bool dark);
  void EnsureTooltipWindow();
  void ShowNativeTooltip(const flutter::EncodableMap& args);
  void HideNativeTooltip();
  void ShowNativePowerMenu(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  flutter::EncodableMap GetEnvironmentInfo() const;
  void StartVm(const flutter::EncodableMap& args,
               std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void SetViewportState(const flutter::EncodableMap& args);
  void ShutdownVm(bool restart, bool force);
  void HandlePipeCommand(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleGetShmInfo(
      int instance_id,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleCaptureShmSnapshot(
      int instance_id,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleSaveShmScreenshot(
      int instance_id,
      const std::wstring& output_path,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandlePickApkFile(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleStartRecording(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleStopRecording(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleGetRecordingStatus(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleStartShmTexture(
      const flutter::EncodableMap& args,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleStopShmTexture(
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);
  void HandleUpdateHudOverlay(const flutter::EncodableMap& args);
  bool OpenFolder(const std::wstring& path);
  bool IsGamepadConnected() const;

  void UpdateFlutterZOrder(bool show_vm);
  void UpdateKeyForwardTarget();
  void SyncHudOverlayState();
  HWND ResolveCrosvmHwnd();
  bool SyncCrosvmRectDirect(bool include_visible, bool visible);
  void EnforceAspectRatioOnSizing(HWND hwnd, WPARAM edge, LPARAM lparam);
  void QueueCurrentRect(bool include_visible, bool visible);
  void EnqueueRectRequest(const RectRequest& req);
  void RectWorkerLoop();
  void DrainCallbacks();
  void OnChildExited(DWORD exit_code);
  void ForceTerminateJob();
  bool IsVmRunning() const;
  bool ComputeViewportPhysicalRect(int* out_x, int* out_y, int* out_w, int* out_h) const;
  std::wstring FindRepoRoot() const;
  std::wstring ResolveBinDir(const std::wstring& repo_root) const;
  std::wstring FindAdbExe(const std::wstring& repo_root) const;
  void InvokeDart(const std::string& method, const flutter::EncodableValue& arg);
  void NotifyMaximizedState();

  Win32Window* host_window_ = nullptr;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
  std::shared_ptr<SharedState> shared_;
  std::thread rect_worker_;

  HANDLE job_handle_ = nullptr;
  HANDLE child_process_ = nullptr;
  HANDLE child_thread_ = nullptr;
  HWND crosvm_hwnd_ = nullptr;
  UINT_PTR shutdown_timer_id_ = 0;

  int active_instance_id_ = 0;
  int guest_display_w_ = 1600;
  int guest_display_h_ = 900;
  double titlebar_h_logical_ = 32.0;
  double rail_w_logical_ = 44.0;
  bool show_vm_ = false;
  bool in_size_move_ = false;
  bool shutting_down_ = false;
  bool close_on_exit_ = false;
  bool restart_pending_ = false;
  bool last_maximized_ = false;

  HWND tooltip_hwnd_ = nullptr;
  std::wstring tooltip_text_;
  bool tooltip_dark_ = true;

  std::shared_ptr<LaeRecorder> recorder_;
  std::shared_ptr<std::mutex> recorder_op_mutex_;
  std::unique_ptr<LaeShmTexture> shm_texture_;
  std::unique_ptr<LaeHudOverlay> hud_overlay_;
  bool hud_requested_visible_ = false;
};

#endif  // RUNNER_LAE_BRIDGE_H_
