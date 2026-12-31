#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>

#include <memory>

#include "win32_window.h"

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
  void SetupDesktopChannels();
  bool AddTrayIcon();
  void UpdateTrayIcon(const std::string& tooltip, bool has_viewer);
  void RemoveTrayIcon();
  void ShowTrayMenu();
  void RestoreAndFocus();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      tray_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      autostart_channel_;

  bool hide_on_close_ = false;
  bool tray_added_ = false;
  // Dart pidió el ícono, aunque ahora no haya dónde ponerlo.
  bool tray_wanted_ = false;
  bool tray_has_viewer_ = false;
  NOTIFYICONDATAW tray_data_{};
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
