#ifndef RUNNER_DEBUG_START_DELAY_H_
#define RUNNER_DEBUG_START_DELAY_H_

// Debug builds only: the whole of this file is inside the #ifdef, and so is
// every use of it, so a Release runner contains none of it.
#ifdef _DEBUG

#include <windows.h>

#include <cstdlib>

// Sleeps for the number of milliseconds in the environment variable
// BUDDY_START_DELAY_MS (nothing when it is unset, empty or not a number).
// Used before the window is created and again before Dart starts, so that a
// second launch's files arrive while the first Buddy is not ready (the device
// check "files opened before Buddy is ready").
inline void SleepForDebugStartDelay() {
  wchar_t text[16] = {};
  const DWORD length = GetEnvironmentVariableW(L"BUDDY_START_DELAY_MS", text,
                                               ARRAYSIZE(text));
  if (length == 0 || length >= ARRAYSIZE(text)) return;
  const long milliseconds = wcstol(text, nullptr, 10);
  if (milliseconds > 0) Sleep(static_cast<DWORD>(milliseconds));
}

#endif  // _DEBUG

#endif  // RUNNER_DEBUG_START_DELAY_H_
