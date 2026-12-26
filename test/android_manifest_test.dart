import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// A configuration change missing from configChanges recreates the activity and
// the Flutter engine, which drops a live translation session without cleanup.
void main() {
  late Set<String> configChanges;

  setUpAll(() {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync().replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
    final mainActivity = RegExp(r'<activity\s[^>]*>')
        .allMatches(manifest)
        .map((match) => match.group(0)!)
        .singleWhere((tag) => tag.contains('android:name=".MainActivity"'));
    configChanges = RegExp(
      r'android:configChanges="([^"]*)"',
    ).firstMatch(mainActivity)!.group(1)!.split('|').toSet();
  });

  test('navigation mode change does not recreate the activity', () {
    expect(configChanges, contains('assetsPaths'));
  });

  test('bold text change does not recreate the activity', () {
    expect(configChanges, contains('fontWeightAdjustment'));
  });
}
