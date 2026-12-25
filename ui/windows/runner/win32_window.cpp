#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include "resource.h"

namespace {

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

constexpr double kTitlebarHeightLogical = 32.0;
constexpr double kResizeBorderLogical = 6.0;
constexpr const wchar_t kOrigChildProcProp[] = L"LAE_ORIG_CHILD_PROC";

static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);
using GetDpiForWindowFn = UINT(WINAPI*)(HWND hwnd);
using GetSystemMetricsForDpiFn = int(WINAPI*)(int nIndex, UINT dpi);

int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

UINT QueryWindowDpi(HWND hwnd);

UINT QueryWindowDpi(HWND hwnd) {
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32) {
    auto fn = reinterpret_cast<GetDpiForWindowFn>(
        GetProcAddress(user32, "GetDpiForWindow"));
    if (fn && hwnd) {
      UINT dpi = fn(hwnd);
      if (dpi > 0) {
        return dpi;
      }
    }
  }
  return 96;
}

int QuerySystemMetricForDpi(int index, UINT dpi) {
  HMODULE user32 = GetModuleHandleW(L"user32.dll");
  if (user32) {
    auto fn = reinterpret_cast<GetSystemMetricsForDpiFn>(
        GetProcAddress(user32, "GetSystemMetricsForDpi"));
    if (fn) {
      return fn(index, dpi);
    }
  }
  return GetSystemMetrics(index);
}

void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  const wchar_t* GetWindowClass();
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;
  static WindowClassRegistrar* instance_;
  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_, SW_SHOWNORMAL) != 0;
}

LRESULT CALLBACK Win32Window::ChildBorderForwardProc(
    HWND const hwnd,
    UINT const msg,
    WPARAM const wparam,
    LPARAM const lparam) noexcept {
  auto orig = reinterpret_cast<WNDPROC>(GetPropW(hwnd, kOrigChildProcProp));
  if (msg == WM_NCHITTEST) {
    HWND parent = GetParent(hwnd);
    if (parent && !IsZoomed(parent)) {
      POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      ScreenToClient(parent, &pt);
      RECT rc = {};
      GetClientRect(parent, &rc);
      const double scale = static_cast<double>(QueryWindowDpi(parent)) / 96.0;
      const int border = static_cast<int>(kResizeBorderLogical * scale);
      if (pt.x < border || pt.x >= (rc.right - rc.left) - border ||
          pt.y < border || pt.y >= (rc.bottom - rc.top) - border) {
        return HTTRANSPARENT;
      }
    }
  } else if (msg == WM_KEYDOWN || msg == WM_KEYUP) {
    HWND parent = GetParent(hwnd);
    if (Win32Window* that = parent ? GetThisFromHandle(parent) : nullptr) {
      HWND target = that->key_forward_target_;
      if (target && IsWindow(target)) {
        PostMessageW(target, msg, wparam, lparam);
      }
    }
  } else if (msg == WM_NCDESTROY) {
    RemovePropW(hwnd, kOrigChildProcProp);
  }
  if (orig) {
    return CallWindowProcW(orig, hwnd, msg, wparam, lparam);
  }
  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT Win32Window::HitTestBorderless(HWND hwnd, LPARAM lparam) const noexcept {
  LRESULT base = DefWindowProc(hwnd, WM_NCHITTEST, 0, lparam);
  if (base != HTCLIENT) {
    return base;
  }

  POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
  ScreenToClient(hwnd, &pt);

  RECT rc = {};
  GetClientRect(hwnd, &rc);
  const int cw = rc.right - rc.left;
  const int ch = rc.bottom - rc.top;
  const double scale = GetDpiScale();
  const int border = static_cast<int>(kResizeBorderLogical * scale);
  const int title_h = static_cast<int>(kTitlebarHeightLogical * scale);
  const int reserve = static_cast<int>(titlebar_reserve_logical_ * scale);

  if (!IsZoomed(hwnd)) {
    const bool left = pt.x < border;
    const bool right = pt.x >= cw - border;
    const bool top = pt.y < border;
    const bool bottom = pt.y >= ch - border;

    if (top && left) return HTTOPLEFT;
    if (top && right) return HTTOPRIGHT;
    if (bottom && left) return HTBOTTOMLEFT;
    if (bottom && right) return HTBOTTOMRIGHT;
    if (left) return HTLEFT;
    if (right) return HTRIGHT;
    if (top) return HTTOP;
    if (bottom) return HTBOTTOM;
  }

  if (pt.y >= 0 && pt.y < title_h && pt.x < cw - reserve) {
    return HTCAPTION;
  }

  return HTCLIENT;
}

LRESULT Win32Window::MessageHandler(HWND hwnd,
                                    UINT const message,
                                    WPARAM const wparam,
                                    LPARAM const lparam) noexcept {
  switch (message) {
    case WM_NCCALCSIZE: {
      if (wparam == TRUE) {
        if (IsZoomed(hwnd)) {
          auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
          UINT dpi = QueryWindowDpi(hwnd);
          int pad = QuerySystemMetricForDpi(SM_CXFRAME, dpi) +
                    QuerySystemMetricForDpi(SM_CXPADDEDBORDER, dpi);
          params->rgrc[0].left += pad;
          params->rgrc[0].top += pad;
          params->rgrc[0].right -= pad;
          params->rgrc[0].bottom -= pad;
        }
        return 0;
      }
      break;
    }

    case WM_NCHITTEST:
      return HitTestBorderless(hwnd, lparam);

    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      const double scale = GetDpiScale();
      mmi->ptMinTrackSize.x = static_cast<LONG>(760.0 * scale);
      mmi->ptMinTrackSize.y = static_cast<LONG>(460.0 * scale);
      return 0;
    }

    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;
      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }

    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr && LOWORD(wparam) != WA_INACTIVE) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_KEYDOWN:
    case WM_KEYUP:
      if (key_forward_target_ != nullptr && IsWindow(key_forward_target_)) {
        PostMessageW(key_forward_target_, message, wparam, lparam);
      }
      break;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  LONG_PTR style = GetWindowLongPtrW(content, GWL_STYLE);
  SetWindowLongPtrW(content, GWL_STYLE, style | WS_CLIPSIBLINGS);
  SetParent(content, window_handle_);
  if (!GetPropW(content, kOrigChildProcProp)) {
    LONG_PTR prev_proc = SetWindowLongPtrW(
        content, GWLP_WNDPROC,
        reinterpret_cast<LONG_PTR>(Win32Window::ChildBorderForwardProc));
    if (prev_proc != 0) {
      SetPropW(content, kOrigChildProcProp, reinterpret_cast<HANDLE>(prev_proc));
    }
  }
  RECT frame = GetClientArea();
  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);
  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame = {};
  if (window_handle_) {
    GetClientRect(window_handle_, &frame);
  }
  return frame;
}

double Win32Window::GetDpiScale() const {
  return static_cast<double>(QueryWindowDpi(window_handle_)) / 96.0;
}

void Win32Window::SetTitlebarReserveLogical(double width_logical) {
  if (width_logical >= 0.0 && width_logical <= 600.0) {
    titlebar_reserve_logical_ = width_logical;
  }
}

void Win32Window::SetKeyForwardTarget(HWND target) {
  key_forward_target_ = target;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

HWND Win32Window::GetChildContent() const {
  return child_content_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  return true;
}

void Win32Window::OnDestroy() {}

void Win32Window::UpdateTheme(HWND const window) {
  DWORD light_mode = 0;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
