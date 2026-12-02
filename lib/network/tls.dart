// TLS for the app's requests to upstreams: the certificates the machine
// itself trusts, beside the ones Dart bundles, and what a failed handshake
// was.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../kernel/claude_code/guard_process.dart' show runGuarded;
import '../platform/data_dir.dart';

/// What [error] was: Dart's own message says only that the handshake
/// failed, its reason in the OS error it carries ("CERTIFICATE_VERIFY_FAILED:
/// unable to get local issuer certificate", "UNSUPPORTED_PROTOCOL", …).
String handshakeFailure(HandshakeException error) {
  // The reason, one line, without BoringSSL's place in its source.
  final reason = error.osError?.message
      .replaceAll(RegExp(r'\([\w.]+\.cc:\d+\)'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return reason == null || reason.isEmpty ? error.message : reason;
}

/// The context the app's requests to upstreams are made in: the roots Dart
/// bundles (Mozilla's), and the machine's own beside them — a company's CA,
/// a proxy's, one Apple or Windows trusts and Mozilla does not. A browser
/// trusts those, and an upstream whose certificate chains to one answers
/// there; with the bundled roots alone it is refused, as if it had none
/// (#393).
Future<SecurityContext> upstreamSecurityContext() =>
    _context ??= _buildContext();

Future<SecurityContext>? _context;

Future<SecurityContext> _buildContext() async =>
    contextTrusting(await systemCertificatesPem());

/// Dart's bundled roots, and those [pem] holds.
@visibleForTesting
SecurityContext contextTrusting(String pem) {
  final context = SecurityContext(withTrustedRoots: true);
  for (final certificate in pemCertificates(pem)) {
    try {
      context.setTrustedCertificatesBytes(utf8.encode(certificate));
    } on TlsException {
      // Among the bundled ones already: it is trusted either way.
    }
  }
  return context;
}

/// The certificates the machine trusts, as PEM, one after another: its root
/// store's, and on macOS those the user added to a keychain of their own.
/// Empty where they cannot be read (the bundled roots still are).
Future<String> systemCertificatesPem() => _pem ??= _readSystemCertificates();

Future<String>? _pem;

Future<String> _readSystemCertificates() async {
  try {
    if (Platform.isMacOS) return await _macOsCertificates();
    if (Platform.isWindows) return await _windowsCertificatesCached();
    return await _linuxCertificates();
  } on Object catch (error) {
    debugPrint('System certificates not read: $error');
    return '';
  }
}

/// The Windows roots as last read, when they can still be taken as read.
///
/// Reading them is PowerShell's own startup (a second, on a machine busy
/// with an agent far longer), and every session wait on it before its first
/// request: the GUI at start, and the guard whenever it opens a session.
/// The store changes rarely — an installer adds a root, and the file's age
/// on those keys catches that — so it is kept beside the other state.
Future<String> _windowsCertificatesCached() async {
  final file = _certificateCache();
  final cached = _readCertificateCache(file);
  if (cached != null) return cached;
  final pem = await _windowsCertificates();
  if (pem.isNotEmpty) _writeCertificateCache(file, pem);
  return pem;
}

/// Where the roots read are kept; null where the app has no data folder
/// (tests) or the platform has its own store to ask cheaply.
File? _certificateCache() {
  try {
    return File(p.join(DataDirectory.current.path, 'state', 'roots.pem'));
  } on Object {
    return null;
  }
}

String? _readCertificateCache(File? file) {
  if (file == null || !file.existsSync()) return null;
  try {
    if (file.lengthSync() < 1024) return null;
    final cached = file.lastModifiedSync();
    // Read again after a day, whatever else says: a root installed since is
    // trusted from then on, and one slow start a day is nothing beside one
    // at every start.
    if (DateTime.now().difference(cached) > _rootsCacheFor) return null;
    // A root installed a moment ago: the hives are written through when one
    // is, and their stamps are a file's to read, unlike asking PowerShell
    // what the store holds.
    for (final hive in _hives()) {
      if (hive.lastModifiedSync().isAfter(cached)) return null;
    }
    return file.readAsStringSync();
  } on Object {
    return null;
  }
}

/// How long the roots read are taken as read.
const _rootsCacheFor = Duration(hours: 24);

/// The registry hives the root store lives in: the machine's and the
/// user's (a CA installed for one user goes in the second).
List<File> _hives() {
  final windows = Platform.environment['SystemRoot'] ?? r'C:\Windows';
  final profile = Platform.environment['USERPROFILE'];
  return [
    File(p.join(windows, 'System32', 'config', 'SOFTWARE')),
    if (profile != null) File(p.join(profile, 'NTUSER.DAT')),
  ].where((file) => file.existsSync()).toList();
}

void _writeCertificateCache(File? file, String pem) {
  if (file == null) return;
  try {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(pem, flush: true);
  } on Object {
    // The next run reads the store again: slower, still right.
  }
}

/// Apple's roots, those installed for every user, and the user's own
/// (where a proxy's or a company's CA goes).
Future<String> _macOsCertificates() async {
  final home = Platform.environment['HOME'];
  final keychains = [
    '/System/Library/Keychains/SystemRootCertificates.keychain',
    '/Library/Keychains/System.keychain',
    if (home != null) ...[
      p.join(home, 'Library/Keychains/login.keychain-db'),
      p.join(home, 'Library/Keychains/login.keychain'),
    ],
  ];
  final pem = StringBuffer();
  for (final keychain in keychains) {
    if (!File(keychain).existsSync()) continue;
    try {
      final result = await Process.run('/usr/bin/security', [
        'find-certificate',
        '-a',
        '-p',
        keychain,
      ]).timeout(const Duration(seconds: 5));
      if (result.exitCode == 0) pem.write(result.stdout);
    } on Object catch (error) {
      // Locked, or slow: the others' still are.
      debugPrint('$keychain not read: $error');
    }
  }
  return pem.toString();
}

/// The Windows certificate store's roots, the machine's and the user's:
/// what Chrome and Edge trust there, and Schannel.
Future<String> _windowsCertificates() async {
  // No progress: PowerShell's first run of a session prepares its modules
  // with a progress record on stderr.
  const script =
      r'$ErrorActionPreference = "Stop"; '
      r'$ProgressPreference = "SilentlyContinue"; '
      r'Get-ChildItem Cert:\LocalMachine\Root, Cert:\CurrentUser\Root | '
      r'ForEach-Object { "-----BEGIN CERTIFICATE-----"; '
      r'[Convert]::ToBase64String($_.RawData, "InsertLineBreaks"); '
      r'"-----END CERTIFICATE-----" }';
  final result = await runGuarded('powershell.exe', [
    '-NoProfile',
    '-NonInteractive',
    '-Command',
    script,
  ], timeout: const Duration(seconds: 10));
  return result.exitCode == 0 ? utf8.decode(result.stdout) : '';
}

/// The system's bundle on Linux (Debian's and Red Hat's places for it,
/// then the BSDs'), where the CAs a machine added of its own are; the one
/// `SSL_CERT_FILE` names first, as OpenSSL reads it.
Future<String> _linuxCertificates() async {
  for (final path in [
    ?Platform.environment['SSL_CERT_FILE'],
    '/etc/ssl/certs/ca-certificates.crt',
    '/etc/pki/tls/certs/ca-bundle.crt',
    '/etc/ssl/cert.pem',
  ]) {
    if (File(path).existsSync()) return readCertificateFile(path);
  }
  return '';
}

/// What the bundle at [path] says, whatever else is in it: PEM is ASCII,
/// and bytes that are not (a certificate appended as DER, by a gateway's
/// or a VPN's installer) are left out by [pemCertificates], not the whole
/// file with them (#1116).
@visibleForTesting
Future<String> readCertificateFile(String path) async =>
    latin1.decode(await File(path).readAsBytes());

/// The certificates [pem] holds, each a block of its own.
List<String> pemCertificates(String pem) => [
  for (final match in _pemCertificate.allMatches(pem)) match[0]!,
];

final _pemCertificate = RegExp(
  r'-----BEGIN CERTIFICATE-----[\s\S]*?-----END CERTIFICATE-----',
);

/// What Claude Code is given to trust the machine's certificates too
/// (`NODE_EXTRA_CA_CERTS`): Node bundles Mozilla's roots, as Dart does, and
/// a session on an upstream chaining to another root would be refused where
/// the app's own requests are not. None when the machine has no
/// certificates of its own, or the user set the variable themselves: their
/// file is the one to read then.
Future<Map<String, String>> nodeCertificatesEnvironment(
  Map<String, String> environment,
) async {
  if (environment['NODE_EXTRA_CA_CERTS'] case final set? when set.isNotEmpty) {
    return const {};
  }
  final path = await systemCertificatesFile();
  return path == null ? const {} : {'NODE_EXTRA_CA_CERTS': path};
}

/// Where the machine's certificates are kept for Node to read; null when it
/// has none. Written once, in the cache: made again as it is gone.
Future<String?> systemCertificatesFile() =>
    _certificatesFile ??= _writeCertificatesFile();

Future<String?>? _certificatesFile;

Future<String?> _writeCertificatesFile() async {
  final pem = await systemCertificatesPem();
  if (pem.isEmpty) return null;
  try {
    final directory = Directory(p.join(DataDirectory.current.cacheDir, 'tls'));
    final file = File(p.join(directory.path, 'system-ca.pem'));
    if (!file.existsSync() || await file.readAsString() != pem) {
      await directory.create(recursive: true);
      await writeFileAtomically(file, pem);
    }
    return file.path;
  } on Object catch (error) {
    debugPrint('System certificates not written: $error');
    return null;
  }
}
