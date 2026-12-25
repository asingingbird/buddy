#include "flutter_window.h"
#include <appmodel.h>
#include <dwrite.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <wrl/client.h>

#include <initializer_list>
#include <optional>
#include <string>
#include <thread>

#ifdef _DEBUG
#include "debug_start_delay.h"
#endif
#include "flutter/generated_plugin_registrant.h"
#include "utils.h"

namespace {

// Posted by the font-listing thread to answer on the window's thread.
constexpr UINT kFontsListed = WM_APP + 1;

// A finished listing and the call it answers (FlutterWindow::MessageHandler).
struct FontsListed {
  std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result;
  flutter::EncodableList families;
};

using Microsoft::WRL::ComPtr;

// The family's English name ("en-us"), else its first; empty if unreadable.
std::wstring FamilyName(IDWriteFontFamily *family) {
  ComPtr<IDWriteLocalizedStrings> names;
  if (FAILED(family->GetFamilyNames(&names))) return {};
  UINT32 index = 0;
  BOOL exists = FALSE;
  if (FAILED(names->FindLocaleName(L"en-us", &index, &exists)) || !exists) {
    index = 0;
  }
  UINT32 length = 0;
  if (FAILED(names->GetStringLength(index, &length))) return {};
  std::wstring name(length + 1, L'\0');
  if (FAILED(names->GetString(index, name.data(), length + 1))) return {};
  name.resize(length);
  return name;
}

// Whether |font| is one the engine can draw text with: an outline font
// (TrueType or CFF, alone or in a collection) that maps Unicode, not a
// symbol-encoded, Type 1, vector or bitmap one.
bool Drawable(IDWriteFont *font) {
  if (font->IsSymbolFont()) return false;
  ComPtr<IDWriteFontFace> face;
  if (FAILED(font->CreateFontFace(&face))) return false;
  switch (face->GetType()) {
    case DWRITE_FONT_FACE_TYPE_CFF:
    case DWRITE_FONT_FACE_TYPE_TRUETYPE:
    case DWRITE_FONT_FACE_TYPE_TRUETYPE_COLLECTION:
      return true;
    default:
      return false;
  }
}

// Whether |font| maps every one of |characters|.
bool HasAll(IDWriteFont *font, std::initializer_list<UINT32> characters) {
  for (const UINT32 character : characters) {
    BOOL has = FALSE;
    if (FAILED(font->HasCharacter(character, &has)) || !has) return false;
  }
  return true;
}

// buddy/system_fonts (lib/services/fonts/system_fonts.dart): the families of
// DirectWrite's system font collection, which the engine resolves names
// against, each Latin when its regular face has A, Z, a and z, and Chinese
// when it has 中, 文 and 的.
flutter::EncodableList ListFontFamilies() {
  flutter::EncodableList families;
  ComPtr<IDWriteFactory> factory;
  if (FAILED(DWriteCreateFactory(
          DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory),
          reinterpret_cast<IUnknown **>(factory.GetAddressOf())))) {
    return families;
  }
  // checkForUpdates: a font installed since the last listing is included
  // (Dart lists again when the picker opens, lib/services/fonts).
  ComPtr<IDWriteFontCollection> collection;
  if (FAILED(factory->GetSystemFontCollection(&collection, TRUE))) {
    return families;
  }
  const UINT32 count = collection->GetFontFamilyCount();
  for (UINT32 i = 0; i < count; ++i) {
    ComPtr<IDWriteFontFamily> family;
    if (FAILED(collection->GetFontFamily(i, &family))) continue;
    const std::wstring name = FamilyName(family.Get());
    if (name.empty()) continue;
    ComPtr<IDWriteFont> font;
    if (FAILED(family->GetFirstMatchingFont(
            DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
            DWRITE_FONT_STYLE_NORMAL, &font)) ||
        !Drawable(font.Get())) {
      continue;
    }
    const bool latin = HasAll(font.Get(), {0x41u, 0x5Au, 0x61u, 0x7Au});
    const bool chinese = HasAll(font.Get(), {0x4E2Du, 0x6587u, 0x7684u});
    families.emplace_back(flutter::EncodableMap{
        {flutter::EncodableValue("family"),
         flutter::EncodableValue(Utf8FromUtf16(name.c_str()))},
        {flutter::EncodableValue("hasLatin"), flutter::EncodableValue(latin)},
        {flutter::EncodableValue("hasChinese"),
         flutter::EncodableValue(chinese)},
    });
  }
  return families;
}

