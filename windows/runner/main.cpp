#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shellapi.h>

#ifdef _DEBUG
#include "debug_start_delay.h"
#endif
#include "flutter_window.h"
#include "incoming_file_forwarding.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const HANDLE instance_mutex =
      CreateMutexW(nullptr, TRUE, L"Local\\io.github.asingingbird.buddy");
  if (instance_mutex == nullptr)
    return EXIT_FAILURE;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = WaitForIncomingFileWindow(instance_mutex);
    if (existing == nullptr) {
      CloseHandle(instance_mutex);
      return EXIT_FAILURE;
    }
    if (IsIconic(existing)) {
      ShowWindow(existing, SW_RESTORE);
    }
    SetForegroundWindow(existing);
    int argument_count = 0;
    wchar_t **arguments =
        CommandLineToArgvW(GetCommandLineW(), &argument_count);
    if (arguments == nullptr) {
      CloseHandle(instance_mutex);
      return EXIT_FAILURE;
    }
    std::wstring absolute_path;
    for (int i = 1; i < argument_count; ++i) {
      if (!GetAbsoluteIncomingFilePath(absolute_path, arguments[i])) {
        LocalFree(arguments);
        CloseHandle(instance_mutex);
        return EXIT_FAILURE;
      }
      const std::string argument = Utf8FromUtf16(absolute_path.c_str());
      if (argument.empty()) {
        LocalFree(arguments);
        CloseHandle(instance_mutex);
        return EXIT_FAILURE;
      }
      COPYDATASTRUCT payload{};
      payload.dwData = 1;
      payload.cbData = static_cast<DWORD>(argument.size() + 1);
      payload.lpData = const_cast<char *>(argument.c_str());
      if (SendMessageW(existing, WM_COPYDATA, 0,
                       reinterpret_cast<LPARAM>(&payload)) != TRUE) {
        LocalFree(arguments);
        CloseHandle(instance_mutex);
        return EXIT_FAILURE;
      }
    }
    LocalFree(arguments);
    CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

#ifdef _DEBUG
  SleepForDebugStartDelay();  // BUDDY_START_DELAY_MS: before the window exists
#endif
  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Buddy", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  ReleaseMutex(instance_mutex);
  CloseHandle(instance_mutex);
  return EXIT_SUCCESS;
}
