package com.melo.mobile

import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Monitors Android Battery Optimization status, Power Saver mode, charging
 * transitions, and Xiaomi/Redmi/POCO HyperOS background restriction screens
 * cleanly with safe Intent fallbacks.
 */
class BatteryOptimizationPlugin(private val context: Context) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var eventSink: EventChannel.EventSink? = null
    private var receiverRegistered = false
    private var lastPowerSave: Boolean? = null
    private var lastCharging: Boolean? = null
    private var lastLowBatteryBucket: Boolean? = null

    private val powerReceiver = object : BroadcastReceiver() {
        override fun onReceive(ctx: Context?, intent: Intent?) {
            emitIfMeaningfulChange(force = false)
        }
    }

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBatteryOptimizationStatus" -> result.success(readStatus())
                    "requestIgnoreBatteryOptimizations" -> result.success(requestIgnoreOptimization())
                    "openOemBackgroundSettings" -> result.success(openOemBackgroundSettings())
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    registerReceiver()
                    emitIfMeaningfulChange(force = true)
                }

                override fun onCancel(arguments: Any?) {
                    unregisterReceiver()
                    eventSink = null
                }
            })
    }

    fun release() {
        unregisterReceiver()
        eventSink = null
    }

    private fun isXiaomiHyperOs(): Boolean {
        val mfr = (Build.MANUFACTURER ?: "").lowercase()
        val brand = (Build.BRAND ?: "").lowercase()
        return mfr.contains("xiaomi") ||
            mfr.contains("redmi") ||
            mfr.contains("poco") ||
            brand.contains("xiaomi") ||
            brand.contains("redmi") ||
            brand.contains("poco")
    }

    private fun readStatus(): Map<String, Any> {
        var ignoring = true
        var powerSave = false
        try {
            val pm = context.getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null) {
                powerSave = pm.isPowerSaveMode
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    ignoring = pm.isIgnoringBatteryOptimizations(context.packageName)
                }
            }
        } catch (_: Throwable) {}

        var batteryPct = 100
        var isCharging = false
        try {
            val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
            val cap = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
            if (cap in 0..100) batteryPct = cap
            val sticky = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            if (sticky != null) {
                if (cap !in 0..100) {
                    val lvl = sticky.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
                    val scale = sticky.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
                    if (lvl >= 0 && scale > 0) {
                        batteryPct = ((lvl * 100f) / scale).toInt().coerceIn(0, 100)
                    }
                }
                val status = sticky.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
                isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
                    status == BatteryManager.BATTERY_STATUS_FULL
            }
        } catch (_: Throwable) {}

        return mapOf(
            "isIgnoringBatteryOptimizations" to ignoring,
            "isPowerSaveMode" to powerSave,
            "batteryPercent" to batteryPct,
            "isCharging" to isCharging,
            "manufacturer" to (Build.MANUFACTURER ?: "Android"),
            "isXiaomiHyperOs" to isXiaomiHyperOs(),
        )
    }

    private fun requestIgnoreOptimization(): Boolean {
        val pkgUri = Uri.parse("package:${context.packageName}")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            try {
                val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkgUri)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(direct)
                return true
            } catch (_: ActivityNotFoundException) {
            } catch (_: SecurityException) {
            } catch (_: Throwable) {}
            try {
                val list = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                context.startActivity(list)
                return true
            } catch (_: Throwable) {}
        }
        return openAppDetailsFallback()
    }

    private fun openOemBackgroundSettings(): Boolean {
        if (isXiaomiHyperOs()) {
            val candidates = listOf(
                ComponentName(
                    "com.miui.powerkeeper",
                    "com.miui.powerkeeper.ui.HiddenAppsConfigActivity",
                ),
                ComponentName(
                    "com.miui.securitycenter",
                    "com.miui.permcenter.autostart.AutoStartManagementActivity",
                ),
            )
            for (comp in candidates) {
                try {
                    val intent = Intent().apply {
                        component = comp
                        putExtra("package_name", context.packageName)
                        putExtra("package_label", "MELØ")
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    context.startActivity(intent)
                    return true
                } catch (_: Throwable) {}
            }
        }
        return openAppDetailsFallback()
    }

    private fun openAppDetailsFallback(): Boolean {
        return try {
            val details = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:${context.packageName}"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(details)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun registerReceiver() {
        if (receiverRegistered) return
        receiverRegistered = true
        try {
            val filter = IntentFilter().apply {
                addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
                addAction(Intent.ACTION_BATTERY_CHANGED)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(powerReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(powerReceiver, filter)
            }
        } catch (_: Throwable) {
            receiverRegistered = false
        }
    }

    private fun unregisterReceiver() {
        if (!receiverRegistered) return
        receiverRegistered = false
        try {
            context.unregisterReceiver(powerReceiver)
        } catch (_: Throwable) {}
    }

    private fun emitIfMeaningfulChange(force: Boolean) {
        val status = readStatus()
        val powerSave = status["isPowerSaveMode"] == true
        val charging = status["isCharging"] == true
        val pct = (status["batteryPercent"] as? Int) ?: 100
        val lowBucket = !charging && pct < 15

        if (!force &&
            lastPowerSave == powerSave &&
            lastCharging == charging &&
            lastLowBatteryBucket == lowBucket
        ) {
            return
        }
        lastPowerSave = powerSave
        lastCharging = charging
        lastLowBatteryBucket = lowBucket

        mainHandler.post {
            try {
                eventSink?.success(status)
            } catch (_: Throwable) {}
        }
    }

    companion object {
        const val METHOD_CHANNEL = "com.melo.mobile/battery_optimization"
        const val EVENT_CHANNEL = "com.melo.mobile/power_state_events"
    }
}
