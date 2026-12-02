#ifndef RUNNER_GUARD_LAUNCH_H_
#define RUNNER_GUARD_LAUNCH_H_

// Starts the resident guard (baocode-guard.exe, beside this executable) for
// the built-in agent's sessions. Kept out of main.cpp because Flutter asks
// for it too: when the app cannot reach the guard it started with, it starts
// one this way (see lib/kernel/claude_code/guard_client.dart).
//
// Going through the SEH shim matters: an injected endpoint agent hooks
// CreateProcessW and can throw a C++ exception from it, which would
// otherwise unwind into this frame and abort the app (see issue #1).
namespace guard_launch {

// 0 when a guard process was created; otherwise what spawn_seh said (Win32's
// error, or ERROR_ACCESS_DENIED for the hook's exception). A guard already
// running is not noticed here: the new one finds the address taken and
// exits. Honours the Settings → General switch
// (HKCU\Software\BaoCode[Pro], GuardEnabled).
unsigned long Start();

}  // namespace guard_launch

#endif  // RUNNER_GUARD_LAUNCH_H_
