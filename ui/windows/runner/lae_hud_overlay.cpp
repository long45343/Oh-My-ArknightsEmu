#include "lae_hud_overlay.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>

namespace {

constexpr const wchar_t kHudWindowClassName[] = L"LAE_KEYMAP_HUD_OVERLAY";

using GetDpiForWindowFn = UINT(WINAPI*)(HWND hwnd);

struct ColorRgba {
  uint8_t r;
  uint8_t g;
  uint8_t b;
  uint8_t a;
};

inline float ClampF(float v, float lo, float hi) {
  return std::max(lo, std::min(hi, v));
}

inline float SmoothStep(float edge0, float edge1, float x) {
  if (edge1 <= edge0) {
    return x < edge0 ? 0.0f : 1.0f;
  }
  const float t = ClampF((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
  return t * t * (3.0f - 2.0f * t);
}

// Porter-Duff source-over onto a premultiplied BGRA8888 pixel buffer.
inline void BlendPixel(uint8_t* bits,
                       int stride,
                       int w,
                       int h,
                       int x,
                       int y,
                       ColorRgba src,
                       float coverage) {
  if (x < 0 || y < 0 || x >= w || y >= h || coverage <= 0.001f) {
    return;
  }
  const float sa = (static_cast<float>(src.a) / 255.0f) * ClampF(coverage, 0.0f, 1.0f);
  if (sa <= 0.001f) {
    return;
  }

  uint8_t* px = bits + static_cast<size_t>(y) * static_cast<size_t>(stride) +
                static_cast<size_t>(x) * 4u;

  const float inv_sa = 1.0f - sa;
  const float sb = static_cast<float>(src.b) * sa;
  const float sg = static_cast<float>(src.g) * sa;
  const float sr = static_cast<float>(src.r) * sa;

  const float db = static_cast<float>(px[0]);
  const float dg = static_cast<float>(px[1]);
  const float dr = static_cast<float>(px[2]);
  const float da = static_cast<float>(px[3]) / 255.0f;

  const float out_a = sa + da * inv_sa;
  px[0] = static_cast<uint8_t>(ClampF(sb + db * inv_sa + 0.5f, 0.0f, 255.0f));
  px[1] = static_cast<uint8_t>(ClampF(sg + dg * inv_sa + 0.5f, 0.0f, 255.0f));
  px[2] = static_cast<uint8_t>(ClampF(sr + dr * inv_sa + 0.5f, 0.0f, 255.0f));
  px[3] = static_cast<uint8_t>(ClampF(out_a * 255.0f + 0.5f, 0.0f, 255.0f));
}

// Signed distance to a rounded rectangle centered at (cx, cy) with half-extents
// (hx, hy) and corner radius `r`.
inline float SdfRoundedBox(float px,
                           float py,
                           float cx,
                           float cy,
                           float hx,
                           float hy,
                           float r) {
  const float dx = std::fabs(px - cx) - (hx - r);
  const float dy = std::fabs(py - cy) - (hy - r);
  const float qx = std::max(dx, 0.0f);
  const float qy = std::max(dy, 0.0f);
  const float outside = std::sqrt(qx * qx + qy * qy);
  const float inside = std::min(std::max(dx, dy), 0.0f);
  return outside + inside - r;
}

void DrawRoundedRect(uint8_t* bits,
                     int w,
                     int h,
                     float cx,
                     float cy,
                     float box_w,
                     float box_h,
                     float radius,
                     ColorRgba fill,
                     ColorRgba border,
                     float border_w) {
  const float hx = box_w * 0.5f;
  const float hy = box_h * 0.5f;
  const float r = ClampF(radius, 0.0f, std::min(hx, hy));
  const int stride = w * 4;

  const int x0 = std::max(0, static_cast<int>(std::floor(cx - hx - 3.0f)));
  const int y0 = std::max(0, static_cast<int>(std::floor(cy - hy - 3.0f)));
  const int x1 = std::min(w - 1, static_cast<int>(std::ceil(cx + hx + 3.0f)));
  const int y1 = std::min(h - 1, static_cast<int>(std::ceil(cy + hy + 3.0f)));

  for (int y = y0; y <= y1; ++y) {
    const float py = static_cast<float>(y) + 0.5f;
    for (int x = x0; x <= x1; ++x) {
      const float px = static_cast<float>(x) + 0.5f;
      const float d = SdfRoundedBox(px, py, cx, cy, hx, hy, r);
      const float outer_cov = 1.0f - SmoothStep(-0.6f, 0.6f, d);
      if (outer_cov <= 0.001f) {
        continue;
      }

      if (border_w > 0.0f && border.a > 0) {
        const float inner_cov = 1.0f - SmoothStep(-border_w - 0.6f, -border_w + 0.6f, d);
        if (fill.a > 0 && inner_cov > 0.001f) {
          BlendPixel(bits, stride, w, h, x, y, fill, inner_cov);
        }
        const float ring_cov = ClampF(outer_cov - inner_cov, 0.0f, 1.0f);
        if (ring_cov > 0.001f) {
          BlendPixel(bits, stride, w, h, x, y, border, ring_cov);
        }
      } else if (fill.a > 0) {
        BlendPixel(bits, stride, w, h, x, y, fill, outer_cov);
      }
    }
  }
}

void DrawCircle(uint8_t* bits,
                int w,
                int h,
                float cx,
                float cy,
                float radius,
                ColorRgba fill,
                ColorRgba border,
                float border_w) {
  if (radius <= 0.5f) {
    return;
  }
  const int stride = w * 4;
  const int x0 = std::max(0, static_cast<int>(std::floor(cx - radius - 2.0f)));
  const int y0 = std::max(0, static_cast<int>(std::floor(cy - radius - 2.0f)));
  const int x1 = std::min(w - 1, static_cast<int>(std::ceil(cx + radius + 2.0f)));
  const int y1 = std::min(h - 1, static_cast<int>(std::ceil(cy + radius + 2.0f)));

  for (int y = y0; y <= y1; ++y) {
    const float dy = (static_cast<float>(y) + 0.5f) - cy;
    for (int x = x0; x <= x1; ++x) {
      const float dx = (static_cast<float>(x) + 0.5f) - cx;
      const float dist = std::sqrt(dx * dx + dy * dy);
      const float d = dist - radius;
      const float outer_cov = 1.0f - SmoothStep(-0.6f, 0.6f, d);
      if (outer_cov <= 0.001f) {
        continue;
      }

      if (border_w > 0.0f && border.a > 0) {
        const float inner_cov = 1.0f - SmoothStep(-border_w - 0.6f, -border_w + 0.6f, d);
        if (fill.a > 0 && inner_cov > 0.001f) {
          BlendPixel(bits, stride, w, h, x, y, fill, inner_cov);
        }
        const float ring_cov = ClampF(outer_cov - inner_cov, 0.0f, 1.0f);
        if (ring_cov > 0.001f) {
          BlendPixel(bits, stride, w, h, x, y, border, ring_cov);
        }
      } else if (fill.a > 0) {
        BlendPixel(bits, stride, w, h, x, y, fill, outer_cov);
      }
    }
  }
}

void DrawSegment(uint8_t* bits,
                 int w,
                 int h,
                 float x1,
                 float y1,
                 float x2,
                 float y2,
                 float thickness,
                 ColorRgba color) {
  const float vx = x2 - x1;
  const float vy = y2 - y1;
  const float len_sq = vx * vx + vy * vy;
  if (len_sq < 0.001f) {
    return;
  }
  const float half_t = thickness * 0.5f;
  const float pad = half_t + 2.0f;
  const int stride = w * 4;

  const int min_x = std::max(0, static_cast<int>(std::floor(std::min(x1, x2) - pad)));
  const int min_y = std::max(0, static_cast<int>(std::floor(std::min(y1, y2) - pad)));
  const int max_x = std::min(w - 1, static_cast<int>(std::ceil(std::max(x1, x2) + pad)));
  const int max_y = std::min(h - 1, static_cast<int>(std::ceil(std::max(y1, y2) + pad)));

  for (int y = min_y; y <= max_y; ++y) {
    const float py = static_cast<float>(y) + 0.5f;
    for (int x = min_x; x <= max_x; ++x) {
      const float px = static_cast<float>(x) + 0.5f;
      const float t = ClampF(((px - x1) * vx + (py - y1) * vy) / len_sq, 0.0f, 1.0f);
      const float cx = x1 + vx * t;
      const float cy = y1 + vy * t;
      const float dist = std::sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
      const float cov = 1.0f - SmoothStep(half_t - 0.6f, half_t + 0.6f, dist);
      if (cov > 0.001f) {
        BlendPixel(bits, stride, w, h, x, y, color, cov);
      }
    }
  }
}

// Renders crisp anti-aliased text into the premultiplied BGRA DIBSection by
// rasterizing white glyphs onto a temporary black DIB with ANTIALIASED_QUALITY
// and using glyph luminance as exact coverage alpha.
void DrawTextAlpha(HDC ref_dc,
                   uint8_t* dst_bits,
                   int dst_w,
                   int dst_h,
                   HFONT font,
                   const std::wstring& text,
                   int center_x,
                   int center_y,
                   ColorRgba color) {
  if (text.empty() || !font || !ref_dc) {
    return;
  }

  HDC scratch_dc = CreateCompatibleDC(ref_dc);
  if (!scratch_dc) {
    return;
  }
  HGDIOBJ old_font = SelectObject(scratch_dc, font);

  RECT calc = {0, 0, 0, 0};
  DrawTextW(scratch_dc, text.c_str(), static_cast<int>(text.size()), &calc,
            DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
  const int tw = std::max(1, static_cast<int>(calc.right - calc.left) + 4);
  const int th = std::max(1, static_cast<int>(calc.bottom - calc.top) + 4);

  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = tw;
  bmi.bmiHeader.biHeight = -th;  // top-down
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* scratch_raw = nullptr;
  HBITMAP scratch_bmp =
      CreateDIBSection(scratch_dc, &bmi, DIB_RGB_COLORS, &scratch_raw, nullptr, 0);
  if (scratch_bmp && scratch_raw) {
    HGDIOBJ old_bmp = SelectObject(scratch_dc, scratch_bmp);
    std::memset(scratch_raw, 0, static_cast<size_t>(tw) * static_cast<size_t>(th) * 4u);

    SetBkMode(scratch_dc, TRANSPARENT);
    SetTextColor(scratch_dc, RGB(255, 255, 255));
    RECT draw_rc = {0, 0, tw, th};
    DrawTextW(scratch_dc, text.c_str(), static_cast<int>(text.size()), &draw_rc,
              DT_SINGLELINE | DT_CENTER | DT_VCENTER | DT_NOPREFIX);
    GdiFlush();

    const auto* src_bits = reinterpret_cast<const uint8_t*>(scratch_raw);
    const int dst_x0 = center_x - tw / 2;
    const int dst_y0 = center_y - th / 2;
    const int dst_stride = dst_w * 4;

    for (int y = 0; y < th; ++y) {
      const int dy = dst_y0 + y;
      if (dy < 0 || dy >= dst_h) continue;
      const uint8_t* srow = src_bits + static_cast<size_t>(y) * static_cast<size_t>(tw) * 4u;
      for (int x = 0; x < tw; ++x) {
        const int dx = dst_x0 + x;
        if (dx < 0 || dx >= dst_w) continue;
        const uint8_t lum = std::max(srow[x * 4 + 0],
                                     std::max(srow[x * 4 + 1], srow[x * 4 + 2]));
        if (lum > 0) {
          const float cov = static_cast<float>(lum) / 255.0f;
          BlendPixel(dst_bits, dst_stride, dst_w, dst_h, dx, dy, color, cov);
        }
      }
    }

    SelectObject(scratch_dc, old_bmp);
    DeleteObject(scratch_bmp);
  }

  SelectObject(scratch_dc, old_font);
  DeleteDC(scratch_dc);
}

SIZE MeasureText(HDC ref_dc, HFONT font, const std::wstring& text) {
  SIZE sz{0, 0};
  if (text.empty() || !font || !ref_dc) {
    return sz;
  }
  HGDIOBJ old_font = SelectObject(ref_dc, font);
  RECT rc = {0, 0, 0, 0};
  DrawTextW(ref_dc, text.c_str(), static_cast<int>(text.size()), &rc,
            DT_CALCRECT | DT_SINGLELINE | DT_NOPREFIX);
  SelectObject(ref_dc, old_font);
  sz.cx = rc.right - rc.left;
  sz.cy = rc.bottom - rc.top;
  return sz;
}

LRESULT CALLBACK HudWndProc(HWND hwnd,
                            UINT msg,
                            WPARAM wparam,
                            LPARAM lparam) noexcept {
  switch (msg) {
    case WM_NCHITTEST:
      return HTTRANSPARENT;
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_ERASEBKGND:
      return 1;
    default:
      break;
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

bool EnsureHudWindowClassRegistered() {
  static bool registered = false;
  if (registered) {
    return true;
  }
  WNDCLASSEXW wc = {};
  wc.cbSize = sizeof(wc);
  wc.lpfnWndProc = HudWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.lpszClassName = kHudWindowClassName;
  if (RegisterClassExW(&wc) != 0 ||
      GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
    registered = true;
    return true;
  }
  return false;
}

}  // namespace

LaeHudOverlay::LaeHudOverlay() = default;

LaeHudOverlay::~LaeHudOverlay() {
  Destroy();
}

bool LaeHudOverlay::Create(HWND owner_hwnd) {
  Destroy();
  if (!owner_hwnd || !IsWindow(owner_hwnd)) {
    return false;
  }
  if (!EnsureHudWindowClassRegistered()) {
    return false;
  }

  owner_hwnd_ = owner_hwnd;
  const DWORD ex_style =
      WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
  hwnd_ = CreateWindowExW(ex_style, kHudWindowClassName, L"", WS_POPUP, 0, 0, 1,
                          1, owner_hwnd_, nullptr, GetModuleHandleW(nullptr),
                          nullptr);
  if (!hwnd_) {
    owner_hwnd_ = nullptr;
    return false;
  }

  ShowWindow(hwnd_, SW_HIDE);
  content_dirty_ = true;
  return true;
}

void LaeHudOverlay::Destroy() {
  ReleaseSurface();
  if (hwnd_) {
    DestroyWindow(hwnd_);
    hwnd_ = nullptr;
  }
  owner_hwnd_ = nullptr;
  visible_ = false;
}

void LaeHudOverlay::SetItems(std::vector<HudItem> items, float opacity) {
  items_ = std::move(items);
  opacity_ = ClampF(opacity, 0.0f, 1.0f);
  content_dirty_ = true;

  if (!hwnd_) {
    return;
  }
  if (ShouldDisplay()) {
    RenderAndCommit();
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  } else {
    ShowWindow(hwnd_, SW_HIDE);
  }
}

void LaeHudOverlay::SetVisible(bool visible) {
  visible_ = visible;
  if (!hwnd_) {
    return;
  }
  if (ShouldDisplay()) {
    if (content_dirty_) {
      RenderAndCommit();
    } else {
      CommitPositionAndAlphaOnly();
    }
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  } else {
    ShowWindow(hwnd_, SW_HIDE);
  }
}

void LaeHudOverlay::UpdateBounds(const RECT& screen_rect) {
  const int new_w = static_cast<int>(screen_rect.right - screen_rect.left);
  const int new_h = static_cast<int>(screen_rect.bottom - screen_rect.top);
  const int old_w = static_cast<int>(bounds_.right - bounds_.left);
  const int old_h = static_cast<int>(bounds_.bottom - bounds_.top);
  const bool size_changed = (new_w != old_w) || (new_h != old_h);
  const bool pos_changed =
      (screen_rect.left != bounds_.left) || (screen_rect.top != bounds_.top);

  bounds_ = screen_rect;
  if (size_changed) {
    content_dirty_ = true;
  }

  if (!hwnd_) {
    return;
  }
  if (!ShouldDisplay()) {
    ShowWindow(hwnd_, SW_HIDE);
    return;
  }

  if (size_changed || content_dirty_) {
    RenderAndCommit();
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  } else if (pos_changed) {
    CommitPositionAndAlphaOnly();
    ShowWindow(hwnd_, SW_SHOWNOACTIVATE);
  }
}

bool LaeHudOverlay::IsVisible() const {
  return visible_ && hwnd_ != nullptr && IsWindowVisible(hwnd_) != 0;
}

HWND LaeHudOverlay::GetHandle() const {
  return hwnd_;
}

bool LaeHudOverlay::ShouldDisplay() const {
  if (!visible_ || !hwnd_ || items_.empty() || opacity_ <= 0.01f) {
    return false;
  }
  if (owner_hwnd_ && (!IsWindow(owner_hwnd_) || IsIconic(owner_hwnd_))) {
    return false;
  }
  const int w = static_cast<int>(bounds_.right - bounds_.left);
  const int h = static_cast<int>(bounds_.bottom - bounds_.top);
  return w >= 16 && h >= 16;
}

float LaeHudOverlay::QueryDpiScale() const {
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32 && owner_hwnd_) {
    auto fn = reinterpret_cast<GetDpiForWindowFn>(
        GetProcAddress(user32, "GetDpiForWindow"));
    if (fn) {
      const UINT dpi = fn(owner_hwnd_);
      if (dpi > 0) {
        return static_cast<float>(dpi) / 96.0f;
      }
    }
  }
  return 1.0f;
}

void LaeHudOverlay::EnsureSurface(int width, int height) {
  if (mem_dc_ && dib_bitmap_ && dib_bits_ && surface_w_ == width &&
      surface_h_ == height) {
    return;
  }
  ReleaseSurface();

  HDC screen_dc = GetDC(nullptr);
  mem_dc_ = CreateCompatibleDC(screen_dc);
  ReleaseDC(nullptr, screen_dc);
  if (!mem_dc_) {
    return;
  }

  BITMAPINFO bmi = {};
  bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bmi.bmiHeader.biWidth = width;
  bmi.bmiHeader.biHeight = -height;  // top-down 32-bit BGRA
  bmi.bmiHeader.biPlanes = 1;
  bmi.bmiHeader.biBitCount = 32;
  bmi.bmiHeader.biCompression = BI_RGB;

  void* raw_bits = nullptr;
  dib_bitmap_ =
      CreateDIBSection(mem_dc_, &bmi, DIB_RGB_COLORS, &raw_bits, nullptr, 0);
  if (!dib_bitmap_ || !raw_bits) {
    ReleaseSurface();
    return;
  }

  old_bitmap_ = SelectObject(mem_dc_, dib_bitmap_);
  dib_bits_ = reinterpret_cast<uint8_t*>(raw_bits);
  surface_w_ = width;
  surface_h_ = height;
}

void LaeHudOverlay::ReleaseSurface() {
  if (mem_dc_ && old_bitmap_) {
    SelectObject(mem_dc_, old_bitmap_);
    old_bitmap_ = nullptr;
  }
  if (dib_bitmap_) {
    DeleteObject(dib_bitmap_);
    dib_bitmap_ = nullptr;
  }
  if (mem_dc_) {
    DeleteDC(mem_dc_);
    mem_dc_ = nullptr;
  }
  dib_bits_ = nullptr;
  surface_w_ = 0;
  surface_h_ = 0;
}

void LaeHudOverlay::CommitPositionAndAlphaOnly() {
  if (!hwnd_ || !mem_dc_) {
    return;
  }
  POINT dst_pt{bounds_.left, bounds_.top};
  BLENDFUNCTION bf{};
  bf.BlendOp = AC_SRC_OVER;
  bf.BlendFlags = 0;
  bf.SourceConstantAlpha =
      static_cast<BYTE>(ClampF(opacity_ * 255.0f + 0.5f, 0.0f, 255.0f));
  bf.AlphaFormat = AC_SRC_ALPHA;
  UpdateLayeredWindow(hwnd_, nullptr, &dst_pt, nullptr, nullptr, nullptr, 0,
                      &bf, ULW_ALPHA);
}

void LaeHudOverlay::RenderAndCommit() {
  if (!hwnd_) {
    return;
  }
  const int w = static_cast<int>(bounds_.right - bounds_.left);
  const int h = static_cast<int>(bounds_.bottom - bounds_.top);
  if (w < 16 || h < 16) {
    return;
  }

  EnsureSurface(w, h);
  if (!mem_dc_ || !dib_bits_) {
    return;
  }

  std::memset(dib_bits_, 0,
              static_cast<size_t>(w) * static_cast<size_t>(h) * 4u);

  const float scale = QueryDpiScale();
  const int key_font_h = -std::max(11, static_cast<int>(13.0f * scale + 0.5f));
  const int cap_font_h = -std::max(9, static_cast<int>(10.0f * scale + 0.5f));

  HFONT key_font = CreateFontW(
      key_font_h, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
      OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY,
      DEFAULT_PITCH | FF_DONTCARE, L"Segoe UI");
  HFONT cap_font = CreateFontW(
      cap_font_h, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
      OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, ANTIALIASED_QUALITY,
      DEFAULT_PITCH | FF_DONTCARE, L"Microsoft YaHei UI");

  const ColorRgba shadow_col{0, 0, 0, 90};
  const ColorRgba glass_fill{20, 24, 30, 185};
  const ColorRgba tap_border{242, 246, 252, 215};
  const ColorRgba repeat_border{86, 206, 255, 230};
  const ColorRgba swipe_accent{255, 196, 86, 230};
  const ColorRgba dpad_fill{18, 22, 28, 72};
  const ColorRgba dpad_ring{240, 244, 250, 175};
  const ColorRgba text_white{250, 252, 255, 245};
  const ColorRgba caption_fill{16, 20, 26, 155};
  const ColorRgba caption_text{220, 228, 238, 225};

  auto draw_keycap = [&](float cx, float cy, const std::wstring& label,
                         const std::wstring& caption, ColorRgba border_col,
                         bool repeat_ring) {
    const std::wstring shown = label.empty() ? L"\u2022" : label;
    const SIZE text_sz = MeasureText(mem_dc_, key_font, shown);
    const float pad_x = 10.0f * scale;
    const float min_side = 28.0f * scale;
    const float box_h = std::max(min_side, static_cast<float>(text_sz.cy) + 10.0f * scale);
    const float box_w = std::max(box_h, static_cast<float>(text_sz.cx) + pad_x * 2.0f);
    const float corner_r = std::min(box_h * 0.5f, 9.0f * scale);

    // Subtle drop shadow
    DrawRoundedRect(dib_bits_, w, h, cx, cy + 2.0f * scale, box_w + 2.0f * scale,
                    box_h + 2.0f * scale, corner_r + 1.0f * scale, shadow_col,
                    ColorRgba{0, 0, 0, 0}, 0.0f);

    if (repeat_ring) {
      // Subtle outer accent halo for repeat_tap bindings
      DrawRoundedRect(dib_bits_, w, h, cx, cy, box_w + 6.0f * scale,
                      box_h + 6.0f * scale, corner_r + 3.0f * scale,
                      ColorRgba{0, 0, 0, 0},
                      ColorRgba{repeat_border.r, repeat_border.g, repeat_border.b, 120},
                      1.2f * scale);
    }

    DrawRoundedRect(dib_bits_, w, h, cx, cy, box_w, box_h, corner_r, glass_fill,
                    border_col, 1.5f * scale);

    DrawTextAlpha(mem_dc_, dib_bits_, w, h, key_font, shown,
                  static_cast<int>(cx + 0.5f), static_cast<int>(cy + 0.5f),
                  text_white);

    if (!caption.empty()) {
      const SIZE cap_sz = MeasureText(mem_dc_, cap_font, caption);
      const float cw = static_cast<float>(cap_sz.cx) + 10.0f * scale;
      const float ch = static_cast<float>(cap_sz.cy) + 4.0f * scale;
      const float cap_cy = cy + box_h * 0.5f + ch * 0.5f + 4.0f * scale;
      DrawRoundedRect(dib_bits_, w, h, cx, cap_cy, cw, ch, ch * 0.5f,
                      caption_fill, ColorRgba{0, 0, 0, 0}, 0.0f);
      DrawTextAlpha(mem_dc_, dib_bits_, w, h, cap_font, caption,
                    static_cast<int>(cx + 0.5f), static_cast<int>(cap_cy + 0.5f),
                    caption_text);
    }
  };

  for (const auto& item : items_) {
    const float cx = ClampF(item.x, 0.0f, 1.0f) * static_cast<float>(w - 1);
    const float cy = ClampF(item.y, 0.0f, 1.0f) * static_cast<float>(h - 1);

    if (item.kind == L"dpad") {
      // Match Rust keymap_engine.rs: radius_px = radius * guest_h.
      const float r_px = std::max(26.0f * scale, item.radius * static_cast<float>(h));
      DrawCircle(dib_bits_, w, h, cx, cy, r_px, dpad_fill, dpad_ring, 1.8f * scale);
      DrawCircle(dib_bits_, w, h, cx, cy, 4.0f * scale,
                 ColorRgba{255, 255, 255, 130}, ColorRgba{0, 0, 0, 0}, 0.0f);

      // Subtle directional tick marks on the ring perimeter.
      const float tick_inner = r_px - 8.0f * scale;
      const float tick_outer = r_px - 2.0f * scale;
      const ColorRgba tick_col{245, 248, 255, 165};
      DrawSegment(dib_bits_, w, h, cx, cy - tick_outer, cx, cy - tick_inner,
                  1.5f * scale, tick_col);
      DrawSegment(dib_bits_, w, h, cx, cy + tick_inner, cx, cy + tick_outer,
                  1.5f * scale, tick_col);
      DrawSegment(dib_bits_, w, h, cx - tick_outer, cy, cx - tick_inner, cy,
                  1.5f * scale, tick_col);
      DrawSegment(dib_bits_, w, h, cx + tick_inner, cy, cx + tick_outer, cy,
                  1.5f * scale, tick_col);

      draw_keycap(cx, cy, item.key_label.empty() ? L"WASD" : item.key_label,
                  item.caption, dpad_ring, false);
    } else if (item.kind == L"swipe") {
      const float ex = ClampF(item.x2, 0.0f, 1.0f) * static_cast<float>(w - 1);
      const float ey = ClampF(item.y2, 0.0f, 1.0f) * static_cast<float>(h - 1);
      const float dx = ex - cx;
      const float dy = ey - cy;
      const float len = std::sqrt(dx * dx + dy * dy);

      if (len > 4.0f) {
        DrawSegment(dib_bits_, w, h, cx, cy, ex, ey, 2.6f * scale, swipe_accent);

        // Arrowhead at (ex, ey)
        const float ux = dx / len;
        const float uy = dy / len;
        const float head_len = 11.0f * scale;
        const float head_w = 6.0f * scale;
        const float bx = ex - ux * head_len;
        const float by = ey - uy * head_len;
        const float px = -uy * head_w;
        const float py = ux * head_w;
        DrawSegment(dib_bits_, w, h, ex, ey, bx + px, by + py, 2.4f * scale,
                    swipe_accent);
        DrawSegment(dib_bits_, w, h, ex, ey, bx - px, by - py, 2.4f * scale,
                    swipe_accent);
      }

      DrawCircle(dib_bits_, w, h, ex, ey, 6.0f * scale,
                 ColorRgba{255, 196, 86, 80}, swipe_accent, 1.5f * scale);
      draw_keycap(cx, cy, item.key_label, item.caption, swipe_accent, false);
    } else if (item.kind == L"repeat_tap") {
      draw_keycap(cx, cy, item.key_label, item.caption, repeat_border, true);
    } else {
      // Default: "tap" (or any unknown point-binding kind)
      draw_keycap(cx, cy, item.key_label, item.caption, tap_border, false);
    }
  }

  if (key_font) DeleteObject(key_font);
  if (cap_font) DeleteObject(cap_font);

  POINT dst_pt{bounds_.left, bounds_.top};
  SIZE dst_sz{w, h};
  POINT src_pt{0, 0};
  BLENDFUNCTION bf{};
  bf.BlendOp = AC_SRC_OVER;
  bf.BlendFlags = 0;
  bf.SourceConstantAlpha =
      static_cast<BYTE>(ClampF(opacity_ * 255.0f + 0.5f, 0.0f, 255.0f));
  bf.AlphaFormat = AC_SRC_ALPHA;

  UpdateLayeredWindow(hwnd_, nullptr, &dst_pt, &dst_sz, mem_dc_, &src_pt, 0,
                      &bf, ULW_ALPHA);
  content_dirty_ = false;
}
