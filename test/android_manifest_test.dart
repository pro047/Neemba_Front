import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _readXml(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');

// A configuration change missing from configChanges recreates the activity and
// the Flutter engine, which drops a live translation session without cleanup.
void main() {
  late int configChanges;

  setUpAll(() {
    final mainActivity = RegExp(r'<activity\s[^>]*>')
        .allMatches(_readXml('android/app/src/main/AndroidManifest.xml'))
        .map((match) => match.group(0)!)
        .singleWhere((tag) => tag.contains('android:name=".MainActivity"'));
    final name = RegExp(
      r'android:configChanges="@integer/(\w+)"',
    ).firstMatch(mainActivity)!.group(1)!;
    final value = RegExp('<integer name="$name">([^<]*)</integer>')
        .firstMatch(_readXml('android/app/src/main/res/values/integers.xml'))!
        .group(1)!;
    configChanges = int.parse(value.trim());
  });

  void expectHandled(int flag) => expect(configChanges & flag, flag);

  test('navigation mode change does not recreate the activity', () {
    expectHandled(0x80000000); // assetsPaths
  });

  test('bold text change does not recreate the activity', () {
    expectHandled(0x10000000); // fontWeightAdjustment
  });

  test('Samsung bold text change does not recreate the activity', () {
    expectHandled(0x01000000); // no public flag name
  });

  test('changes Flutter handles itself do not recreate the activity', () {
    const flags = {
      'fontScale': 0x40000000,
      'layoutDirection': 0x2000,
      'density': 0x1000,
      'smallestScreenSize': 0x0800,
      'screenSize': 0x0400,
      'uiMode': 0x0200,
      'screenLayout': 0x0100,
      'orientation': 0x0080,
      'keyboardHidden': 0x0020,
      'keyboard': 0x0010,
      'locale': 0x0004,
    };
    for (final MapEntry(key: name, value: flag) in flags.entries) {
      expect(configChanges & flag, flag, reason: name);
    }
  });
}
