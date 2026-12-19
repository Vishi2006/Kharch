package com.kharch.kharch_mobile

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Base64
import java.io.ByteArrayOutputStream
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.kharch.companion/bridge"
    private val PERMISSION_REQUEST_CODE = 54021
    private var pendingPermissionResult: MethodChannel.Result? = null
    private val upiIconCache = HashMap<String, String>()

    private fun loadAppIconBase64(pkg: String, info: android.content.pm.ResolveInfo): String? {
        upiIconCache[pkg]?.let { return it }
        return try {
            val drawable = info.loadIcon(packageManager) ?: return null
            val size = 96
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            val stream = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 90, stream)
            val encoded = Base64.encodeToString(stream.toByteArray(), Base64.NO_WRAP)
            upiIconCache[pkg] = encoded
            encoded
        } catch (_: Exception) {
            null
        }
    }

    private fun hasSmsPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECEIVE_SMS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasPostNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.POST_NOTIFICATIONS
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun permissionStatusMap(): HashMap<String, Boolean> {
        return hashMapOf(
            "sms" to hasSmsPermission(),
            "notifications" to hasPostNotificationPermission(),
            "notificationListener" to NotificationManagerCompat
                .getEnabledListenerPackages(this)
                .contains(packageName)
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == PERMISSION_REQUEST_CODE) {
            pendingPermissionResult?.success(permissionStatusMap())
            pendingPermissionResult = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isNotificationListenerGranted" -> {
                    val enabledPackages = NotificationManagerCompat.getEnabledListenerPackages(context)
                    val isGranted = enabledPackages.contains(context.packageName)
                    result.success(isGranted)
                }

                "isSmsPermissionGranted" -> {
                    result.success(hasSmsPermission())
                }

                "isNotificationPermissionGranted" -> {
                    result.success(hasPostNotificationPermission())
                }

                "requestAutoTrackPermissions" -> {
                    val missing = ArrayList<String>()
                    if (!hasSmsPermission()) missing.add(Manifest.permission.RECEIVE_SMS)
                    if (!hasPostNotificationPermission()) missing.add(Manifest.permission.POST_NOTIFICATIONS)

                    if (missing.isEmpty()) {
                        result.success(permissionStatusMap())
                    } else {
                        pendingPermissionResult?.success(permissionStatusMap())
                        pendingPermissionResult = result
                        ActivityCompat.requestPermissions(
                            this,
                            missing.toTypedArray(),
                            PERMISSION_REQUEST_CODE
                        )
                    }
                }

                "openNotificationSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("ERROR", e.message, null)
                    }
                }

                "openAutoStartSettings" -> {
                    val candidates = listOf(
                        Intent().setComponent(android.content.ComponentName(
                            "com.coloros.safecenter",
                            "com.coloros.safecenter.permission.startup.StartupAppListActivity"
                        )),
                        Intent().setComponent(android.content.ComponentName(
                            "com.oplus.safecenter",
                            "com.oplus.safecenter.permission.startup.StartupAppListActivity"
                        )),
                        Intent().setComponent(android.content.ComponentName(
                            "com.miui.securitycenter",
                            "com.miui.permcenter.autostart.AutoStartManagementActivity"
                        )),
                        Intent().setComponent(android.content.ComponentName(
                            "com.huawei.systemmanager",
                            "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity"
                        )),
                        Intent().setComponent(android.content.ComponentName(
                            "com.vivo.permissionmanager",
                            "com.vivo.permissionmanager.activity.BgStartUpManagerActivity"
                        )),
                        Intent().setComponent(android.content.ComponentName(
                            "com.samsung.android.lool",
                            "com.samsung.android.sm.ui.battery.BatteryActivity"
                        ))
                    )
                    var opened = false
                    for (intent in candidates) {
                        try {
                            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            if (intent.resolveActivity(packageManager) != null) {
                                startActivity(intent)
                                opened = true
                                break
                            }
                        } catch (_: Exception) {}
                    }
                    if (!opened) {
                        try {
                            val fallback = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(fallback)
                        } catch (_: Exception) {}
                    }
                    result.success(opened)
                }

                "openAppInfoSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.parse("package:$packageName")
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("ERROR", e.message, null)
                    }
                }

                "isBatteryOptimizationIgnored" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                        val isIgnoring = pm.isIgnoringBatteryOptimizations(packageName)
                        result.success(isIgnoring)
                    } else {
                        result.success(true)
                    }
                }

                "requestBatteryOptimization" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        try {
                            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            try {
                                val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                                startActivity(intent)
                                result.success(true)
                            } catch (fallbackEx: Exception) {
                                result.error("ERROR", fallbackEx.message, null)
                            }
                        }
                    } else {
                        result.success(true)
                    }
                }

                "saveServerConfig" -> {
                    val token = call.argument<String>("token")
                    val backendUrl = call.argument<String>("backendUrl")
                    val prefs = getSharedPreferences(KharchNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
                    val editor = prefs.edit()
                    if (token != null) editor.putString(KharchNotificationListenerService.KEY_AUTH_TOKEN, token)
                    if (backendUrl != null) editor.putString(KharchNotificationListenerService.KEY_BACKEND_URL, backendUrl)
                    editor.apply()
                    result.success(true)
                }

                "flushPendingNotifications" -> {
                    NotificationSyncWorker.enqueueFlush(applicationContext)
                    result.success(true)
                }

                "getLocalEvents" -> {
                    result.success(NotificationSyncWorker.getLocalEventsJson(applicationContext))
                }

                "removePendingEvent" -> {
                    val key = call.argument<String>("idempotencyKey") ?: ""
                    NotificationSyncWorker.removePendingEvent(applicationContext, key)
                    result.success(true)
                }


                "launchApp" -> {
                    val pkg = call.argument<String>("packageName")
                    if (pkg.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
                        if (launchIntent != null) {
                            launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(launchIntent)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                }

                "getInstalledUpiApps" -> {
                    try {
                        val queryUris = listOf(
                            "upi://pay?pa=demo@upi&pn=Demo&cu=INR",
                            "upi://pay",
                            "tez://upi/pay",
                            "phonepe://pay",
                            "paytmmp://pay"
                        )
                        val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            PackageManager.MATCH_ALL
                        } else {
                            0
                        }
                        val discovered = LinkedHashMap<String, HashMap<String, String>>()
                        for (rawUri in queryUris) {
                            val queryIntent = Intent(Intent.ACTION_VIEW, Uri.parse(rawUri))
                            val resolveInfos = try {
                                packageManager.queryIntentActivities(queryIntent, flags)
                            } catch (_: Exception) {
                                emptyList()
                            }
                            for (info in resolveInfos) {
                                val pkg = info.activityInfo?.packageName ?: continue
                                if (pkg == context.packageName || discovered.containsKey(pkg)) continue
                                val label = info.loadLabel(packageManager)?.toString() ?: pkg
                                val entry = hashMapOf(
                                    "name" to label,
                                    "packageName" to pkg,
                                    "icon" to (loadAppIconBase64(pkg, info) ?: "")
                                )
                                discovered[pkg] = entry
                            }
                        }
                        val apps = discovered.values.sortedBy { (it["name"] ?: "").lowercase() }
                        result.success(apps)
                    } catch (e: Exception) {
                        result.success(emptyList<Map<String, String>>())
                    }
                }

                "launchUpiPayment" -> {
                    val uriStr = call.argument<String>("uri")
                    val pkg = call.argument<String>("packageName")
                    if (uriStr.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        try {
                            val upiIntent = Intent(Intent.ACTION_VIEW, Uri.parse(uriStr)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                if (!pkg.isNullOrBlank()) setPackage(pkg)
                            }
                            startActivity(upiIntent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                }

                "launchUpiChooser" -> {
                    val uriStr = call.argument<String>("uri")
                    if (uriStr.isNullOrBlank()) {
                        result.success(false)
                    } else {
                        try {
                            val upiIntent = Intent(Intent.ACTION_VIEW, Uri.parse(uriStr))
                            val chooser = Intent.createChooser(upiIntent, "Pay with UPI").apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(chooser)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                }

                "scanQrCode" -> {
                    val options = GmsBarcodeScannerOptions.Builder()
                        .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
                        .enableAutoZoom()
                        .build()
                    val scanner = GmsBarcodeScanning.getClient(this, options)
                    scanner.startScan()
                        .addOnSuccessListener { barcode ->
                            result.success(barcode.rawValue)
                        }
                        .addOnCanceledListener {
                            result.success(null)
                        }
                        .addOnFailureListener { e ->
                            result.error("SCAN_ERROR", e.message, null)
                        }
                }

                "getPipelineDebugStatus" -> {
                    val prefs = getSharedPreferences(KharchNotificationListenerService.PREFS_NAME, Context.MODE_PRIVATE)
                    val token = prefs.getString(KharchNotificationListenerService.KEY_AUTH_TOKEN, null)
                    val status = hashMapOf<String, Any?>(
                        "service_connected" to prefs.getBoolean(KharchNotificationListenerService.KEY_SERVICE_CONNECTED, false),
                        "service_connected_at" to prefs.getLong(KharchNotificationListenerService.KEY_SERVICE_CONNECTED_AT, 0L),
                        "last_notification_seen_at" to prefs.getLong(KharchNotificationListenerService.KEY_LAST_NOTIFICATION_SEEN_AT, 0L),
                        "last_captured_package" to prefs.getString(KharchNotificationListenerService.KEY_LAST_CAPTURED_PACKAGE, null),
                        "last_capture_at" to prefs.getLong(KharchNotificationListenerService.KEY_LAST_CAPTURE_AT, 0L),
                        "last_sms_seen_at" to prefs.getLong(KharchNotificationListenerService.KEY_LAST_SMS_SEEN_AT, 0L),
                        "last_sms_sender" to prefs.getString(KharchNotificationListenerService.KEY_LAST_SMS_SENDER, null),
                        "last_sync_status" to prefs.getString(KharchNotificationListenerService.KEY_LAST_SYNC_STATUS, "IDLE"),
                        "last_sync_timestamp" to prefs.getLong(KharchNotificationListenerService.KEY_LAST_SYNC_TIMESTAMP, 0L),
                        "pending_queue_count" to NotificationSyncWorker.getPendingCount(applicationContext),
                        "local_events_count" to NotificationSyncWorker.getLocalEventCount(applicationContext),
                        "notification_listener_granted" to NotificationManagerCompat
                            .getEnabledListenerPackages(context)
                            .contains(context.packageName),
                        "sms_permission" to hasSmsPermission(),
                        "notification_permission" to hasPostNotificationPermission(),
                        "has_auth_token" to !token.isNullOrBlank(),
                        "backend_url" to prefs.getString(KharchNotificationListenerService.KEY_BACKEND_URL, "https://kharch2026.vercel.app")
                    )
                    result.success(status)
                }

                else -> result.notImplemented()
            }
        }
    }
}
