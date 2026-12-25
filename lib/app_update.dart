import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:mvp/diagnostics.dart';
import 'package:mvp/log.dart';

const String kAppUpdateChannelName = 'app.neemba.translation/app_update';
const String kAppUpdateVersionName = 'versionName'; // → String?
const String kAppUpdateVersionWithBuild = 'versionWithBuild'; // → String?
const String kAppUpdateDirectory = 'updateDirectory'; // → String?
const String kAppUpdateInstall = 'installApk'; // {'path': String}
const String kAppUpdateOpenInstallSettings = 'openInstallSettings';

const String _userAgent = 'neemba-app';

final Uri kLatestReleaseUrl = Uri.parse(
  'https://api.github.com/repos/pro047/Neemba_Front/releases/latest',
);

/// Whole-check budget.
const Duration kUpdateCheckTimeout = Duration(seconds: 10);

/// Download fails when no byte (headers or body) arrives for this long.
/// Re-armed on every chunk; a slow but live download is never cut.
const Duration kUpdateDownloadIdleTimeout = Duration(seconds: 30);

/// Diagnostics sink.
typedef UpdateEventRecorder =
    void Function(String event, Map<String, Object?> fields);

/// "v1.2.0" / "1.2.0" / "1.2.0+3" → [1,2,0]. Strips one leading v/V and any
/// "+build" suffix. Non-digit segment, empty segment or empty input → null.
List<int>? parseVersionName(String raw) {
  var text = _stripV(raw);
  final plus = text.indexOf('+');
  if (plus >= 0) text = text.substring(0, plus);

  final digits = RegExp(r'^[0-9]+$');
  final parts = <int>[];
  for (final segment in text.split('.')) {
    if (!digits.hasMatch(segment)) return null;
    final value = int.tryParse(segment);
    if (value == null) return null;
    parts.add(value);
  }
  return parts;
}

String _stripV(String raw) =>
    raw.startsWith('v') || raw.startsWith('V') ? raw.substring(1) : raw;

/// True only when both parse and [latestTag] is numerically greater; missing
/// trailing segments count as 0. Unparsable on either side → false.
bool isNewerVersion({required String latestTag, required String installed}) {
  final latest = parseVersionName(latestTag);
  final current = parseVersionName(installed);
  if (latest == null || current == null) return false;

  final length = latest.length > current.length
      ? latest.length
      : current.length;
  for (var i = 0; i < length; i++) {
    final a = i < latest.length ? latest[i] : 0;
    final b = i < current.length ? current[i] : 0;
    if (a != b) return a > b;
  }
  return false;
}

class ReleaseInfo {
  const ReleaseInfo({
    required this.tag,
    required this.version,
    required this.apkName,
    required this.apkUrl,
    this.apkSize,
  });

  final String tag; // "v1.2.0"
  final String version; // "1.2.0"
  final String apkName;
  final Uri apkUrl;
  final int? apkSize; // null when absent or not an int
}

/// Null when the body is not a published release with an https ".apk" asset.
/// Prefers the asset named `neemba-<tag>.apk`.
ReleaseInfo? parseLatestRelease(Object? json) {
  if (json is! Map) return null;
  final tag = json['tag_name'];
  if (tag is! String || tag.isEmpty) return null;
  if (json['draft'] == true || json['prerelease'] == true) return null;
  final assets = json['assets'];
  if (assets is! List) return null;

  ReleaseInfo? fallback;
  for (final asset in assets) {
    if (asset is! Map) continue;
    final name = asset['name'];
    final link = asset['browser_download_url'];
    if (name is! String || link is! String) continue;
    if (!name.toLowerCase().endsWith('.apk')) continue;
    final url = Uri.tryParse(link);
    if (url == null || url.scheme != 'https') continue;

    final size = asset['size'];
    final info = ReleaseInfo(
      tag: tag,
      version: _stripV(tag),
      apkName: name,
      apkUrl: url,
      apkSize: size is int ? size : null,
    );
    if (name == 'neemba-$tag.apk') return info;
    fallback ??= info;
  }
  return fallback;
}

