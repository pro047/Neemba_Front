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
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val recordRequestCode = 101
    private val startTimeoutMs = 5000L
    private val micPermissionRequestCode = 102
    private var pendingMicPermission: MethodChannel.Result? = null
    private val micPrefsName = "mic_permission"
    private val micDeniedKey = "denied_before"
    private var pendingMicBefore: Boolean = false
    private var pendingMicDeniedBefore: Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // One dialog batch for everything the app needs up front. Dart does not
        // get the result; only a mic denial is recorded from it.
        val wanted = buildList {
            add(Manifest.permission.RECORD_AUDIO)
            if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
        }
        val missing = wanted.filter {
            ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isNotEmpty()) {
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
            if (micIndex >= 0 && grantResults.isNotEmpty()) {
                recordMicResult(granted, canAskMicAgain())
            }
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
            ),
        )
    }

    private fun canAskMicAgain(): Boolean =
        ActivityCompat.shouldShowRequestPermissionRationale(
            this,
            Manifest.permission.RECORD_AUDIO,
        )

    // A rationale that was true is the only proof of a real denial: dismissing
    // the first dialog also reports "not granted".
    private fun recordMicResult(granted: Boolean, sawRationale: Boolean) {
        if (granted) {
            writeMicDenied(false)
        } else if (sawRationale) {
            writeMicDenied(true)
        }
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
