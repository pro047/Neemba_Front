import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mvp/app_update.dart';
import 'package:mvp/app_update_prompt.dart';
import 'package:mvp/provider/mic_result_provider.dart';
import 'package:mvp/provider/result_provider.dart';
import 'package:mvp/provider/screen_awake_provider.dart';
import 'package:mvp/type.dart';

final ReleaseInfo _release = ReleaseInfo(
  tag: 'v1.2.0',
  version: '1.2.0',
  apkName: 'neemba-v1.2.0.apk',
  apkUrl: Uri.parse('https://example.com/neemba-v1.2.0.apk'),
  apkSize: 3,
);

/// Every call is held by the test: check() and download() return futures the
/// test completes, so no real HTTP, file or Timer is touched.
class _FakeService implements AppUpdateService {
  final List<Completer<ReleaseInfo?>> checks = <Completer<ReleaseInfo?>>[];
  final List<ReleaseInfo> downloadReleases = <ReleaseInfo>[];
  Completer<DownloadOutcome>? downloadCompleter;
  void Function(int received, int? total)? onProgress;
  DownloadCancel? lastCancel;
  final List<String> installPaths = <String>[];
  final List<InstallOutcome> installResults = <InstallOutcome>[];
  int openSettingsCalls = 0;

  @override
  Future<ReleaseInfo?> check() {
    final c = Completer<ReleaseInfo?>();
    checks.add(c);
    return c.future;
  }

  @override
  Future<DownloadOutcome> download(
    ReleaseInfo release, {
    required void Function(int received, int? total) onProgress,
    required DownloadCancel cancel,
  }) {
    downloadReleases.add(release);
    this.onProgress = onProgress;
    lastCancel = cancel;
    final c = Completer<DownloadOutcome>();
    downloadCompleter = c;
    return c.future;
  }

  @override
  Future<InstallOutcome> install(String apkPath) async {
    installPaths.add(apkPath);
    return installResults.isEmpty
        ? InstallOutcome.started
        : installResults.removeAt(0);
  }

  @override
  Future<void> openInstallSettings() async {
    openSettingsCalls++;
  }
}

typedef _Rec = (String, Map<String, Object?>);

List<_Rec> _prompts(List<_Rec> rec) =>
    rec.where((e) => e.$1 == 'update.prompt').toList();

Widget _app(_FakeService fake, List<_Rec> rec, {Key? hostKey}) =>
    ProviderScope(
      child: MaterialApp(
        home: AppUpdateHost(
          key: hostKey,
          service: fake,
          record: (e, f) => rec.add((e, f)),
          child: const Scaffold(body: Text('HOME')),
        ),
      ),
    );

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.text('HOME')));

const String _title = 'A new version is available';
const String _body = 'Neemba 1.2.0 is ready to install.';
const String _downloadFailed =
    "Couldn't download the update. It will try again next time you open the app.";
const String _installFailed =
    "Couldn't open the installer. It will try again next time you open the app.";
const String _needsPermission =
    'To install the update, allow this app to install unknown apps.';
const String _stillNotAllowed =
    'Installing is still not allowed. Tap Open settings, find neemba in the list, and turn it on.';

/// Pumps the host, answers check() with [_release] and settles on the prompt.
Future<void> _showPrompt(
  WidgetTester tester,
  _FakeService fake,
  List<_Rec> rec,
) async {
  await tester.pumpWidget(_app(fake, rec));
  await tester.pump();
  expect(fake.checks, hasLength(1));
  fake.checks.single.complete(_release);
  await tester.pumpAndSettle();
  expect(find.text(_title), findsOneWidget);
}

/// Prompt → [Update] → progress dialog open with a pending download.
Future<void> _startDownload(
  WidgetTester tester,
  _FakeService fake,
  List<_Rec> rec,
) async {
  await _showPrompt(tester, fake, rec);
  await tester.tap(find.text('Update'));
  await tester.pumpAndSettle();
  expect(fake.downloadCompleter, isNotNull);
  expect(find.text('Downloading update'), findsOneWidget);
}

