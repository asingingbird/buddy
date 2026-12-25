#ifndef BUDDY_INCOMING_FILE_INBOX_H_
#define BUDDY_INCOMING_FILE_INBOX_H_

#include <string>
#include <utility>
#include <vector>

// Linux and Windows retain every path until Dart explicitly drains the inbox.
// Notifications carry no paths, so Flutter's one-message buffer cannot lose one.
class IncomingFileInbox {
 public:
  bool Enqueue(std::string path) {
    pending_.push_back(std::move(path));
    return ready_;
  }

  std::vector<std::string> Drain() {
    ready_ = true;
    std::vector<std::string> paths;
    paths.swap(pending_);
    return paths;
  }

 private:
  bool ready_ = false;
  std::vector<std::string> pending_;
};

#endif  // BUDDY_INCOMING_FILE_INBOX_H_
