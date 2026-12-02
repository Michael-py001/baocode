// The resident guard: owns the built-in agent's sessions so a GUI crash
// cannot take them down, and listens on a local socket for the app to attach
// again. Started detached by the Windows runner (SEH-guarded bootstrap), or
// by the app on other platforms.
//
//   bao_guard --data <dir> [--grace <seconds>]
//
import 'dart:io';

import 'package:bao_remote/src/guard/guard_daemon.dart';
import 'package:bao_remote/src/platform/app_paths.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> arguments) async {
  String? option(String name) {
    final at = arguments.indexOf(name);
    return at >= 0 && at + 1 < arguments.length ? arguments[at + 1] : null;
  }

  final dataDir =
      option('--data') ??
      Platform.environment['BAOCODE_DATA_DIR'] ??
      AppPaths.dataDir(Platform.environment);
  final seconds = int.tryParse(option('--grace') ?? '');
  final log = await _Logger.open(p.join(dataDir, 'logs', 'guard.log'))
    ..write('started pid $pid, data $dataDir');
  final guard = GuardDaemon(
    dataDir: dataDir,
    grace: seconds == null
        ? const Duration(hours: 3)
        : Duration(seconds: seconds),
    log: log.write,
  );
  // Shell started by the runner without a window: its stderr is dropped, so
  // why the guard stopped is only ever in the file.
  await guard.run();
  log.write('ended');
  exit(0);
}

/// The guard's own log: every line goes to the file and to stderr, so a
/// guard that died can be asked after the fact why.
class _Logger {
  _Logger(this._file);

  final File _file;

  /// Opens the log beside the app's other logs; a folder that cannot be made
  /// or written leaves the guard running with stderr alone.
  static Future<_Logger> open(String path) async {
    final file = File(path);
    try {
      await file.parent.create(recursive: true);
    } on FileSystemException {
      // No file: stderr only.
    }
    return _Logger(file);
  }

  void write(String message) {
    final line = '${DateTime.now().toIso8601String()} $message\n';
    stderr.write('baocode-guard: $message\n');
    try {
      _file.writeAsStringSync(line, mode: FileMode.append, flush: true);
    } on FileSystemException {
      // Keep serving even when the log cannot be written.
    }
  }
}