void main() {
  group('AC-10 isTranslationSessionActive', () {
    final session = StartSessionResponse(sessionId: 's', webSocketUrl: 'ws://x');
    const idle = AsyncValue<StartSessionResponse?>.data(null);

    test('AC-10 nothing running → false', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: false,
          micResult: idle,
          rtmpResult: idle,
        ),
        isFalse,
      );
    });

    test('AC-10 mic loading → true', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: false,
          micResult: const AsyncLoading<StartSessionResponse?>(),
          rtmpResult: idle,
        ),
        isTrue,
      );
    });

    test('AC-10 rtmp loading → true', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: false,
          micResult: idle,
          rtmpResult: const AsyncLoading<StartSessionResponse?>(),
        ),
        isTrue,
      );
    });

    test('AC-10 rtmp data(session) → true', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: false,
          micResult: idle,
          rtmpResult: AsyncData<StartSessionResponse?>(session),
        ),
        isTrue,
      );
    });

    test('AC-10 mic data(session) → true', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: false,
          micResult: AsyncData<StartSessionResponse?>(session),
          rtmpResult: idle,
        ),
        isTrue,
      );
    });

    test('AC-10 mic AsyncError → false (and does not throw)', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: false,
          micResult: AsyncError<StartSessionResponse?>(
            StateError('x'),
            StackTrace.empty,
          ),
          rtmpResult: AsyncError<StartSessionResponse?>(
            StateError('y'),
            StackTrace.empty,
          ),
        ),
        isFalse,
      );
    });

    test('AC-10 screen held only → true', () {
      expect(
        isTranslationSessionActive(
          screenAwakeHeld: true,
          micResult: idle,
          rtmpResult: idle,
        ),
        isTrue,
      );
    });
  });

  group('English copy (D:408)', () {
    test('AC-11 copy constants are the confirmed English strings', () {
      expect(kUpdatePromptTitle, _title);
      expect(updatePromptBody('1.2.0'), _body);
      expect(kUpdateActionUpdate, 'Update');
      expect(kUpdateActionLater, 'Later');
      expect(kUpdateDownloadingTitle, 'Downloading update');
      expect(kUpdateActionCancel, 'Cancel');
      expect(kUpdateDownloadFailedMessage, _downloadFailed);
      expect(kUpdateInstallFailedMessage, _installFailed);
      expect(kUpdateNeedsPermissionMessage, _needsPermission);
      expect(kUpdateActionOpenSettings, 'Open settings');
      expect(kUpdateActionContinueInstall, 'Continue install');
      expect(kUpdateActionClose, 'Close');
    });
  });

  group('AppUpdateHost', () {
    testWidgets('AC-11 child shows before the check answers; prompt once', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await tester.pumpWidget(_app(fake, rec));
      await tester.pump();

      expect(find.text('HOME'), findsOneWidget);
      expect(find.text(_title), findsNothing);
      expect(fake.checks, hasLength(1));

      // Rebuilds and extra frames must not start a second check.
      await tester.pumpWidget(_app(fake, rec));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(fake.checks, hasLength(1));

      fake.checks.single.complete(_release);
      await tester.pumpAndSettle();

      expect(find.text(_title), findsOneWidget);
      expect(find.text(_body), findsOneWidget);
      expect(find.text('Update'), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);

      await tester.pumpWidget(_app(fake, rec));
      await tester.pumpAndSettle();
      expect(fake.checks, hasLength(1));
      expect(find.text(_title), findsOneWidget);
    });

    testWidgets('AC-12 Later closes for this run; a new host asks again', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _showPrompt(tester, fake, rec);

      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      expect(find.text('HOME'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text(_title), findsNothing);
      expect(fake.checks, hasLength(1));
      expect(fake.downloadReleases, isEmpty);

      // A fresh State stands in for the next app launch.
      await tester.pumpWidget(_app(fake, rec, hostKey: const ValueKey('run2')));
      await tester.pump();
      expect(fake.checks, hasLength(2));
      fake.checks[1].complete(_release);
      await tester.pumpAndSettle();
      expect(find.text(_title), findsOneWidget);
    });

    group('AC-13 no prompt while a translation session is active', () {
      Future<void> runCase(
        WidgetTester tester,
        void Function(ProviderContainer c) start,
        void Function(ProviderContainer c) stop,
        List<_Rec> rec,
      ) async {
        final fake = _FakeService();
        await tester.pumpWidget(_app(fake, rec));
        await tester.pump();
        final container = _container(tester);

        start(container);
        await tester.pump();

        fake.checks.single.complete(_release);
        await tester.pumpAndSettle();
        expect(find.text(_title), findsNothing);
        expect(find.text('HOME'), findsOneWidget);

        stop(container);
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.text(_title), findsNothing);
        expect(fake.checks, hasLength(1));
      }

      testWidgets('AC-13 (a) mic start POST in flight (AsyncLoading)', (
        tester,
      ) async {
        final rec = <_Rec>[];
        await runCase(
          tester,
          (c) => c.read(micResultProvider.notifier).state =
              const AsyncLoading(),
          (c) => c.read(micResultProvider.notifier).state =
              const AsyncValue.data(null),
          rec,
        );
        // AC-20
        final prompts = _prompts(rec);
        expect(prompts, hasLength(1));
        expect(prompts.single.$2['action'], 'skipped_session');
        expect(prompts.single.$2['latest'], 'v1.2.0');
      });

      testWidgets('AC-13 (b) URL session running (AsyncData)', (tester) async {
        final rec = <_Rec>[];
        await runCase(
          tester,
          (c) => c.read(startSessionResultProvider.notifier).state =
              AsyncData(
                StartSessionResponse(sessionId: 's', webSocketUrl: 'ws://x'),
              ),
          (c) => c.read(startSessionResultProvider.notifier).state =
              const AsyncValue.data(null),
          rec,
        );
        final prompts = _prompts(rec);
        expect(prompts, hasLength(1));
        expect(prompts.single.$2['action'], 'skipped_session');
      });

      testWidgets('AC-13 (c) screen held awake', (tester) async {
        final rec = <_Rec>[];
        const owner = 'ac13';
        await runCase(
          tester,
          (c) => c.read(screenAwakeProvider).hold(owner),
          (c) => c.read(screenAwakeProvider).release(owner),
          rec,
        );
        final prompts = _prompts(rec);
        expect(prompts, hasLength(1));
        expect(prompts.single.$2['action'], 'skipped_session');
      });

      testWidgets('AC-13 mic AsyncError is not a session → prompt shows', (
        tester,
      ) async {
        final fake = _FakeService();
        final rec = <_Rec>[];
        await tester.pumpWidget(_app(fake, rec));
        await tester.pump();
        _container(tester).read(micResultProvider.notifier).state =
            AsyncError(StateError('start failed'), StackTrace.empty);
        await tester.pump();

        fake.checks.single.complete(_release);
        await tester.pumpAndSettle();
        expect(find.text(_title), findsOneWidget);
      });
    });

    testWidgets('AC-14 nothing to offer → no dialog, child untouched', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await tester.pumpWidget(_app(fake, rec));
      await tester.pump();
      fake.checks.single.complete(null);
      await tester.pumpAndSettle();

      expect(find.text(_title), findsNothing);
      expect(find.text('Update'), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
      expect(_prompts(rec), isEmpty);
    });

    testWidgets('AC-14 host removed before the answer → nothing, no error', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await tester.pumpWidget(_app(fake, rec));
      await tester.pump();

      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('OTHER'))),
      );
      fake.checks.single.complete(_release);
      await tester.pumpAndSettle();

      expect(find.text(_title), findsNothing);
      expect(find.text('OTHER'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('AC-15 progress dialog: value, not dismissible, Cancel closes at once', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      expect(find.text(_title), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(fake.downloadReleases.single.tag, 'v1.2.0');

      fake.onProgress!(50, 100);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
            .value,
        0.5,
      );

      // System back must not close it.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Downloading update'), findsOneWidget);

      // Tapping the barrier must not close it.
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.text('Downloading update'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(fake.lastCancel!.isCancelled, isTrue);
      expect(fake.downloadCompleter!.isCompleted, isFalse);
      expect(find.text('Downloading update'), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(fake.installPaths, isEmpty);

      // The late Cancelled outcome shows nothing either.
      fake.downloadCompleter!.complete(DownloadCancelled());
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(find.text(_downloadFailed), findsNothing);
      expect(fake.installPaths, isEmpty);
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('AC-15 unknown total → determinate 0', (tester) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      fake.onProgress!(10, null);
      await tester.pump();
      expect(
        tester
            .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
            .value,
        0,
      );
    });

    testWidgets('AC-16 download failure → one message, no retry, no install', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      fake.downloadCompleter!.complete(DownloadFailed(StateError('x')));
      await tester.pumpAndSettle();

      expect(find.text('Downloading update'), findsNothing);
      expect(find.text(_downloadFailed), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(fake.installPaths, isEmpty);
      expect(fake.downloadReleases, hasLength(1));
    });

    testWidgets('AC-18 done → install(path) once; started shows nothing', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();

      expect(find.text('Downloading update'), findsNothing);
      expect(fake.installPaths, ['/x/a.apk']);
      expect(find.text(_needsPermission), findsNothing);
      expect(find.text(_installFailed), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('AC-18 needsPermission → guidance; Open settings keeps it', (
      tester,
    ) async {
      final fake = _FakeService()
        ..installResults.add(InstallOutcome.needsPermission);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();

      expect(fake.installPaths, ['/x/a.apk']);
      expect(find.text(_needsPermission), findsOneWidget);
      expect(find.text('Open settings'), findsOneWidget);
      expect(find.text('Continue install'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);

      await tester.tap(find.text('Open settings'));
      await tester.pumpAndSettle();
      expect(fake.openSettingsCalls, 1);
      expect(find.text(_needsPermission), findsOneWidget);
      expect(fake.installPaths, hasLength(1));
    });

    testWidgets('AC-18 install failed → one failure message', (tester) async {
      final fake = _FakeService()..installResults.add(InstallOutcome.failed);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();

      expect(fake.installPaths, ['/x/a.apk']);
      expect(find.text(_installFailed), findsOneWidget);
      expect(find.text(_needsPermission), findsNothing);
    });

    testWidgets('AC-19 Continue install retries; started closes guidance', (
      tester,
    ) async {
      final fake = _FakeService()
        ..installResults.addAll([
          InstallOutcome.needsPermission,
          InstallOutcome.started,
        ]);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);
      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();
      expect(find.text(_needsPermission), findsOneWidget);

      await tester.tap(find.text('Continue install'));
      await tester.pumpAndSettle();

      expect(fake.installPaths, ['/x/a.apk', '/x/a.apk']);
      expect(find.text(_needsPermission), findsNothing);
    });

    testWidgets('AC-19 Continue install still needsPermission → guidance stays', (
      tester,
    ) async {
      final fake = _FakeService()
        ..installResults.addAll([
          InstallOutcome.needsPermission,
          InstallOutcome.needsPermission,
        ]);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);
      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Continue install'));
      await tester.pumpAndSettle();

      expect(fake.installPaths, hasLength(2));
      expect(find.text(_needsPermission), findsOneWidget);
    });

    testWidgets('Continue install while still not allowed → hint in the guide', (
      tester,
    ) async {
      final fake = _FakeService()
        ..installResults.addAll([
          InstallOutcome.needsPermission,
          InstallOutcome.needsPermission,
          InstallOutcome.started,
        ]);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);
      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();
      expect(find.text(_stillNotAllowed), findsNothing);

      await tester.tap(find.text('Continue install'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(_stillNotAllowed),
        ),
        findsOneWidget,
      );
      expect(find.text('Open settings'), findsOneWidget);

      await tester.tap(find.text('Continue install'));
      await tester.pumpAndSettle();
      expect(fake.installPaths, hasLength(3));
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('AC-19 Continue install failed → failure message', (
      tester,
    ) async {
      final fake = _FakeService()
        ..installResults.addAll([
          InstallOutcome.needsPermission,
          InstallOutcome.failed,
        ]);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);
      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Continue install'));
      await tester.pumpAndSettle();

      expect(fake.installPaths, hasLength(2));
      expect(find.text(_installFailed), findsOneWidget);
    });

    testWidgets('AC-19 Close dismisses guidance without installing again', (
      tester,
    ) async {
      final fake = _FakeService()
        ..installResults.add(InstallOutcome.needsPermission);
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);
      fake.downloadCompleter!.complete(DownloadDone('/x/a.apk', 3));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      expect(find.text(_needsPermission), findsNothing);
      expect(fake.installPaths, hasLength(1));
      expect(fake.openSettingsCalls, 0);
      expect(find.text('HOME'), findsOneWidget);
    });

    testWidgets('AC-20 Later → one update.prompt action later', (tester) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _showPrompt(tester, fake, rec);
      expect(_prompts(rec), isEmpty, reason: 'showing is not an action');

      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();

      final prompts = _prompts(rec);
      expect(prompts, hasLength(1));
      expect(prompts.single.$2['action'], 'later');
      expect(prompts.single.$2['latest'], 'v1.2.0');
    });

    testWidgets('AC-20 Update → one update.prompt action update', (
      tester,
    ) async {
      final fake = _FakeService();
      final rec = <_Rec>[];
      await _startDownload(tester, fake, rec);

      final prompts = _prompts(rec);
      expect(prompts, hasLength(1));
      expect(prompts.single.$2['action'], 'update');
      expect(prompts.single.$2['latest'], 'v1.2.0');
    });
  });
}
