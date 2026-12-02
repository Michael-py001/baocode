// Attaches the GUI to the resident guard. Kept out of main.dart so an
// upstream sync only has to merge a one-line call there.
import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart' show kIsWeb;

import '../../platform/data_dir.dart' show DataDirectory;
import 'guard_client.dart' show GuardConnection;

/// Connect to the guard that owns the built-in agent's sessions. On Windows
/// the guard is started by the SEH-guarded native bootstrap in main.cpp; here
/// we only attach. When [enabled] is false we do not configure the client at
/// all: every guard call site then falls back to plain dart:io.
/// [GuardClient.connect] handles retry on its own.
void attachGuard(bool enabled) {
  if (kIsWeb || !enabled) return;
  GuardConnection.configure(DataDirectory.current.path);
  unawaited(GuardConnection.instance?.connect());
}
