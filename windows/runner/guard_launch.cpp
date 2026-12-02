#include "guard_launch.h"

#include <windows.h>

#include <cstdio>
#include <string>
#include <vector>

#include "../spawn_shim/spawn_shim.h"
#include "log_folder.h"

namespace guard_launch {
namespace {

#ifdef BAOCODE_PRO
constexpr wchar_t kSettingsKey[] = L"Software\\BaoCodePro";
#else
constexpr wchar_t kSettingsKey[] = L"Software\\BaoCode";
#endif
constexpr wchar_t kGuardEnabledValue[] = L"GuardEnabled";

// What the attempt did, written to the event log: a guard that did not come
// up left nothing behind before this.
void Note(const char* what, unsigned long result) {
  char line[256] = {};
  sprintf_s(line, "%s (spawn result %lu)", what, result);
  log_folder::AppendEvent("guard", line);
}

}  // namespace

unsigned long Start() {
  // The user can turn the guard off in Settings → General. That setting is
  // mirrored here as HKCU\<kSettingsKey>\GuardEnabled (the write side is
  // AppWindows::HandleMethodCall's "setGuardEnabled" in app_windows.cpp).
  // Missing means on, so existing installs keep the guard.
  DWORD enabled = 1;
  DWORD enabled_size = sizeof(enabled);
  if (::RegGetValueW(HKEY_CURRENT_USER, kSettingsKey, kGuardEnabledValue,
                     RRF_RT_REG_DWORD, nullptr, &enabled,
                     &enabled_size) == ERROR_SUCCESS &&
      enabled == 0) {
    return ERROR_SERVICE_DISABLED;
  }
  wchar_t executable[MAX_PATH] = {};
  const DWORD length = ::GetModuleFileNameW(nullptr, executable, MAX_PATH);
  if (length == 0 || length >= MAX_PATH) return ERROR_FILE_NOT_FOUND;
  std::wstring path = executable;
  path = path.substr(0, path.find_last_of(L'\\') + 1) + L"baocode-guard.exe";
  if (::GetFileAttributesW(path.c_str()) == INVALID_FILE_ATTRIBUTES) {
    Note("baocode-guard.exe is not beside the app", ERROR_FILE_NOT_FOUND);
    return ERROR_FILE_NOT_FOUND;
  }

  std::wstring command = L"\"" + path + L"\"";
  std::vector<wchar_t> mutable_command(command.begin(), command.end());
  mutable_command.push_back(L'\0');
  STARTUPINFOW info = {};
  info.cb = sizeof(info);
  PROCESS_INFORMATION process = {};
  // CREATE_NO_WINDOW, not DETACHED_PROCESS: a detached Dart process has no
  // valid std handles and exits 255 on its first stderr write. This way the
  // child gets normal handles, no console flash, and still outlives the app
  // (Windows does not kill children when their parent exits). The shim
  // catches a hook exception instead of letting it abort this process.
  const DWORD result =
      spawn_seh(nullptr, mutable_command.data(), nullptr, nullptr, FALSE,
                CREATE_NO_WINDOW, nullptr, nullptr, &info, sizeof(info),
                nullptr, &process);
  if (process.hProcess != nullptr) ::CloseHandle(process.hProcess);
  if (process.hThread != nullptr) ::CloseHandle(process.hThread);
  if (result != 0) {
    Note("could not start the guard", result);
  }
  return result;
}

}  // namespace guard_launch
