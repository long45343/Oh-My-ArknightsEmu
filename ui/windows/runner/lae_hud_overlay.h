#ifndef RUNNER_LAE_HUD_OVERLAY_H_
#define RUNNER_LAE_HUD_OVERLAY_H_

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <string>
#include <vector>

// Lightweight click-through gameplay keycap HUD overlay.
// Implemented as an owned Win32 WS_POPUP layered window rendered via a 32-bit
// premultiplied-ARGB DIBSection and UpdateLayeredWindow -- zero extra SDK deps,
// zero mouse/keyboard interception, stays directly above the embedded crosvm
// child viewport without floating over unrelated desktop windows.
class LaeHudOverlay {
 public:
  struct HudItem {
    std::wstring kind;       // L"tap", L"repeat_tap", L"dpad", L"swipe"
    std::wstring key_label;  // e.g. L"Space", L"Q", L"WASD"
    std::wstring caption;    // optional short description
    float x = 0.0f;          // normalized [0, 1]
    float y = 0.0f;          // normalized [0, 1]
    float x2 = 0.0f;         // normalized [0, 1] (swipe endpoint)
    float y2 = 0.0f;         // normalized [0, 1] (swipe endpoint)
    float radius = 0.0f;     // normalized to viewport height (dpad)
  };

  LaeHudOverlay();
  ~LaeHudOverlay();

  LaeHudOverlay(const LaeHudOverlay&) = delete;
  LaeHudOverlay& operator=(const LaeHudOverlay&) = delete;

  // Creates the owned layered popup window (initially hidden).
  bool Create(HWND owner_hwnd);

  // Destroys the popup window and frees GDI surfaces.
  void Destroy();

  // Replaces displayed keycap items and global opacity [0.0, 1.0].
  void SetItems(std::vector<HudItem> items, float opacity);

  // Shows or hides the HUD overlay (automatically suppressed if owner is
  // minimized, bounds are empty, or no items are configured).
  void SetVisible(bool visible);

  // Syncs the overlay strictly to the crosvm viewport screen rectangle.
  void UpdateBounds(const RECT& screen_rect);

  bool IsVisible() const;
  HWND GetHandle() const;

 private:
  void EnsureSurface(int width, int height);
  void ReleaseSurface();
  void RenderAndCommit();
  void CommitPositionAndAlphaOnly();
  bool ShouldDisplay() const;
  float QueryDpiScale() const;

  HWND owner_hwnd_ = nullptr;
  HWND hwnd_ = nullptr;

  HDC mem_dc_ = nullptr;
  HBITMAP dib_bitmap_ = nullptr;
  HGDIOBJ old_bitmap_ = nullptr;
  uint8_t* dib_bits_ = nullptr;
  int surface_w_ = 0;
  int surface_h_ = 0;

  RECT bounds_{0, 0, 0, 0};
  std::vector<HudItem> items_;
  float opacity_ = 0.75f;
  bool visible_ = false;
  bool content_dirty_ = true;
};

#endif  // RUNNER_LAE_HUD_OVERLAY_H_
