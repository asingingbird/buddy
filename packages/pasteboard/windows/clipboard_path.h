#ifndef PASTEBOARD_CLIPBOARD_PATH_H_
#define PASTEBOARD_CLIPBOARD_PATH_H_

#include <string>

namespace pasteboard {

// DragQueryFileW counts wchar_t characters, never bytes. Query the required
// size first, reserve its terminator, then retain only the returned characters.
// (Buddy: the upstream code read each copied path into a MAX_PATH buffer while
// passing a byte count, so a path of 260 to 519 characters overran it.)
template <typename Query>
std::wstring ReadClipboardPath(Query query) {
  const auto length = query(nullptr, 0);
  std::wstring path(static_cast<size_t>(length) + 1, L'\0');
  const auto copied = query(path.data(), length + 1);
  path.resize(copied);
  return path;
}

}  // namespace pasteboard

#endif  // PASTEBOARD_CLIPBOARD_PATH_H_
