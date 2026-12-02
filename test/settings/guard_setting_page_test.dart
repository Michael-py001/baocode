import 'dart:io';

import 'package:baocode/kernel/claude_code/guard_setting.dart';
import 'package:baocode/l10n/app_localizations.dart';
import 'package:baocode/l10n/l10n.dart' show englishLocalizations;
import 'package:baocode/settings/pages/general_page.dart';
import 'package:baocode/settings/user_settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Settings → General: the resident guard toggle, on by default, written to
/// settings.json only when turned off. Pumps the page alone (no app startup)
/// so the check stays local to the setting.
void main() {
  late Directory dir;
  late UserSettings settings;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('baocode-guard-setting-');
    settings = UserSettings(p.join(dir.path, 'settings.json'));
    await settings.load();
  });

  tearDown(() async {
    settings.dispose();
    // A watcher may still hold a file open for a moment on Windows.
    for (var i = 0; i < 20; i++) {
      try {
        await dir.delete(recursive: true);
        return;
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  });

  Future<void> settle(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 100; i++) {
      if (done()) {
        await tester.pump();
        return;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    fail('timed out');
  }

  testWidgets('the resident guard is on by default and toggles in '
      'settings.json', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: const [AppLocalizations.delegate],
        home: Scaffold(body: GeneralSettingsPage(settings: settings)),
      ),
    );
    await tester.pumpAndSettle();

    final label = find.text(englishLocalizations.generalSettingsGuard);
    expect(label, findsOneWidget);
    expect(GuardSetting.enabled(settings[GuardSetting.settingKey]), isTrue);

    await tester.ensureVisible(label);
    await tester.pumpAndSettle();
    await tester.tap(label);
    await settle(tester, () => settings[GuardSetting.settingKey] == false);
    expect(GuardSetting.enabled(settings[GuardSetting.settingKey]), isFalse);
    expect(
      File(settings.path).readAsStringSync(),
      contains('"guard.enabled": false'),
    );

    await tester.tap(find.text(englishLocalizations.generalSettingsGuard));
    await settle(
      tester,
      () => !settings.values.containsKey(GuardSetting.settingKey),
    );
    expect(GuardSetting.enabled(settings[GuardSetting.settingKey]), isTrue);
  });
}