// The package family name Buddy runs as (asingingbird.Buddy_<publisher id>) when
// it runs as its MSIX package, the Microsoft Store build; empty when it runs
// unpackaged, where GetCurrentPackageFamilyName answers
// APPMODEL_ERROR_NO_PACKAGE.
std::wstring PackageFamilyName() {
  UINT32 length = 0;
  if (GetCurrentPackageFamilyName(&length, nullptr) !=
          ERROR_INSUFFICIENT_BUFFER ||
      length == 0) {
    return {};
  }
  std::wstring name(length, L'\0');
  if (GetCurrentPackageFamilyName(&length, name.data()) != ERROR_SUCCESS) {
    return {};
  }
  // The length counts the terminating null.
  name.resize(length > 0 ? length - 1 : 0);
  return name;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject &project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

#ifdef _DEBUG
  SleepForDebugStartDelay();  // BUDDY_START_DELAY_MS: before Dart is started
#endif
  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  incoming_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "incoming_file",
          &flutter::StandardMethodCodec::GetInstance());
  incoming_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "getPendingFiles") {
          result->NotImplemented();
          return;
        }
        auto pending = incoming_inbox_.Drain();
        flutter::EncodableList paths;
        paths.reserve(pending.size());
        for (auto &path : pending) {
          paths.emplace_back(std::move(path));
        }
        result->Success(flutter::EncodableValue(std::move(paths)));
      });

  // Dart asks this before its quit question shows or comes back (REG-217):
  // closing a minimized Buddy from the taskbar leaves it minimized. As for a
  // second launch (main.cpp), restore the window and bring it forward.
  lifecycle_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "app/lifecycle",
          &flutter::StandardMethodCodec::GetInstance());
  lifecycle_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "raise") {
          result->NotImplemented();
          return;
        }
        HWND window = GetHandle();
        if (IsIconic(window)) {
          ShowWindow(window, SW_RESTORE);
        }
        SetForegroundWindow(window);
        result->Success();
      });

  fonts_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "buddy/system_fonts",
          &flutter::StandardMethodCodec::GetInstance());
  fonts_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue> &call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "families") {
          result->NotImplemented();
          return;
        }
        HWND window = GetHandle();
        std::thread([window, result = std::move(result)]() mutable {
          auto *listed = new FontsListed{std::move(result), ListFontFamilies()};
          if (!PostMessage(window, kFontsListed, 0,
                           reinterpret_cast<LPARAM>(listed))) {
            delete listed;  // The window is gone; so is the call.
          }
        }).detach();
      });

  // buddy/windows_package (lib/app/data_folder.dart): the package family
  // name when Buddy runs as its MSIX package, else null. Windows keeps the
  // files a packaged app creates under %APPDATA% in the package's own copy,
  // which Explorer doesn't show at the normal path, so the start-up recovery
  // screen shows and opens that copy (owner, 2026-11-30, PLAT-44.2 A).
  package_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "buddy/windows_package",
          &flutter::StandardMethodCodec::GetInstance());
  package_channel_->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue> &call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() != "familyName") {
          result->NotImplemented();
          return;
        }
        const std::wstring family = PackageFamilyName();
        if (family.empty()) {
          result->Success();
        } else {
          result->Success(
              flutter::EncodableValue(Utf8FromUtf16(family.c_str())));
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() { this->Show(); });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  incoming_channel_ = nullptr;
  lifecycle_channel_ = nullptr;
  fonts_channel_ = nullptr;
  package_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kFontsListed) {
    std::unique_ptr<FontsListed> listed(reinterpret_cast<FontsListed *>(lparam));
    listed->result->Success(
        flutter::EncodableValue(std::move(listed->families)));
    return 0;
  }
  // Enqueue before plugins see the message, including while the engine starts.
  if (message == WM_COPYDATA) {
    const auto *payload = reinterpret_cast<const COPYDATASTRUCT *>(lparam);
    if (payload != nullptr && payload->dwData == 1 && payload->cbData > 0 &&
        payload->lpData != nullptr) {
      const bool notify = incoming_inbox_.Enqueue(std::string(
          static_cast<const char *>(payload->lpData), payload->cbData - 1));
      if (notify && incoming_channel_) {
        incoming_channel_->InvokeMethod("pendingFilesAvailable", nullptr);
      }
      return TRUE;
    }
    return FALSE;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
  case WM_FONTCHANGE:
    flutter_controller_->engine()->ReloadSystemFonts();
    break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
