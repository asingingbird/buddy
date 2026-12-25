#include "../clipboard_path.h"

#include <algorithm>
#include <cassert>
#include <iostream>

int main() {
  for (const size_t length : {0, 42, 259, 260, 519, 520, 32760}) {
    std::wstring expected(length, L'中');
    unsigned int calls = 0;
    const auto path = pasteboard::ReadClipboardPath(
        [&](wchar_t* buffer, unsigned int capacity) -> unsigned int {
          ++calls;
          if (buffer == nullptr) {
            assert(capacity == 0);
            return static_cast<unsigned int>(expected.size());
          }
          assert(capacity == expected.size() + 1);
          std::copy(expected.begin(), expected.end(), buffer);
          buffer[expected.size()] = L'\0';
          return static_cast<unsigned int>(expected.size());
        });
    assert(calls == 2);
    assert(path == expected);
  }
  std::cout << "All copied paths retained without a fixed-size buffer\n";
}
