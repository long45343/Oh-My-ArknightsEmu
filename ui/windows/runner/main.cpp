#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t* command_line, _In_ int show_command) {
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  // Center initial 1324x752 logical window (1280x720 viewport + 44px rail + 32px titlebar)
  // clamped inside primary monitor work area.
  RECT work = {0, 0, 1920, 1080};
  SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
  HMONITOR monitor = MonitorFromPoint(POINT{work.left, work.top}, MONITOR_DEFAULTTOPRIMARY);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale = dpi > 0 ? static_cast<double>(dpi) / 96.0 : 1.0;

  int work_w_log = static_cast<int>((work.right - work.left) / scale);
  int work_h_log = static_cast<int>((work.bottom - work.top) / scale);
  int win_w_log = std::min(1324, std::max(760, work_w_log - 48));
  int win_h_log = std::min(752, std::max(460, work_h_log - 48));
  int origin_x_log = static_cast<int>(work.left / scale) + (work_w_log - win_w_log) / 2;
  int origin_y_log = static_cast<int>(work.top / scale) + (work_h_log - win_h_log) / 2;

  FlutterWindow window(project);
  Win32Window::Point origin(static_cast<unsigned int>(std::max(0, origin_x_log)),
                            static_cast<unsigned int>(std::max(0, origin_y_log)));
  Win32Window::Size size(static_cast<unsigned int>(win_w_log),
                         static_cast<unsigned int>(win_h_log));
  if (!window.Create(L"Oh-My-ArknightsEmu", origin, size)) {
    ::CoUninitialize();
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
