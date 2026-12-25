#ifndef RUNNER_INCOMING_FILE_FORWARDING_H_
#define RUNNER_INCOMING_FILE_FORWARDING_H_

#include <windows.h>

#include <string>

// Resolve in the sending process: the running instance may have a different
// working directory. Keep UTF-16 until the caller encodes the IPC payload.
inline bool GetAbsoluteIncomingFilePath(std::wstring &path,
                                        const wchar_t *argument) {
  const DWORD capacity = GetFullPathNameW(argument, 0, nullptr, nullptr);
  if (capacity == 0) return false;
  path.resize(capacity);
  const DWORD length =
      GetFullPathNameW(argument, capacity, path.data(), nullptr);
  if (length == 0 || length >= capacity) {
    path.clear();
    return false;
  }
  path.resize(length);
  return true;
}

// The first process owns the mutex until exit. A second launch must not report
// success before its window exists, nor wait forever after startup has failed.
inline HWND WaitForIncomingFileWindow(
    HANDLE instance_mutex,
    const wchar_t *window_class = L"FLUTTER_RUNNER_WIN32_WINDOW",
    const wchar_t *window_title = L"Buddy") {
  for (;;) {
    HWND window = FindWindowW(window_class, window_title);
    if (window != nullptr) return window;
    const DWORD status = WaitForSingleObject(instance_mutex, 50);
    if (status == WAIT_OBJECT_0 || status == WAIT_ABANDONED) {
      ReleaseMutex(instance_mutex);
      return nullptr;
    }
    if (status == WAIT_FAILED) return nullptr;
  }
}

#endif  // RUNNER_INCOMING_FILE_FORWARDING_H_
