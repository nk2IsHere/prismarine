#include "flutter_window.h"

#include <windows.h>

#include <cstdio>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

// Whether the environment variable [name] is set.
static bool HasEnv(const char* name) {
  return GetEnvironmentVariableA(name, nullptr, 0) > 0;
}

// Appends [line] to the file of GPU_SMOKE_OUT.
static void SmokeLine(const char* line) {
  char out[MAX_PATH];
  const DWORD n = GetEnvironmentVariableA("GPU_SMOKE_OUT", out, MAX_PATH);
  FILE* f = nullptr;
  if (n == 0 || n >= MAX_PATH || fopen_s(&f, out, "a") != 0 || f == nullptr) {
    return;
  }
  fputs(line, f);
  fclose(f);
}

// The message that runs TryHdr once the first frame's callback has returned.
// The client wrapper's FlutterEngine clears its next-frame callback after
// running it, so a callback set from inside one is lost and the engine's
// next frame then calls an empty std::function, which aborts the app.
static constexpr UINT kTryHdrMessage = WM_APP + 1;

// With GPU_SMOKE_HDR set, asks the engine for HDR output and, a frame later,
// reports the swapchain's colour space. The calls are looked up, so the app
// also runs on engines without them.
static void TryHdr(flutter::FlutterViewController* controller) {
  flutter::FlutterEngine* engine = controller->engine();
  if (!HasEnv("GPU_SMOKE_HDR")) {
    return;
  }
  HMODULE dll = GetModuleHandleW(L"flutter_windows.dll");
  using SetHdr = bool (*)(FlutterDesktopViewRef, bool, float, float);
  using GetHdr = int (*)(FlutterDesktopViewRef);
  auto set_hdr = reinterpret_cast<SetHdr>(
      GetProcAddress(dll, "FlutterDesktopViewSetPrismarineHdr"));
  auto get_hdr = reinterpret_cast<GetHdr>(
      GetProcAddress(dll, "FlutterDesktopViewGetPrismarineHdr"));
  if (set_hdr == nullptr || get_hdr == nullptr) {
    SmokeLine("SMOKE hdr: not on this engine\n");
    return;
  }
  FlutterDesktopViewRef view = FlutterDesktopPluginRegistrarGetView(
      engine->GetRegistrarForPlugin("GpuSmokeHdr"));
  if (!set_hdr(view, true, 203.0f, 1000.0f)) {
    SmokeLine("SMOKE hdr: no Vulkan swapchain\n");
    return;
  }
  engine->SetNextFrameCallback([view, get_hdr]() {
    const int kind = get_hdr(view);
    SmokeLine(kind == 1   ? "SMOKE hdr: on, scRGB\n"
              : kind == 2 ? "SMOKE hdr: on, HDR10\n"
                          : "SMOKE hdr: off, no HDR colour space\n");
  });
  controller->ForceRedraw();
}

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
    PostMessage(GetHandle(), kTryHdrMessage, 0, 0);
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
  if (message == kTryHdrMessage) {
    if (flutter_controller_) {
      TryHdr(flutter_controller_.get());
    }
    return 0;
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
