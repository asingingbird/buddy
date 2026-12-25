#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>

#include <memory>

#include "win32_window.h"
#include "../../lib/core/incoming_file_inbox.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> incoming_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> lifecycle_channel_;
  // buddy/system_fonts: lists on a worker thread, answers on this one.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> fonts_channel_;
  // buddy/windows_package: the MSIX package family name, or null unpackaged.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> package_channel_;
  IncomingFileInbox incoming_inbox_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
