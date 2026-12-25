#include "../../../lib/core/incoming_file_inbox.h"

#include <cassert>

int main() {
  IncomingFileInbox inbox;
  // Three independent launches before Dart readiness must not replace one path.
  assert(!inbox.Enqueue("/tmp/first.bbk"));
  assert(!inbox.Enqueue("/tmp/second.bs"));
  assert(!inbox.Enqueue("/tmp/third.bs"));
  auto initial = inbox.Drain();
  assert((initial == std::vector<std::string>{"/tmp/first.bbk",
                                            "/tmp/second.bs",
                                            "/tmp/third.bs"}));
  assert(inbox.Drain().empty());
  // Notifications may coalesce while Dart is busy; the files themselves cannot.
  assert(inbox.Enqueue("/tmp/fourth.bbk"));
  assert(inbox.Enqueue("/tmp/fifth.bbk"));
  auto warm = inbox.Drain();
  assert((warm == std::vector<std::string>{"/tmp/fourth.bbk", "/tmp/fifth.bbk"}));
  assert(inbox.Drain().empty());
}
