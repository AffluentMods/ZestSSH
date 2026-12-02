#include "utils.h"

#include <flutter_windows.h>
#include <io.h>
#include <stdio.h>
#include <windows.h>

#include <iostream>

void CreateAndAttachConsole() {
  if (::AllocConsole()) {
    FILE *unused;
    if (freopen_s(&unused, "CONOUT$", "w", stdout)) {
      _dup2(_fileno(stdout), 1);
    }
    if (freopen_s(&unused, "CONOUT$", "w", stderr)) {
      _dup2(_fileno(stdout), 2);
    }
    std::ios::sync_with_stdio();
    FlutterDesktopResyncOutputStreams();
  }
}

std::vector<std::string> GetCommandLineArguments() {
  // Convert the UTF-16 command line arguments to UTF-8 for the Engine to use.
  int argc;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (argv == nullptr) {
    return std::vector<std::string>();
  }

  std::vector<std::string> command_line_arguments;

  // Skip the first argument as it's the binary name.
  for (int i = 1; i < argc; i++) {
    command_line_arguments.push_back(Utf8FromUtf16(argv[i]));
  }

  ::LocalFree(argv);

  return command_line_arguments;
}

// The longest text converted, in UTF-16 code units: Windows allows no longer
// a command line, and a handed-over link is far shorter
// (single_instance::kMaxLinkChars).
constexpr size_t kMaxUtf16Units = 32768;

std::string Utf8FromUtf16(const wchar_t* utf16_string) {
  if (utf16_string == nullptr) {
    return std::string();
  }
  // Never read past the bound, whatever the text.
  const size_t input_length = ::wcsnlen(utf16_string, kMaxUtf16Units + 1);
  if (input_length == 0 || input_length > kMaxUtf16Units) {
    return std::string();
  }
  // The length in UTF-8: 0 where the text is not valid UTF-16 (a surrogate
  // without its pair, WC_ERR_INVALID_CHARS). Kept signed and checked before
  // anything is sized by it: the 0 less one, unsigned, asked for 4 GB.
  const int target_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      static_cast<int>(input_length), nullptr, 0, nullptr, nullptr);
  if (target_length <= 0) {
    return std::string();
  }
  std::string utf8_string(static_cast<size_t>(target_length), '\0');
  const int converted_length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, utf16_string,
      static_cast<int>(input_length), utf8_string.data(), target_length,
      nullptr, nullptr);
  if (converted_length != target_length) {
    return std::string();
  }
  return utf8_string;
}
