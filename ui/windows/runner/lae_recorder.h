#ifndef RUNNER_LAE_RECORDER_H_
#define RUNNER_LAE_RECORDER_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <atomic>
#include <cstdint>
#include <mutex>
#include <string>
#include <thread>

// Hardware-accelerated H.264 MP4 screen recorder reading top-down RGBA8888
// frames directly from `Local\lae-fb-<instance_id>` Shared Memory.
// Works even when the emulator window is occluded or minimized.
class LaeRecorder {
 public:
  struct Status {
    bool recording = false;
    uint64_t elapsed_ms = 0;
    uint64_t frames_written = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    std::wstring output_path;
    std::string last_error;
  };

  LaeRecorder();
  ~LaeRecorder();

  LaeRecorder(const LaeRecorder&) = delete;
  LaeRecorder& operator=(const LaeRecorder&) = delete;

  // Starts recording `instance_id` to `output_path` (.mp4) at `fps` (15..60)
  // and `bitrate_mbps` (1..50). Returns true once the encoder is initialized
  // and writing has begun; otherwise returns false and fills `error_out`.
  bool Start(int instance_id,
             const std::wstring& output_path,
             int fps,
             int bitrate_mbps,
             std::string* error_out);

  // Stops recording, joins the worker thread, finalizes the MP4 container
  // (writing the moov atom), and returns the final status snapshot.
  Status Stop();

  // Returns a thread-safe snapshot of the current recorder state.
  Status GetStatus() const;

 private:
  struct InitHandshake;

  void WorkerMain(int instance_id,
                  std::wstring output_path,
                  int fps,
                  int bitrate_mbps,
                  InitHandshake* handshake);

  mutable std::mutex status_mutex_;
  Status status_;
  uint64_t start_tick_ms_ = 0;
  bool hardware_accelerated_ = false;

  std::atomic<bool> stop_requested_{false};
  std::thread worker_;
};

#endif  // RUNNER_LAE_RECORDER_H_
