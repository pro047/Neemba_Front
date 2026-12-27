package app.neemba.translation

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private val recordRequestCode = 101
    private val startTimeoutMs = 5000L
    private val micPermissionRequestCode = 102
    private var pendingMicPermission: MethodChannel.Result? = null
    private val micPrefsName = "mic_permission"
    private val micDeniedKey = "denied_before"
    // Facts about the latest startup dialog, for diagnostics only.
    private val startupRequestedAtKey = "startup_requested_at"
    private val startupAskedMicKey = "startup_asked_mic"
    private val startupResultAtKey = "startup_result_at"
    private val startupResultCountKey = "startup_result_count"
    private val startupHasMicKey = "startup_has_mic"
    private val startupGrantedKey = "startup_granted"
    private val startupRationaleKey = "startup_rationale"
    private val startupWroteDeniedKey = "startup_wrote_denied"
    private var pendingMicBefore: Boolean = false
    private var pendingMicDeniedBefore: Boolean = false
    private val listenOwner = Any()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // One dialog batch for everything the app needs up front. Dart does not
        // get the result here; a mic denial and diagnostic facts are recorded,
        // and the facts travel with a later micPermissionRequest reply.
        val wanted = buildList {
            add(Manifest.permission.RECORD_AUDIO)
            if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
        }
        val missing = wanted.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
            writeStartupRequest(Manifest.permission.RECORD_AUDIO in missing)
            ActivityCompat.requestPermissions(this, missing.toTypedArray(), recordRequestCode)
        }
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.neemba.translation/screen_awake")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enable" -> {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                    "disable" -> {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.neemba.translation/listen_service")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> startListenService(call.argument<String>("type"), result)
                    "stop" -> {
                        stopService(Intent(this, ListenService::class.java))
                        result.success(null)
                    }
                    "notificationPermissionStatus" -> {
                        val enabled = NotificationManagerCompat.from(this).areNotificationsEnabled()
                        result.success(if (enabled) "granted" else "denied")
                    }
                    "micPermissionRequest" -> requestMicPermission(result)
                    "openAppSettings" -> openAppSettings(result)
                    else -> result.notImplemented()
                }
            }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.neemba.translation/app_update")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "versionName" -> result.success(installedVersionName())
                    "versionWithBuild" -> result.success(installedVersionWithBuild())
                    "updateDirectory" -> result.success(updateDirectory())
                    "installApk" -> result.success(installApk(call.argument<String>("path")))
                    "openInstallSettings" -> openInstallSettings(result)
                    else -> result.notImplemented()
                }
            }
    }

    // The Dart session dies with the engine without running its own cleanup.
    // The owner check matters because a finished activity can be destroyed after
    // a newer one has already started its own session.
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        if (ListenService.owner === listenOwner) {
            ListenService.owner = null
            stopService(Intent(this, ListenService::class.java))
        }
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun installedVersionName(): String? =
        try {
            packageManager.getPackageInfo(packageName, 0).versionName
        } catch (e: Exception) {
            null
        }

    private fun installedVersionWithBuild(): String? =
        try {
            val info = packageManager.getPackageInfo(packageName, 0)
            info.versionName?.let { "$it+${PackageInfoCompat.getLongVersionCode(info)}" }
        } catch (e: Exception) {
            null
        }

    // Must stay in step with res/xml/update_file_paths.xml.
    private fun updateDirectory(): String? =
        try {
            File(filesDir, "updates").apply { mkdirs() }.absolutePath
        } catch (e: Exception) {
            null
        }

    private fun installApk(path: String?): String {
        return try {
            val file = path?.let { File(it) }
            if (file == null || !file.isFile) return "failed"
            if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                return "needsPermission"
            }
            val uri = FileProvider.getUriForFile(this, "$packageName.update_files", file)
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            "started"
        } catch (e: Exception) {
            "failed"
        }
    }

    private fun openInstallSettings(result: MethodChannel.Result) {
        try {
            val intent = if (Build.VERSION.SDK_INT >= 26) {
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName"))
            } else {
                Intent(Settings.ACTION_SECURITY_SETTINGS)
            }
            startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("unavailable", e.message, null)
        }
    }

    private fun requestMicPermission(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            writeMicDenied(false)
            result.success(mapOf("granted" to true))
            return
        }
        // Defensive: Start is disabled while a request is pending.
        if (pendingMicPermission != null) {
            result.success(null)
            return
        }
        pendingMicPermission = result
        // Both must be read before the dialog changes them.
        pendingMicBefore = canAskMicAgain()
        pendingMicDeniedBefore = readMicDenied()
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.RECORD_AUDIO),
            micPermissionRequestCode,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        // super delivers the result to plugin listeners.
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != micPermissionRequestCode && requestCode != recordRequestCode) return
        // The startup batch may also carry POST_NOTIFICATIONS.
        val micIndex = permissions.indexOf(Manifest.permission.RECORD_AUDIO)
        val granted = grantResults.getOrNull(micIndex) == PackageManager.PERMISSION_GRANTED
        if (requestCode == recordRequestCode) {
            val rationale = canAskMicAgain()
            val wroteDenied = if (micIndex >= 0 && grantResults.isNotEmpty()) {
                recordMicResult(granted, rationale)
            } else {
                false
            }
            // Unconditional: an empty or mic-less result must leave a trace too.
            writeStartupResult(grantResults.size, micIndex >= 0, granted, rationale, wroteDenied)
            return
        }
        val canAskAgain = canAskMicAgain()
        // Recorded even without a waiting reply: the facts still hold.
        recordMicResult(granted, pendingMicBefore || canAskAgain)
        val result = pendingMicPermission ?: return
        pendingMicPermission = null
        // Facts only: the policy lives in classifyMicPermissionReply (Dart).
        result.success(
            mapOf(
                "granted" to granted,
                "cancelled" to grantResults.isEmpty(),
                "canAskAgain" to canAskAgain,
                "canAskAgainBefore" to pendingMicBefore,
                "deniedBefore" to pendingMicDeniedBefore,
            ) + readStartupFacts(),
        )
    }

    private fun canAskMicAgain(): Boolean =
        ActivityCompat.shouldShowRequestPermissionRationale(
            this,
            Manifest.permission.RECORD_AUDIO,
        )

    // A rationale that was true is the only proof of a real denial: dismissing
    // the first dialog also reports "not granted".
    // Returns true iff writeMicDenied(true) was called.
    private fun recordMicResult(granted: Boolean, sawRationale: Boolean): Boolean {
        if (granted) {
            writeMicDenied(false)
        } else if (sawRationale) {
            writeMicDenied(true)
            return true
        }
        return false
    }

    // Replaces the previous startup record, so only the latest one is kept.
    private fun writeStartupRequest(askedMic: Boolean) {
        try {
            getSharedPreferences(micPrefsName, Context.MODE_PRIVATE).edit()
                .putLong(startupRequestedAtKey, System.currentTimeMillis())
                .putBoolean(startupAskedMicKey, askedMic)
                .remove(startupResultAtKey)
                .remove(startupResultCountKey)
                .remove(startupHasMicKey)
                .remove(startupGrantedKey)
                .remove(startupRationaleKey)
                .remove(startupWroteDeniedKey)
                .apply()
        } catch (e: Exception) {
            // Best effort: diagnostics only.
        }
    }

    private fun writeStartupResult(
        count: Int,
        hasMic: Boolean,
        granted: Boolean,
        rationale: Boolean,
        wroteDenied: Boolean,
    ) {
        try {
            getSharedPreferences(micPrefsName, Context.MODE_PRIVATE).edit()
                .putLong(startupResultAtKey, System.currentTimeMillis())
                .putInt(startupResultCountKey, count)
                .putBoolean(startupHasMicKey, hasMic)
                .putBoolean(startupGrantedKey, granted)
                .putBoolean(startupRationaleKey, rationale)
                .putBoolean(startupWroteDeniedKey, wroteDenied)
                .apply()
        } catch (e: Exception) {
            // Best effort: diagnostics only.
        }
    }

    // Reply keys must match lib/mic_permission.dart. A missing pref is null.
    private fun readStartupFacts(): Map<String, Any?> =
        try {
            val all = getSharedPreferences(micPrefsName, Context.MODE_PRIVATE).all
            mapOf(
                "startupRequestedAt" to all[startupRequestedAtKey],
                "startupAskedMic" to all[startupAskedMicKey],
                "startupResultAt" to all[startupResultAtKey],
                "startupResultCount" to all[startupResultCountKey],
                "startupHasMic" to all[startupHasMicKey],
                "startupGranted" to all[startupGrantedKey],
                "startupRationale" to all[startupRationaleKey],
                "startupWroteDenied" to all[startupWroteDeniedKey],
            )
        } catch (e: Exception) {
            emptyMap()
        }

    private fun readMicDenied(): Boolean =
        try {
            getSharedPreferences(micPrefsName, Context.MODE_PRIVATE)
                .getBoolean(micDeniedKey, false)
        } catch (e: Exception) {
            false
        }

    private fun writeMicDenied(value: Boolean) {
        try {
            val editor = getSharedPreferences(micPrefsName, Context.MODE_PRIVATE).edit()
            if (value) editor.putBoolean(micDeniedKey, true) else editor.remove(micDeniedKey)
            editor.apply()
        } catch (e: Exception) {
            // Best effort: a lost record only falls back to the plain notice.
        }
    }

    private fun openAppSettings(result: MethodChannel.Result) {
        try {
            startActivity(
                Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.fromParts("package", packageName, null),
                ),
            )
        } catch (e: Exception) {
            result.error("unavailable", e.message, null)
            return
        }
        result.success(null)
    }

    private fun startListenService(type: String?, result: MethodChannel.Result) {
        val listenType = type ?: "mediaPlayback"
        val needsMic = listenType == "microphoneMediaPlayback"
        if (needsMic &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(false)
            return
        }

        // The reply is sent at most once: by the service callback or by the timeout.
        var replied = false
        val handler = Handler(Looper.getMainLooper())
        val timeout = Runnable {
            if (!replied) {
                replied = true
                ListenService.onStartResult = null
                result.success(false)
            }
        }
        ListenService.onStartResult = { ok ->
            if (!replied) {
                replied = true
                handler.removeCallbacks(timeout)
                result.success(ok)
            }
        }
        try {
            ListenService.owner = listenOwner
            // startService, not startForegroundService: see DESIGN §1.1.
            startService(
                Intent(this, ListenService::class.java)
                    .setAction(ListenService.ACTION_START)
                    .putExtra(ListenService.EXTRA_TYPE, listenType),
            )
        } catch (e: Exception) {
            replied = true
            ListenService.onStartResult = null
            result.success(false)
            return
        }
        handler.postDelayed(timeout, startTimeoutMs)
    }
}
