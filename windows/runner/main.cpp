#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"
#include "desktop_host.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  // Resolve resources beside the binary, not the shell's working directory.
  wchar_t module[32768]{};
  const auto n = GetModuleFileNameW(nullptr, module, 32768);
  if (n == 0 || n >= 32768) return EXIT_FAILURE;
  std::wstring data(module, n);
  data = data.substr(0, data.find_last_of(L'\\')) + L"\\data";
  flutter::DartProject project(data);

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_impeller_switch(DesktopHost::WantsImpeller(command_line_arguments)
      ? flutter::ImpellerSwitch::Enabled : flutter::ImpellerSwitch::Disabled);
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 800);
  if (!window.Create(L"MusicCardX", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
