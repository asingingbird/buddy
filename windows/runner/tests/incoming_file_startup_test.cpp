#include "../incoming_file_forwarding.h"
#include "../../../lib/core/incoming_file_inbox.h"

#include <cassert>
#include <chrono>
#include <future>
#include <string>

int main() {
  // Resolve while still in the sender's CWD, then simulate a receiver rooted
  // elsewhere. Unicode and spaces must survive without requiring a real file.
  const DWORD cwd_capacity = GetCurrentDirectoryW(0, nullptr);
  assert(cwd_capacity != 0);
  std::wstring sender_cwd(cwd_capacity, L'\0');
  const DWORD cwd_length =
      GetCurrentDirectoryW(cwd_capacity, sender_cwd.data());
  assert(cwd_length != 0 && cwd_length < cwd_capacity);
  sender_cwd.resize(cwd_length);
  std::wstring forwarded;
  assert(GetAbsoluteIncomingFilePath(forwarded, L"folder\\\u4e2d\u6587 file.bbk"));
  const std::wstring expected = sender_cwd + L"\\folder\\\u4e2d\u6587 file.bbk";
  assert(forwarded == expected);
  const std::wstring receiver_cwd = sender_cwd.substr(0, 3);
  assert(SetCurrentDirectoryW(receiver_cwd.c_str()));
  std::wstring received;
  assert(GetAbsoluteIncomingFilePath(received, forwarded.c_str()));
  assert(received == expected);
  assert(SetCurrentDirectoryW(sender_cwd.c_str()));

  std::wstring drive_relative;
  assert(GetAbsoluteIncomingFilePath(drive_relative, L".\\first.bbk"));
  assert(drive_relative == sender_cwd + L"\\first.bbk");

  IncomingFileInbox inbox;
  assert(!inbox.Enqueue("first.bbk"));
  assert(!inbox.Enqueue("second.bs"));
  assert(!inbox.Enqueue("third.json"));
  assert((inbox.Drain() == std::vector<std::string>{
                              "first.bbk", "second.bs", "third.json"}));
  assert(inbox.Enqueue("fourth.bbk"));
  assert(inbox.Enqueue("fifth.bbk"));
  assert(inbox.Drain().size() == 2);
  assert(inbox.Drain().empty());

  const auto name = L"BuddyIncomingFileStartupTest";
  WNDCLASSW window_class{};
  window_class.lpfnWndProc = DefWindowProcW;
  window_class.hInstance = GetModuleHandleW(nullptr);
  window_class.lpszClassName = name;
  assert(RegisterClassW(&window_class));
  HANDLE mutex = CreateMutexW(nullptr, TRUE, nullptr);
  assert(mutex);
  auto second_launch = std::async(std::launch::async, [=]() {
    return WaitForIncomingFileWindow(mutex, name, name);
  });
  assert(second_launch.wait_for(std::chrono::milliseconds(200)) ==
         std::future_status::timeout);
  HWND window = CreateWindowW(name, name, 0, 0, 0, 100, 100, nullptr, nullptr,
                              window_class.hInstance, nullptr);
  assert(window);
  assert(second_launch.wait_for(std::chrono::seconds(5)) == std::future_status::ready);
  assert(second_launch.get() == window);
  DestroyWindow(window);

  // If first-instance startup fails, the sender reports failure rather than
  // silently succeeding or remaining blocked after the owner exits.
  auto failed_launch = std::async(std::launch::async, [=]() {
    return WaitForIncomingFileWindow(mutex, name, name);
  });
  assert(failed_launch.wait_for(std::chrono::milliseconds(200)) ==
         std::future_status::timeout);
  ReleaseMutex(mutex);
  assert(failed_launch.wait_for(std::chrono::seconds(5)) == std::future_status::ready);
  assert(failed_launch.get() == nullptr);
  CloseHandle(mutex);
  UnregisterClassW(name, window_class.hInstance);
}
