import 'dart:convert';
import 'package:flutter/services.dart';

class NativeBridge {
  static const MethodChannel _channel = MethodChannel('com.kharch.companion/bridge');

  /// Check whether the Notification Listener permission is granted
  static Future<bool> isNotificationListenerGranted() async {
    try {
      final bool? granted = await _channel.invokeMethod<bool>('isNotificationListenerGranted');
      return granted ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Check whether the runtime RECEIVE_SMS permission is granted
  static Future<bool> isSmsPermissionGranted() async {
    try {
      final bool? granted = await _channel.invokeMethod<bool>('isSmsPermissionGranted');
      return granted ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Check whether Android 13+ POST_NOTIFICATIONS permission is granted
  static Future<bool> isNotificationPermissionGranted() async {
    try {
      final bool? granted =
          await _channel.invokeMethod<bool>('isNotificationPermissionGranted');
      return granted ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Request runtime permissions needed for auto-track (SMS + notifications).
  /// Returns the updated status map from Android.
  static Future<Map<String, bool>> requestAutoTrackPermissions() async {
    try {
      final Map<dynamic, dynamic>? res =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('requestAutoTrackPermissions');
      if (res == null) return {};
      return res.map((k, v) => MapEntry(k.toString(), v == true));
    } on PlatformException {
      return {};
    }
  }

  /// Read the full on-device captured payment event history from native storage
  static Future<List<Map<String, dynamic>>> getLocalEvents() async {
    try {
      final String? raw = await _channel.invokeMethod<String>('getLocalEvents');
      if (raw == null || raw.isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    } on PlatformException {
      return [];
    } catch (_) {
      return [];
    }
  }

  /// Remove an already-handled event from the native upload queue
  static Future<void> removePendingEvent(String idempotencyKey) async {
    try {
      await _channel.invokeMethod('removePendingEvent', {
        'idempotencyKey': idempotencyKey,
      });
    } on PlatformException {
      // Ignored on non-Android
    }
  }

  /// Launch Android Notification Access settings screen
  static Future<bool> openNotificationSettings() async {
    try {
      final bool? opened = await _channel.invokeMethod<bool>('openNotificationSettings');
      return opened ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Open OEM auto-start / background-activity settings (falls back to app info)
  static Future<bool> openAutoStartSettings() async {
    try {
      final bool? opened = await _channel.invokeMethod<bool>('openAutoStartSettings');
      return opened ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Launch Android App Info settings (for Android 13+ Allow Restricted Settings)
  static Future<bool> openAppInfoSettings() async {
    try {
      final bool? opened = await _channel.invokeMethod<bool>('openAppInfoSettings');
      return opened ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Check whether battery optimization is ignored for Kharch
  static Future<bool> isBatteryOptimizationIgnored() async {
    try {
      final bool? ignored = await _channel.invokeMethod<bool>('isBatteryOptimizationIgnored');
      return ignored ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Request exemption from battery optimization
  static Future<bool> requestBatteryOptimization() async {
    try {
      final bool? res = await _channel.invokeMethod<bool>('requestBatteryOptimization');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Store Bearer JWT or DeviceToken and backend URL into Native SharedPreferences
  /// so background notification listener can sync even when Flutter is closed
  static Future<void> saveServerConfig(String token, String backendUrl) async {
    try {
      await _channel.invokeMethod('saveServerConfig', {
        'token': token,
        'backendUrl': backendUrl,
      });
    } on PlatformException {
      // Ignored on non-Android or if channel is unavailable
    }
  }

  /// Trigger WorkManager to flush any queued notifications immediately
  static Future<bool> flushPendingNotifications() async {
    try {
      final bool? res = await _channel.invokeMethod<bool>('flushPendingNotifications');
      return res ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Launch a clean UPI payment intent in a specific installed UPI app
  static Future<bool> launchUpiPayment(
    String uri, {
    String? packageName,
  }) async {
    try {
      final bool? launched = await _channel.invokeMethod<bool>('launchUpiPayment', {
        'uri': uri,
        'packageName': packageName,
      });
      return launched ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Launch Android UPI app chooser for a upi:// URI
  static Future<bool> launchUpiChooser(String uri) async {
    try {
      final bool? launched = await _channel.invokeMethod<bool>('launchUpiChooser', {
        'uri': uri,
      });
      return launched ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Dynamically scan all installed UPI payment apps on the device
  static Future<List<Map<String, String>>> getInstalledUpiApps() async {
    try {
      final List<dynamic>? raw =
          await _channel.invokeMethod<List<dynamic>>('getInstalledUpiApps');
      if (raw == null) return [];
      return raw
          .whereType<Map>()
          .map((m) => {
                'name': (m['name'] ?? '').toString(),
                'packageName': (m['packageName'] ?? '').toString(),
                'icon': (m['icon'] ?? '').toString(),
              })
          .where((m) => m['packageName']!.isNotEmpty)
          .toList();
    } on PlatformException {
      return [];
    }
  }

  /// Launch a UPI app directly by package name (avoids P2P upi:// security blocks)
  static Future<bool> launchApp(String packageName) async {
    try {
      final bool? launched = await _channel.invokeMethod<bool>('launchApp', {
        'packageName': packageName,
      });
      return launched ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Launch Google Play Services Code Scanner (0 MB bundled ML weight)
  static Future<String?> scanQrCode() async {
    try {
      return await _channel.invokeMethod<String>('scanQrCode');
    } on PlatformException {
      return null;
    }
  }

  /// Read pipeline diagnostic state from native SharedPreferences
  static Future<Map<String, dynamic>> getPipelineDebugStatus() async {
    try {
      final Map<dynamic, dynamic>? res =
          await _channel.invokeMethod<Map<dynamic, dynamic>>('getPipelineDebugStatus');
      if (res == null) return {};
      return Map<String, dynamic>.from(res);
    } on PlatformException {
      return {};
    }
  }
}
