#include "flutter_window.h"
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <winhttp.h>
#include "utils.h"

#include <optional>

#include "flutter/generated_plugin_registrant.h"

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
  flutter::MethodChannel<flutter::EncodableValue> desktop(
      flutter_controller_->engine()->messenger(), "gan/windows",
      &flutter::StandardMethodCodec::GetInstance());
  desktop.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "mediaProxy") {
      // Process-local only. Preserve explicit environment configuration.
      const auto& address = std::get<std::string>(*call.arguments());
      if (!GetEnvironmentVariableA("http_proxy", nullptr, 0) &&
          !GetEnvironmentVariableA("https_proxy", nullptr, 0)) {
        _putenv_s("http_proxy", address.c_str());
        if (!GetEnvironmentVariableA("no_proxy", nullptr, 0)) {
          _putenv_s("no_proxy", "localhost,127.0.0.1,::1");
        }
      }
      result->Success();
      return;
    }
    if (call.method_name() == "proxy") {
      WINHTTP_CURRENT_USER_IE_PROXY_CONFIG config{};
      std::string proxy;
      if (WinHttpGetIEProxyConfigForCurrentUser(&config)) {
        if (config.lpszProxy) proxy = Utf8FromUtf16(config.lpszProxy);
        GlobalFree(config.lpszProxy);
        GlobalFree(config.lpszProxyBypass);
        GlobalFree(config.lpszAutoConfigUrl);
      }
      result->Success(flutter::EncodableValue(proxy));
      return;
    }
    if (call.method_name() != "fullscreen") {
      result->NotImplemented();
      return;
    }
    HWND hwnd = GetHandle();
    const bool enable = std::get<bool>(*call.arguments());
    if (enable && !fullscreen_) {
      placement_.length = sizeof(placement_);
      GetWindowPlacement(hwnd, &placement_);
      style_ = GetWindowLongPtr(hwnd, GWL_STYLE);
      MONITORINFO monitor{};
      monitor.cbSize = sizeof(monitor);
      GetMonitorInfo(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &monitor);
      const RECT& area = monitor.rcMonitor;
      SetWindowLongPtr(hwnd, GWL_STYLE, style_ & ~WS_OVERLAPPEDWINDOW);
      SetWindowPos(hwnd, HWND_TOP, area.left, area.top, area.right - area.left,
                   area.bottom - area.top, SWP_FRAMECHANGED);
    } else if (!enable && fullscreen_) {
      SetWindowLongPtr(hwnd, GWL_STYLE, style_);
      SetWindowPlacement(hwnd, &placement_);
      SetWindowPos(hwnd, nullptr, 0, 0, 0, 0,
                   SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_FRAMECHANGED);
    }
    fullscreen_ = enable;
    result->Success();
  });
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

void FlutterWindow::OnDestroy() {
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

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
