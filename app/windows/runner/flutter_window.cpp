#include "flutter_window.h"

#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayIconMessage = WM_APP + 1;
constexpr UINT kShowExistingMessage = WM_APP + 2;
constexpr UINT kQuitMessage = WM_APP + 3;
constexpr UINT kTrayIconId = 1;
constexpr UINT kMenuOpenId = 1;
constexpr UINT kMenuDisconnectId = 2;
constexpr UINT kMenuQuitId = 3;
constexpr const wchar_t kRunKeyPath[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr const wchar_t kRunValueName[] = L"Remoto";

bool IsWindowsAutostartEnabled() {
  DWORD type = 0;
  DWORD size = 0;
  LSTATUS status = RegGetValueW(HKEY_CURRENT_USER, kRunKeyPath, kRunValueName,
                                RRF_RT_REG_SZ, &type, nullptr, &size);
  return status == ERROR_SUCCESS && size > sizeof(wchar_t);
}

bool SetWindowsAutostartEnabled(bool enabled) {
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kRunKeyPath, 0, nullptr, 0,
                      KEY_SET_VALUE, nullptr, &key, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  bool ok = false;
  if (!enabled) {
    LSTATUS st = RegDeleteValueW(key, kRunValueName);
    ok = (st == ERROR_SUCCESS || st == ERROR_FILE_NOT_FOUND);
  } else {
    wchar_t exe_path[MAX_PATH]{};
    DWORD len = GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
    if (len > 0 && len < MAX_PATH) {
      std::wstring value = L"\"" + std::wstring(exe_path, len) + L"\"";
      DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
      ok = RegSetValueExW(key, kRunValueName, 0, REG_SZ,
                          reinterpret_cast<const BYTE*>(value.c_str()),
                          bytes) == ERROR_SUCCESS;
    }
  }
  RegCloseKey(key);
  return ok;
}

std::wstring Utf8ToWide(const std::string& text) {
  if (text.empty()) return std::wstring();
  int len = MultiByteToWideChar(CP_UTF8, 0, text.c_str(),
                                static_cast<int>(text.size()), nullptr, 0);
  if (len <= 0) return std::wstring();
  std::wstring wide(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                      wide.data(), len);
  return wide;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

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
  SetupDesktopChannels();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupDesktopChannels() {
  auto* messenger = flutter_controller_->engine()->messenger();
  const auto& codec = flutter::StandardMethodCodec::GetInstance();

  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "cl.remoto/window", &codec);
  window_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        const auto& method = call.method_name();
        if (method == "setHideOnClose") {
          if (const auto* val = std::get_if<bool>(call.arguments())) {
            hide_on_close_ = *val;
          }
          result->Success();
        } else if (method == "show") {
          RestoreAndFocus();
          result->Success();
        } else if (method == "quit") {
          // Fuera de esta llamada: destruir la ventana destruye también el
          // motor que todavía espera la respuesta.
          hide_on_close_ = false;
          result->Success();
          PostMessageW(GetHandle(), kQuitMessage, 0, 0);
        } else {
          result->NotImplemented();
        }
      });

  tray_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "cl.remoto/tray", &codec);
  tray_channel_->SetMethodCallHandler(
      [this](const auto& call, auto result) {
        const auto& method = call.method_name();
        if (method == "init") {
          result->Success(flutter::EncodableValue(AddTrayIcon()));
        } else if (method == "update") {
          std::string tooltip = "Remoto";
          bool has_viewer = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto tip_it = map->find(flutter::EncodableValue("tooltip"));
            if (tip_it != map->end()) {
              if (const auto* s = std::get_if<std::string>(&tip_it->second)) {
                tooltip = *s;
              }
            }
            auto viewer_it = map->find(flutter::EncodableValue("hasViewer"));
            if (viewer_it != map->end()) {
              if (const auto* b = std::get_if<bool>(&viewer_it->second)) {
                has_viewer = *b;
              }
            }
          }
          UpdateTrayIcon(tooltip, has_viewer);
          result->Success();
        } else if (method == "dispose") {
          RemoveTrayIcon();
          result->Success();
        } else {
          result->NotImplemented();
        }
      });

  autostart_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "cl.remoto/autostart", &codec);
  autostart_channel_->SetMethodCallHandler(
      [](const auto& call, auto result) {
        const auto& method = call.method_name();
        if (method == "isEnabled") {
          result->Success(
              flutter::EncodableValue(IsWindowsAutostartEnabled()));
        } else if (method == "setEnabled") {
          bool enabled = false;
          if (const auto* val = std::get_if<bool>(call.arguments())) {
            enabled = *val;
          }
          if (SetWindowsAutostartEnabled(enabled)) {
            result->Success();
          } else {
            result->Error("autostart",
                          "No se pudo actualizar el arranque automático.");
          }
        } else {
          result->NotImplemented();
        }
      });
}

