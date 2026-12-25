#ifndef DESKTOP_DROP_DROP_PATH_H_
#define DESKTOP_DROP_DROP_PATH_H_

#include <string>

namespace desktop_drop {

// DragQueryFileW counts wchar_t characters, never bytes. Query the required
// size first, reserve its terminator, then retain only the returned characters.
template <typename Query>
std::wstring ReadDropPath(Query query) {
  const auto length = query(nullptr, 0);
  std::wstring path(static_cast<size_t>(length) + 1, L'\0');
  const auto copied = query(path.data(), length + 1);
  path.resize(copied);
  return path;
}

}  // namespace desktop_drop

#endif  // DESKTOP_DROP_DROP_PATH_H_