/// Deletes every entry inside [dir] (not [dir] itself). Never throws.
Future<void> clearUpdateDirectory(Directory dir) async {
  try {
    if (!await dir.exists()) return;
    await for (final entry in dir.list(followLinks: false)) {
      try {
        await entry.delete(recursive: true);
      } catch (error) {
        logD('update cleanup failed: $error');
      }
    }
  } catch (error) {
    logD('update cleanup failed: $error');
  }
}

enum CheckFailure { none, network, timeout, status, badBody, noApk }

class CheckResult {
  const CheckResult({
    this.release,
    this.failure = CheckFailure.none,
    this.status,
    this.latestTag,
    this.error,
  });

  final ReleaseInfo? release; // non-null only when strictly newer
  final CheckFailure failure; // none = answered (newer or not)
  final int? status;
  final String? latestTag;
  final Object? error;
}

/// One GET, the whole call bounded by [timeout]. Never throws.
Future<CheckResult> fetchLatestRelease({
  required http.Client client,
  required String installedVersion,
  Uri? url,
  Duration timeout = kUpdateCheckTimeout,
}) async {
  final http.Response response;
  try {
    response = await client
        .get(
          url ?? kLatestReleaseUrl,
          headers: const {
            'User-Agent': _userAgent,
            'Accept': 'application/vnd.github+json',
          },
        )
        .timeout(timeout);
  } on TimeoutException catch (error) {
    return CheckResult(failure: CheckFailure.timeout, error: error);
  } catch (error) {
    return CheckResult(failure: CheckFailure.network, error: error);
  }

  final status = response.statusCode;
  if (status != 200) {
    return CheckResult(failure: CheckFailure.status, status: status);
  }

  final Object? body;
  try {
    body = jsonDecode(utf8.decode(response.bodyBytes));
  } catch (error) {
    return CheckResult(
      failure: CheckFailure.badBody,
      status: status,
      error: error,
    );
  }
  final tag = body is Map ? body['tag_name'] : null;
  if (body is! Map || tag is! String || tag.isEmpty) {
    return CheckResult(failure: CheckFailure.badBody, status: status);
  }
  if (body['draft'] == true ||
      body['prerelease'] == true ||
      !isNewerVersion(latestTag: tag, installed: installedVersion)) {
    return CheckResult(status: status, latestTag: tag);
  }

  final release = parseLatestRelease(body);
  return CheckResult(
    release: release,
    failure: release == null ? CheckFailure.noApk : CheckFailure.none,
    status: status,
    latestTag: tag,
  );
}