bool FlutterWindow::AddTrayIcon() {
  if (tray_added_) return true;
  tray_wanted_ = true;
  ZeroMemory(&tray_data_, sizeof(tray_data_));
  tray_data_.cbSize = sizeof(NOTIFYICONDATAW);
  tray_data_.hWnd = GetHandle();
  tray_data_.uID = kTrayIconId;
  tray_data_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray_data_.uCallbackMessage = kTrayIconMessage;
  tray_data_.hIcon =
      LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcsncpy_s(tray_data_.szTip, L"Remoto", _TRUNCATE);
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &tray_data_) == TRUE;
  return tray_added_;
}

void FlutterWindow::UpdateTrayIcon(const std::string& tooltip,
                                   bool has_viewer) {
  tray_has_viewer_ = has_viewer;
  if (!tray_added_) return;
  std::wstring wide = Utf8ToWide(tooltip);
  if (wide.empty()) wide = L"Remoto";
  wcsncpy_s(tray_data_.szTip, wide.c_str(), _TRUNCATE);
  tray_data_.uFlags = NIF_TIP;
  Shell_NotifyIconW(NIM_MODIFY, &tray_data_);
}

void FlutterWindow::RemoveTrayIcon() {
  tray_wanted_ = false;
  if (!tray_added_) return;
  Shell_NotifyIconW(NIM_DELETE, &tray_data_);
  tray_added_ = false;
}

void FlutterWindow::RestoreAndFocus() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  ShowWindow(hwnd, SW_SHOW);
  ShowWindow(hwnd, SW_RESTORE);
  SetForegroundWindow(hwnd);
}

void FlutterWindow::ShowTrayMenu() {
  HWND hwnd = GetHandle();
  if (!hwnd) return;
  HMENU menu = CreatePopupMenu();
  if (!menu) return;

  AppendMenuW(menu, MF_STRING, kMenuOpenId, L"Abrir Remoto");
  if (tray_has_viewer_) {
    AppendMenuW(menu, MF_STRING, kMenuDisconnectId, L"Desconectar");
  }
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuitId, L"Salir");

  POINT pt{};
  GetCursorPos(&pt);
  SetForegroundWindow(hwnd);
  UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, pt.x, pt.y,
                            0, hwnd, nullptr);
  DestroyMenu(menu);

  if (cmd == kMenuOpenId) {
    RestoreAndFocus();
    if (tray_channel_) tray_channel_->InvokeMethod("open", nullptr);
  } else if (cmd == kMenuDisconnectId) {
    if (tray_channel_) tray_channel_->InvokeMethod("disconnect", nullptr);
  } else if (cmd == kMenuQuitId) {
    if (tray_channel_) {
      tray_channel_->InvokeMethod("quit", nullptr);
    } else {
      hide_on_close_ = false;
      RemoveTrayIcon();
      DestroyWindow(hwnd);
    }
  }
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  window_channel_.reset();
  tray_channel_.reset();
  autostart_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  // El Explorador se reinició, o recién partió: sus íconos anteriores ya no
  // existen y hay que volver a ponerlos.
  static const UINT taskbar_created = RegisterWindowMessageW(L"TaskbarCreated");
  if (message == taskbar_created && taskbar_created != 0) {
    if (tray_wanted_) {
      tray_added_ = false;
      const bool added = AddTrayIcon();
      if (tray_channel_) {
        tray_channel_->InvokeMethod(
            "available", std::make_unique<flutter::EncodableValue>(added));
      }
    }
    return 0;
  }

  switch (message) {
    case WM_CLOSE:
      if (hide_on_close_) {
        ShowWindow(hwnd, SW_HIDE);
        return 0;
      }
      break;
    case kQuitMessage:
      DestroyWindow(hwnd);
      return 0;
    case kShowExistingMessage:
      RestoreAndFocus();
      return 0;
    case kTrayIconMessage:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        RestoreAndFocus();
        if (tray_channel_) tray_channel_->InvokeMethod("open", nullptr);
        return 0;
      }
      if (lparam == WM_RBUTTONUP) {
        ShowTrayMenu();
        return 0;
      }
      break;
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
