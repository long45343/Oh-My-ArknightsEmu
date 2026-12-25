#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

class Win32Window {
 public:
  struct Point {
    unsigned int x;
    unsigned int y;
    Point(unsigned int x, unsigned int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  Win32Window();
  virtual ~Win32Window();

  bool Create(const std::wstring& title, const Point& origin, const Size& size);
  bool Show();
  void Destroy();
  void SetChildContent(HWND content);
  HWND GetHandle();
  HWND GetChildContent() const;
  void SetQuitOnClose(bool quit_on_close);
  RECT GetClientArea();
  double GetDpiScale() const;
  void SetTitlebarReserveLogical(double width_logical);
  void SetKeyForwardTarget(HWND target);

 protected:
  virtual LRESULT MessageHandler(HWND window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;
  virtual bool OnCreate();
  virtual void OnDestroy();

 private:
  friend class WindowClassRegistrar;

  static LRESULT CALLBACK WndProc(HWND const window,
                                  UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;
  static LRESULT CALLBACK ChildBorderForwardProc(HWND const hwnd,
                                                 UINT const msg,
                                                 WPARAM const wparam,
                                                 LPARAM const lparam) noexcept;
  static Win32Window* GetThisFromHandle(HWND const window) noexcept;
  static void UpdateTheme(HWND const window);
  LRESULT HitTestBorderless(HWND hwnd, LPARAM lparam) const noexcept;

  bool quit_on_close_ = false;
  HWND window_handle_ = nullptr;
  HWND child_content_ = nullptr;
  HWND key_forward_target_ = nullptr;
  double titlebar_reserve_logical_ = 138.0;
};

#endif  // RUNNER_WIN32_WINDOW_H_
