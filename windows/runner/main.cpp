#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Center initial 1200x720 window in the primary monitor work area so ANGLE
  // does not rebuild its swapchain from a post-launch Dart resize/center call.
  const unsigned int kInitialWidth = 1200;
  const unsigned int kInitialHeight = 720;
  Win32Window::Point origin(80, 60);
  Win32Window::Size size(kInitialWidth, kInitialHeight);
  RECT work_area{};
  if (::SystemParametersInfo(SPI_GETWORKAREA, 0, &work_area, 0)) {
    const POINT pt = {work_area.left, work_area.top};
    HMONITOR monitor = ::MonitorFromPoint(pt, MONITOR_DEFAULTTOPRIMARY);
    UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    const double scale = dpi > 0 ? (dpi / 96.0) : 1.0;
    const int work_w_logical =
        static_cast<int>((work_area.right - work_area.left) / scale);
    const int work_h_logical =
        static_cast<int>((work_area.bottom - work_area.top) / scale);
    const int origin_x = static_cast<int>(work_area.left / scale) +
                         (work_w_logical - static_cast<int>(kInitialWidth)) / 2;
    const int origin_y =
        static_cast<int>(work_area.top / scale) +
        (work_h_logical - static_cast<int>(kInitialHeight)) / 2;
    origin = Win32Window::Point(origin_x > 0 ? origin_x : 0,
                                origin_y > 0 ? origin_y : 0);
  }
  if (!window.Create(L"Dreamisle", origin, size)) {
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
