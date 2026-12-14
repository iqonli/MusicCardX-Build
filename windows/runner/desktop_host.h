#pragma once
#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>
#include <memory>
#include <string>
#include <vector>

class DesktopHost final {
 public:
  using Value = flutter::EncodableValue;
  DesktopHost(HWND owner, HWND view, flutter::BinaryMessenger* messenger);
  ~DesktopHost();
  DesktopHost(const DesktopHost&) = delete;
  DesktopHost& operator=(const DesktopHost&) = delete;
  bool Message(UINT message, WPARAM wparam, LPARAM lparam);
  static bool WantsImpeller(const std::vector<std::string>& args);
 private:
  struct Impl;
  std::unique_ptr<Impl> impl_;
};