/// Cancel token. [cancel] is idempotent.
class DownloadCancel {
  final Completer<void> _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;
  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

sealed class DownloadOutcome {}

final class DownloadDone extends DownloadOutcome {
  DownloadDone(this.path, this.bytes);
  final String path;
  final int bytes;
}

final class DownloadCancelled extends DownloadOutcome {}

final class DownloadFailed extends DownloadOutcome {
  DownloadFailed(this.error);
  final Object error;
}

/// Streams [url] into [target]. Never throws.
///
/// The first of cancel, idle timeout, non-2xx status, stream error or stream
/// done decides the outcome; later events are ignored. Cancel and failures do
/// not wait for another chunk, and the partial file is gone before the returned
/// future completes. There is no overall timeout.
Future<DownloadOutcome> downloadApk({
  required http.Client client,
  required Uri url,
  required File target,
  int? expectedSize,
  required void Function(int received, int? total) onProgress,
  required DownloadCancel cancel,
  Duration idleTimeout = kUpdateDownloadIdleTimeout,
}) {
  if (cancel.isCancelled) {
    return Future<DownloadOutcome>.value(DownloadCancelled());
  }

  final result = Completer<DownloadOutcome>();
  final abort = Completer<void>();
  StreamSubscription<List<int>>? subscription;
  RandomAccessFile? file;
  Timer? idle;
  var decided = false;
  var received = 0;

  // Synchronous on purpose: nothing can slip in between deciding and cleaning.
  void finish(DownloadOutcome outcome) {
    if (decided) return;
    decided = true;
    idle?.cancel();
    subscription?.cancel().ignore();
    var settled = outcome;
    try {
      file?.closeSync();
    } catch (error) {
      if (settled is DownloadDone) settled = DownloadFailed(error);
    }
    if (settled is! DownloadDone) {
      abort.complete();
      try {
        if (target.existsSync()) target.deleteSync();
      } catch (error) {
        logD('update partial file delete failed: $error');
      }
    }
    result.complete(settled);
  }

  void armIdle() {
    idle?.cancel();
    idle = Timer(
      idleTimeout,
      () => finish(
        DownloadFailed(TimeoutException('download stalled', idleTimeout)),
      ),
    );
  }

  // Releases the connection of a response nobody is going to read.
  void discard(http.StreamedResponse response) {
    response.stream
        .listen((_) {}, onError: (Object _) {})
        .cancel()
        .ignore();
  }

  void onResponse(http.StreamedResponse response) {
    if (decided || cancel.isCancelled) {
      discard(response);
      finish(DownloadCancelled());
      return;
    }
    final status = response.statusCode;
    if (status < 200 || status >= 300) {
      discard(response);
      finish(DownloadFailed(HttpException('status $status', uri: url)));
      return;
    }
    final total = expectedSize ?? response.contentLength;
    try {
      file = target.openSync(mode: FileMode.write);
      armIdle();
      subscription = response.stream.listen(
        (chunk) {
          if (decided) return;
          try {
            armIdle();
            file!.writeFromSync(chunk);
            received += chunk.length;
            onProgress(received, total);
          } catch (error) {
            finish(DownloadFailed(error));
          }
        },
        onError: (Object error) => finish(DownloadFailed(error)),
        onDone: () {
          if (cancel.isCancelled) {
            finish(DownloadCancelled());
          } else if (expectedSize != null && received != expectedSize) {
            finish(
              DownloadFailed(
                StateError('size mismatch: $received != $expectedSize'),
              ),
            );
          } else {
            finish(DownloadDone(target.path, received));
          }
        },
        cancelOnError: true,
      );
    } catch (error) {
      discard(response);
      finish(DownloadFailed(error));
    }
  }

  unawaited(cancel.whenCancelled.then((_) => finish(DownloadCancelled())));
  armIdle();
  try {
    final request = http.AbortableRequest(
      'GET',
      url,
      abortTrigger: abort.future,
    )..headers['User-Agent'] = _userAgent;
    unawaited(
      client
          .send(request)
          .then(
            onResponse,
            onError: (Object error) => finish(DownloadFailed(error)),
          ),
    );
  } catch (error) {
    finish(DownloadFailed(error));
  }
  return result.future;
}

enum InstallOutcome { started, needsPermission, failed }

abstract interface class AppUpdatePlatform {
  Future<String?> installedVersionName(); // never throws
  Future<String?> updateDirectory(); // never throws
  Future<InstallOutcome> installApk(String path); // never throws
  Future<void> openInstallSettings(); // never throws
}

class MethodChannelAppUpdatePlatform implements AppUpdatePlatform {
  const MethodChannelAppUpdatePlatform();

  static const MethodChannel channel = MethodChannel(kAppUpdateChannelName);

  @override
  Future<String?> installedVersionName() => _invoke(kAppUpdateVersionName);

  /// `versionName+versionCode` of the installed build, e.g. `1.3.0+5`. Not
  /// part of [AppUpdatePlatform]: the update check only needs the name.
  Future<String?> installedVersionWithBuild() =>
      _invoke(kAppUpdateVersionWithBuild);

  @override
  Future<String?> updateDirectory() => _invoke(kAppUpdateDirectory);

  @override
  Future<InstallOutcome> installApk(String path) async {
    final reply = await _invoke(kAppUpdateInstall, {'path': path});
    return switch (reply) {
      'started' => InstallOutcome.started,
      'needsPermission' => InstallOutcome.needsPermission,
      _ => InstallOutcome.failed,
    };
  }

  @override
  Future<void> openInstallSettings() async {
    await _invoke(kAppUpdateOpenInstallSettings);
  }

  Future<String?> _invoke(String method, [Object? arguments]) async {
    try {
      return await channel.invokeMethod<String>(method, arguments);
    } catch (error) {
      logD('app update channel $method failed: $error');
      return null;
    }
  }
}

abstract interface class AppUpdateService {
  /// Null = nothing to offer (every failure included). Never throws.
  Future<ReleaseInfo?> check();

