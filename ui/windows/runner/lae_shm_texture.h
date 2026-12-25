#ifndef RUNNER_LAE_SHM_TEXTURE_H_
#define RUNNER_LAE_SHM_TEXTURE_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <flutter/texture_registrar.h>

#include <atomic>
#include <cstdint>
#include <memory>
#include <thread>

// Streams live top-down RGBA8888 frames from `Local\lae-fb-<instance_id>`
// Shared Memory into a Flutter PixelBufferTexture so the Visual Keymap Editor
// can render a live game preview canvas (`Texture(textureId: id)`) with zero
// WS_CHILD z-order conflicts.
class LaeShmTexture {
 public:
  explicit LaeShmTexture(flutter::TextureRegistrar* registrar);
  ~LaeShmTexture();

  LaeShmTexture(const LaeShmTexture&) = delete;
  LaeShmTexture& operator=(const LaeShmTexture&) = delete;

  // Registers a Flutter external texture and starts background SHM capture at
  // `target_fps` (clamped 5..60, default 30). Returns texture ID >= 0 on
  // success, or -1 on failure. If already running, cleanly restarts.
  int64_t Start(int instance_id, int target_fps = 30);

  // Stops the capture thread and unregisters the Flutter texture cleanly.
  void Stop();

  bool IsRunning() const;
  int64_t texture_id() const;

 private:
  struct SharedBufferState;

  void CaptureLoop(std::shared_ptr<SharedBufferState> state,
                   int instance_id,
                   int target_fps,
                   int64_t tid);

  flutter::TextureRegistrar* registrar_ = nullptr;
  std::shared_ptr<SharedBufferState> state_;
  std::atomic<bool> stop_requested_{false};
  std::atomic<bool> running_{false};
  std::atomic<int64_t> texture_id_{-1};
  std::thread worker_;
};

#endif  // RUNNER_LAE_SHM_TEXTURE_H_