  /// Downloads into the update dir as [ReleaseInfo.apkName]. Never throws.
  Future<DownloadOutcome> download(
    ReleaseInfo release, {
    required void Function(int received, int? total) onProgress,
    required DownloadCancel cancel,
  });

  Future<InstallOutcome> install(String apkPath);
  Future<void> openInstallSettings();
}

class DefaultAppUpdateService implements AppUpdateService {
  DefaultAppUpdateService({
    http.Client? client,
    AppUpdatePlatform platform = const MethodChannelAppUpdatePlatform(),
    Uri? url,
    Duration checkTimeout = kUpdateCheckTimeout,
    Duration idleTimeout = kUpdateDownloadIdleTimeout,
    UpdateEventRecorder? record,
  }) : _client = client ?? http.Client(),
       _platform = platform,
       _url = url,
       _checkTimeout = checkTimeout,
       _idleTimeout = idleTimeout,
       _record = record ?? ((event, fields) => diag(event, fields));

  final http.Client _client;
  final AppUpdatePlatform _platform;
  final Uri? _url;
  final Duration _checkTimeout;
  final Duration _idleTimeout;
  final UpdateEventRecorder _record;

  @override
  Future<ReleaseInfo?> check() async {
    final watch = Stopwatch()..start();
    try {
      // The APK of an earlier run is removed before anything else happens.
      final directory = await _platform.updateDirectory();
      if (directory != null) await clearUpdateDirectory(Directory(directory));

      final installed = await _platform.installedVersionName();
      if (installed == null) {
        _record('update.check', {
          'result': 'fail',
          'ms': watch.elapsedMilliseconds,
          'err': 'installed version unavailable',
        });
        return null;
      }

      final checked = await fetchLatestRelease(
        client: _client,
        installedVersion: installed,
        url: _url,
        timeout: _checkTimeout,
      );
      final failed = checked.failure != CheckFailure.none;
      _record('update.check', {
        'result': failed
            ? 'fail'
            : checked.release != null
            ? 'newer'
            : 'none',
        'installed': installed,
        'latest': ?checked.latestTag,
        'ms': watch.elapsedMilliseconds,
        if (failed) 'fail': checked.failure.name,
        'status': ?checked.status,
        if (checked.error != null) 'err': describeError(checked.error),
      });
      return checked.release;
    } catch (error) {
      _record('update.check', {
        'result': 'fail',
        'ms': watch.elapsedMilliseconds,
        'err': describeError(error),
      });
      return null;
    }
  }

  @override
  Future<DownloadOutcome> download(
    ReleaseInfo release, {
    required void Function(int received, int? total) onProgress,
    required DownloadCancel cancel,
  }) async {
    final watch = Stopwatch()..start();
    var bytes = 0;
    DownloadOutcome outcome;
    try {
      final directory = await _platform.updateDirectory();
      if (directory == null) {
        outcome = DownloadFailed(StateError('update directory unavailable'));
      } else {
        outcome = await downloadApk(
          client: _client,
          url: release.apkUrl,
          target: File('$directory/${release.apkName}'),
          expectedSize: release.apkSize,
          onProgress: (received, total) {
            bytes = received;
            onProgress(received, total);
          },
          cancel: cancel,
          idleTimeout: _idleTimeout,
        );
      }
    } catch (error) {
      outcome = DownloadFailed(error);
    }
    _record('update.download', {
      'result': switch (outcome) {
        DownloadDone() => 'ok',
        DownloadCancelled() => 'cancel',
        DownloadFailed() => 'fail',
      },
      'bytes': bytes,
      'ms': watch.elapsedMilliseconds,
      if (outcome case DownloadFailed(:final error))
        'err': describeError(error),
    });
    return outcome;
  }

  @override
  Future<InstallOutcome> install(String apkPath) async {
    final outcome = await _platform.installApk(apkPath);
    _record('update.install', {'result': outcome.name});
    return outcome;
  }

  @override
  Future<void> openInstallSettings() => _platform.openInstallSettings();
}
