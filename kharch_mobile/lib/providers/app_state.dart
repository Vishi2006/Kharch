import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../data/local_db.dart';
import '../services/api_service.dart';
import '../services/native_bridge.dart';
import '../services/sync_engine.dart';

class AppState extends ChangeNotifier with WidgetsBindingObserver {
  final ApiService _api = ApiService.instance;

  // Google OAuth Client IDs (Supporting Web App Client ID & fallback)
  static const String webClientId1 = '804504560516-0g5l1kbk9qr0lpgps8aq4t2ji7q3mkit.apps.googleusercontent.com';
  static const String webClientId2 = '804504560516-4bggeumofelo18bbn7stct4lnama7otn.apps.googleusercontent.com';

  GoogleSignIn _googleSignIn = GoogleSignIn(
    serverClientId: webClientId1,
    scopes: ['email', 'profile'],
  );

  bool _isInitialized = false;
  bool _isLoading = false;
  Map<String, dynamic>? _user;
  List<Map<String, dynamic>> _spaces = [];
  Map<String, dynamic>? _activeSpace;
  Map<String, dynamic>? _dashboardData;
  Map<String, dynamic>? _inboxData;
  Map<String, dynamic>? _summaryData;
  Map<String, dynamic>? _analyticsData;
  bool _isAnalyticsLoading = false;
  List<Map<String, dynamic>> _titles = [];

  // Background permission & pipeline states
  bool _isNotificationListenerGranted = false;
  bool _isSmsPermissionGranted = false;
  bool _isNotificationPermissionGranted = false;
  bool _isBatteryOptimizationIgnored = false;
  Map<String, dynamic> _pipelineStatus = {};
  List<Map<String, dynamic>> _localNotifications = [];
  ThemeMode _themeMode = ThemeMode.system;
  Timer? _foregroundSyncTimer;
  bool _lifecycleObserverAttached = false;
  bool _isAutoLogging = false;
  int _autoLogWatermarkMs = 0;

  bool get isInitialized => _isInitialized;
  bool get isLoading => _isLoading;
  bool get isAuthenticated => _user != null && _api.token != null;
  Map<String, dynamic>? get user => _user;
  List<Map<String, dynamic>> get spaces => _spaces;
  Map<String, dynamic>? get activeSpace => _activeSpace;
  Map<String, dynamic>? get dashboardData => _dashboardData;
  Map<String, dynamic>? get inboxData => _inboxData;
  Map<String, dynamic>? get summaryData => _summaryData;
  Map<String, dynamic>? get analyticsData => _analyticsData;
  bool get isAnalyticsLoading => _isAnalyticsLoading;
  List<Map<String, dynamic>> get titles => _titles;
  bool get isNotificationListenerGranted => _isNotificationListenerGranted;
  bool get isSmsPermissionGranted => _isSmsPermissionGranted;
  bool get isNotificationPermissionGranted => _isNotificationPermissionGranted;
  bool get isBatteryOptimizationIgnored => _isBatteryOptimizationIgnored;
  Map<String, dynamic> get pipelineStatus => _pipelineStatus;
  List<Map<String, dynamic>> get localNotifications => _localNotifications;
  ThemeMode get themeMode => _themeMode;

  @override
  void dispose() {
    _foregroundSyncTimer?.cancel();
    if (_lifecycleObserverAttached) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      checkNativePermissions();
      syncNativeEventsToLocalCache();
      if (isAuthenticated) {
        SyncEngine.instance.flushOutbox();
        NativeBridge.flushPendingNotifications();
        refreshDashboard();
        refreshInbox();
        fetchAnalytics();
        _refreshAfterBackgroundSync();
      }
      _startForegroundSync();
    } else {
      _foregroundSyncTimer?.cancel();
      _foregroundSyncTimer = null;
    }
  }

  Future<void> _refreshAfterBackgroundSync() async {
    await Future.delayed(const Duration(milliseconds: 1800));
    if (!isAuthenticated) return;
    await refreshDashboard();
    await refreshInbox();
    await fetchAnalytics();
  }

  /// Pulls server-side auto-logged/dismissed notification keys and removes the
  /// matching on-device pending rows so auto-detected transactions never linger
  /// in Inbox or local cache.
  Future<void> syncServerHandledNotifications() async {
    if (_api.token == null || _api.token!.isEmpty) return;
    if (_localNotifications.isEmpty) return;
    final res = await _api.get('/api/notifications?limit=100');
    if (res['error'] != null) return;
    final events = res['events'];
    if (events is! List) return;

    bool changed = false;
    for (final raw in events) {
      if (raw is! Map) continue;
      final key = raw['idempotencyKey']?.toString() ?? '';
      final status = raw['status']?.toString().toUpperCase() ?? '';
      if (key.isEmpty) continue;
      if (status == 'LINKED') {
        final n = await LocalDb.instance.markNotificationConverted(key);
        if (n > 0) {
          await NativeBridge.removePendingEvent(key);
          changed = true;
        }
      } else if (status == 'DISMISSED') {
        final n = await LocalDb.instance.markNotificationDismissed(key);
        if (n > 0) {
          await NativeBridge.removePendingEvent(key);
          changed = true;
        }
      }
    }
    if (changed) {
      await syncNativeEventsToLocalCache();
    }
  }

  void _startForegroundSync() {
    _foregroundSyncTimer?.cancel();
    _foregroundSyncTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => syncNativeEventsToLocalCache(),
    );
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('theme_mode', mode.name);
  }

  Future<void> init() async {
    _isLoading = true;
    notifyListeners();

    if (!_lifecycleObserverAttached) {
      WidgetsBinding.instance.addObserver(this);
      _lifecycleObserverAttached = true;
    }

    final prefs = await SharedPreferences.getInstance();
    final savedWatermark = prefs.getInt('kharch_auto_log_watermark_ms');
    if (savedWatermark == null || savedWatermark <= 0) {
      _autoLogWatermarkMs = DateTime.now().millisecondsSinceEpoch;
      await prefs.setInt('kharch_auto_log_watermark_ms', _autoLogWatermarkMs);
    } else {
      _autoLogWatermarkMs = savedWatermark;
    }

    await _api.init();
    await LocalDb.instance.database;
    await syncNativeEventsToLocalCache();
    SyncEngine.instance.flushOutbox();
    await checkNativePermissions();
    _startForegroundSync();

    final savedTheme = prefs.getString('theme_mode');
    if (savedTheme != null) {
      _themeMode = ThemeMode.values.firstWhere(
        (m) => m.name == savedTheme,
        orElse: () => ThemeMode.system,
      );
    }
    final cachedUserJson = prefs.getString('cached_user');
    if (cachedUserJson != null) {
      try {
        _user = jsonDecode(cachedUserJson);
      } catch (_) {}
    }

    if (_api.token != null) {
      await fetchUserData();
    }

    _isInitialized = true;
    _isLoading = false;
    notifyListeners();
  }

  Future<void> checkNativePermissions() async {
    _isNotificationListenerGranted = await NativeBridge.isNotificationListenerGranted();
    _isSmsPermissionGranted = await NativeBridge.isSmsPermissionGranted();
    _isNotificationPermissionGranted = await NativeBridge.isNotificationPermissionGranted();
    _isBatteryOptimizationIgnored = await NativeBridge.isBatteryOptimizationIgnored();
    _pipelineStatus = await NativeBridge.getPipelineDebugStatus();
    notifyListeners();
  }

  void _removeInboxItemByKey(String key) {
    if (_inboxData == null || key.isEmpty) return;
    bool matches(dynamic x) {
      if (x is! Map) return false;
      return x['idempotencyKey']?.toString() == key ||
          x['_id']?.toString() == key ||
          x['notificationId']?.toString() == key;
    }

    if (_inboxData!['unmatchedEvents'] is List) {
      (_inboxData!['unmatchedEvents'] as List).removeWhere(matches);
    }
    if (_inboxData!['mediumMatches'] is List) {
      (_inboxData!['mediumMatches'] as List).removeWhere(
        (m) => m is Map && (matches(m['event']) || matches(m['suggestedAttempt'])),
      );
    }
    if (_inboxData!['unknownAttempts'] is List) {
      (_inboxData!['unknownAttempts'] as List).removeWhere(matches);
    }
    final mm = (_inboxData!['mediumMatches'] as List?)?.length ?? 0;
    final ue = (_inboxData!['unmatchedEvents'] as List?)?.length ?? 0;
    final ua = (_inboxData!['unknownAttempts'] as List?)?.length ?? 0;
    _inboxData!['unreadCount'] = mm + ue + ua;
    notifyListeners();
  }

  Future<void> _markLocalNotificationHandled(
    String? idempotencyKey, {
    required bool converted,
  }) async {
    final key = idempotencyKey?.trim() ?? '';
    if (key.isEmpty) return;
    await NativeBridge.removePendingEvent(key);
    if (converted) {
      await LocalDb.instance.markNotificationConverted(key);
    } else {
      await LocalDb.instance.markNotificationDismissed(key);
    }
    _removeInboxItemByKey(key);
    await syncNativeEventsToLocalCache();
  }

  Future<void> requestAutoTrackPermissions() async {
    await NativeBridge.requestAutoTrackPermissions();
    await checkNativePermissions();
    await syncNativeEventsToLocalCache();
  }

  Future<void> openNotificationSettings() async {
    await NativeBridge.openNotificationSettings();
    await Future.delayed(const Duration(seconds: 1));
    await checkNativePermissions();
    await syncNativeEventsToLocalCache();
  }

  Future<void> requestBatteryOptimization() async {
    await NativeBridge.requestBatteryOptimization();
    await Future.delayed(const Duration(seconds: 1));
    await checkNativePermissions();
  }

  /// Pulls on-device captured payment events from the native listener/SMS
  /// pipeline and persists them into the SQLite cache. Works fully offline.
  Future<void> syncNativeEventsToLocalCache() async {
    try {
      final events = await NativeBridge.getLocalEvents();
      if (events.isNotEmpty) {
        await LocalDb.instance.upsertNotificationEvents(events);
      }
      await _autoLogLocalNotifications();
      final cached = await LocalDb.instance.getCachedNotifications(limit: 100);
      final unchanged = cached.length == _localNotifications.length &&
          (cached.isEmpty ||
              cached.first['idempotencyKey'] ==
                  _localNotifications.first['idempotencyKey']);
      if (!unchanged) {
        _localNotifications = cached;
        notifyListeners();
      }
    } catch (_) {
      // Keep previously cached notifications if native bridge is unavailable.
    }
  }

  String _autoTitleForNotification(Map<String, dynamic> n) {
    final cp = (n['counterparty'] ?? '').toString().trim();
    final text = '$cp ${n['rawText'] ?? ''}'.toLowerCase();
    final isCredit = (n['type'] ?? '').toString().toUpperCase() == 'CREDIT' ||
        (n['txnKind'] ?? '').toString().toUpperCase() == 'INCOME';
    final kind = (n['txnKind'] ?? '').toString().toUpperCase();

    final rules = <List<Object>>[
      [RegExp(r'swiggy|zomato|blinkit|zepto|instamart|dominos|pizza|restaurant|food|cafe|chai|tea|bakery'), 'Food'],
      [RegExp(r'bigbasket|dmart|grocery|groceries|reliance fresh|supermarket'), 'Groceries'],
      [RegExp(r'uber|ola|rapido|metro|bus|train|irctc|flight|petrol|fuel|diesel|fastag|toll'), 'Transportation'],
      [RegExp(r'amazon|flipkart|myntra|ajio|meesho|shopping|mall'), 'Shopping'],
      [RegExp(r'rent|landlord'), 'Rent'],
      [RegExp(r'electricity|water bill|gas bill|broadband|wifi|recharge|bill|bescom|jio|airtel|vodafone|bsnl'), 'Bills'],
      [RegExp(r'netflix|spotify|prime video|hotstar|youtube|subscription'), 'Subscriptions'],
      [RegExp(r'pharmacy|medical|hospital|clinic|doctor|medicine|apollo|pharmeasy'), 'Healthcare'],
      [RegExp(r'groww|zerodha|mutual fund|\bsip\b|nps|ppf|kuvera|indmoney|upstox'), 'Mutual Funds'],
    ];

    for (final rule in rules) {
      if ((rule[0] as RegExp).hasMatch(text)) return rule[1] as String;
    }
    if (isCredit) {
      if (RegExp(r'salary|payroll|stipend').hasMatch(text)) return 'Salary';
      return cp.isNotEmpty && cp.toLowerCase() != 'unknown counterparty' ? cp : 'Income';
    }
    if (kind == 'INVESTMENT') return 'Investments';
    if (cp.isNotEmpty && cp.toLowerCase() != 'unknown counterparty') return cp;
    return (n['sourceApp'] ?? '').toString().startsWith('sms:')
        ? 'Bank Transaction'
        : 'UPI Payment';
  }

  String _autoImportanceForNotification(Map<String, dynamic> n) {
    final text = '${n['counterparty'] ?? ''} ${n['rawText'] ?? ''}'.toLowerCase();
    if (RegExp(r'rent|electricity|water bill|gas bill|bill|grocery|groceries|fuel|petrol|medical|hospital|pharmacy|health').hasMatch(text)) {
      return 'essential';
    }
    if (RegExp(r'netflix|spotify|prime video|hotstar|subscription|game|movie|chai|snack').hasMatch(text)) {
      return 'low_value';
    }
    return 'moderate';
  }

  /// Auto-detects captured payment notifications/SMS and logs them as normal
  /// transactions immediately (online or offline via outbox). No Inbox step.
  Future<void> _autoLogLocalNotifications() async {
    if (_isAutoLogging) return;
    if (_activeSpace == null || _api.token == null || _api.token!.isEmpty) return;
    if (_autoLogWatermarkMs <= 0) return;

    _isAutoLogging = true;
    try {
      final pending = await LocalDb.instance.getCachedNotifications(limit: 100);
      if (pending.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();

      Map<String, dynamic>? qrMeta;
      final qrRaw = prefs.getString('kharch_pending_qr_payment');
      if (qrRaw != null && qrRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(qrRaw);
          if (decoded is Map) qrMeta = Map<String, dynamic>.from(decoded);
        } catch (_) {}
      }

      for (final n in pending) {
        final key = n['idempotencyKey']?.toString() ?? '';
        if (key.isEmpty) continue;
        final dateMs = (n['dateMs'] as num?)?.toInt() ?? 0;
        if (dateMs < _autoLogWatermarkMs) continue;

        final amount = (n['amount'] as num?)?.toDouble() ?? 0.0;
        if (amount <= 0) continue;

        final rawType = (n['type'] ?? 'DEBIT').toString().toUpperCase();
        final kind = (n['txnKind'] ?? '').toString().toUpperCase();
        final txType = (rawType == 'CREDIT' || kind == 'INCOME')
            ? 'income'
            : (kind == 'INVESTMENT' ? 'investment' : 'expense');

        final duplicate = await LocalDb.instance.hasRecentTransaction(
          amount: amount,
          type: txType,
          dateMs: dateMs,
          windowMs: 90000,
        );

        if (!duplicate) {
          Map<String, dynamic>? meta;
          if (qrMeta != null) {
            final metaAmount = (qrMeta['amount'] as num?)?.toDouble() ?? 0.0;
            final createdAt = (qrMeta['createdAtMs'] as num?)?.toInt() ?? 0;
            final withinTime = createdAt > 0 &&
                dateMs >= createdAt - 5 * 60 * 1000 &&
                dateMs <= createdAt + 30 * 60 * 1000;
            if ((metaAmount - amount).abs() < 0.01 && withinTime) {
              meta = qrMeta;
            }
          }

          final title = (meta?['title']?.toString().isNotEmpty == true)
              ? meta!['title'].toString()
              : _autoTitleForNotification(n);
          final importance = meta?['importance']?.toString().isNotEmpty == true
              ? meta!['importance'].toString()
              : _autoImportanceForNotification(n);
          final cp = (n['counterparty'] ?? '').toString();
          final noteParts = <String>[
            if (meta?['note']?.toString().trim().isNotEmpty == true)
              meta!['note'].toString().trim(),
            if (cp.isNotEmpty && cp.toLowerCase() != 'unknown counterparty') cp,
            'Auto-detected',
          ];

          await addTransaction(
            amount: amount,
            title: title,
            type: txType,
            importance: txType == 'expense' ? importance : null,
            date: DateTime.fromMillisecondsSinceEpoch(dateMs).toIso8601String(),
            note: noteParts.join(' • '),
          );

          if (meta != null) {
            await prefs.remove('kharch_pending_qr_payment');
            qrMeta = null;
          }
        }

        await NativeBridge.removePendingEvent(key);
        await LocalDb.instance.markNotificationConverted(key);
        _removeInboxItemByKey(key);
      }
    } catch (_) {
      // Never block UI on auto-log failure; remaining captures stay in Inbox.
    } finally {
      _isAutoLogging = false;
    }
  }

  Future<bool> convertLocalNotificationToTransaction({
    required String idempotencyKey,
    required String title,
    required String importance,
    String? category,
    String? note,
  }) async {
    Map<String, dynamic>? item;
    for (final n in _localNotifications) {
      if (n['idempotencyKey']?.toString() == idempotencyKey) {
        item = n;
        break;
      }
    }
    if (item == null) return false;

    final isCredit = item['type']?.toString().toUpperCase() == 'CREDIT';
    final amount = (item['amount'] as num?)?.toDouble() ?? 0.0;
    if (amount <= 0) return false;

    final dateMs = item['dateMs'] is int ? item['dateMs'] as int : null;
    final ok = await addTransaction(
      amount: amount,
      title: title,
      type: isCredit ? 'income' : 'expense',
      importance: isCredit ? null : importance,
      date: dateMs != null
          ? DateTime.fromMillisecondsSinceEpoch(dateMs).toIso8601String()
          : null,
      note: (note != null && note.trim().isNotEmpty) ? note.trim() : item['rawText']?.toString(),
    );
    if (ok) {
      await _markLocalNotificationHandled(idempotencyKey, converted: true);
      // If this event already reached the server, mark it handled there too so it
      // never reappears as a duplicate inbox item after the next refresh.
      if (_api.token != null) {
        try {
          await _api.post('/api/inbox/dismiss', {
            'id': idempotencyKey,
            'itemId': idempotencyKey,
          });
          await refreshInbox();
        } catch (_) {}
      }
    }
    return ok;
  }

  Future<bool> dismissLocalNotification(String idempotencyKey) async {
    await _markLocalNotificationHandled(idempotencyKey, converted: false);
    if (_api.token != null) {
      try {
        await _api.post('/api/inbox/dismiss', {
          'id': idempotencyKey,
          'itemId': idempotencyKey,
        });
        await refreshInbox();
      } catch (_) {}
    }
    return true;
  }

  /// Trigger Native / Web Google Sign-In with automatic client ID and fallback resolution
  Future<Map<String, dynamic>> signInWithGoogle() async {
    _isLoading = true;
    notifyListeners();

    final clientIdsToTry = [
      const String.fromEnvironment('GOOGLE_CLIENT_ID', defaultValue: webClientId1),
      webClientId2,
      null, // null attempts native Android sign-in without serverClientId
    ];

    Object? lastError;

    for (final cid in clientIdsToTry) {
      try {
        _googleSignIn = GoogleSignIn(
          serverClientId: cid,
          scopes: ['email', 'profile'],
        );

        try {
          await _googleSignIn.signOut();
        } catch (_) {}

        final GoogleSignInAccount? account = await _googleSignIn.signIn();
        if (account == null) {
          _isLoading = false;
          notifyListeners();
          return {'success': false, 'error': 'Sign-in cancelled'};
        }

        final GoogleSignInAuthentication auth = await account.authentication;
        final String? tokenToSend = auth.idToken ?? auth.accessToken;

        if (tokenToSend == null) {
          continue;
        }

        // Send Google credential to backend API
        final res = await _api.post('/api/auth/google', {'credential': tokenToSend});

        if (res['token'] != null) {
          final token = res['token'] as String;
          await _api.setToken(token);

          if (res['user'] != null) {
            _user = Map<String, dynamic>.from(res['user']);
            final prefs = await SharedPreferences.getInstance();
            await prefs.setString('cached_user', jsonEncode(_user));
          }

          await fetchUserData();
          _isLoading = false;
          notifyListeners();
          return {'success': true};
        }

        if (res['error'] != null) {
          _isLoading = false;
          notifyListeners();
          return {'success': false, 'error': res['error']};
        }
      } catch (e) {
        lastError = e;
        final errStr = e.toString();
        if (errStr.contains('sign_in_canceled') || errStr.contains('canceled')) {
          _isLoading = false;
          notifyListeners();
          return {'success': false, 'error': 'Sign-in cancelled'};
        }
        // If error occurred with this client ID, loop to try next
        continue;
      }
    }

    _isLoading = false;
    notifyListeners();

    final errString = lastError?.toString() ?? 'Unknown error';
    final isApi10 = errString.contains('ApiException: 10') || errString.contains('DEVELOPER_ERROR');

    return {
      'success': false,
      'isApi10': isApi10,
      'error': isApi10
          ? 'Google Sign-in failed (ApiException: 10). Missing SHA-1 in Google Cloud Console.'
          : 'Google Sign-in failed: $errString',
    };
  }

  Future<void> logout() async {
    try {
      await _googleSignIn.signOut();
      await _api.post('/api/auth/logout', {});
    } catch (_) {}

    await _api.setToken(null);
    _user = null;
    _spaces = [];
    _activeSpace = null;
    _dashboardData = null;
    _inboxData = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('cached_user');
    notifyListeners();
  }

  Future<void> fetchUserData() async {
    final meRes = await _api.get('/api/auth/me');
    if (meRes['user'] != null) {
      _user = Map<String, dynamic>.from(meRes['user']);
    }

    await fetchSpaces();

    if (_activeSpace == null && _spaces.isNotEmpty) {
      final defaultSpaceId = meRes['defaultSpaceId'];
      _activeSpace = _spaces.firstWhere(
        (s) => s['_id'] == defaultSpaceId,
        orElse: () => _spaces.first,
      );
    }

    if (_activeSpace != null) {
      await syncNativeEventsToLocalCache();
      await refreshDashboard();
      await refreshInbox();
      await fetchAnalytics();
      await fetchTitles();
    }
    notifyListeners();
  }

  Future<void> fetchSpaces() async {
    final res = await _api.get('/api/spaces');
    if (res['data'] is List) {
      _spaces = List<Map<String, dynamic>>.from(res['data']);
    } else if (res['spaces'] is List) {
      _spaces = List<Map<String, dynamic>>.from(res['spaces']);
    }

    if (_activeSpace != null) {
      final match = _spaces.where((s) => s['_id'] == _activeSpace!['_id']).toList();
      if (match.isNotEmpty) {
        _activeSpace = match.first;
      }
    }
    notifyListeners();
  }

  void switchSpace(Map<String, dynamic> space) {
    _activeSpace = space;
    notifyListeners();
    refreshDashboard();
    refreshSummary();
    fetchAnalytics();
    fetchTitles();
  }

  Future<bool> createSpace(String name) async {
    final res = await _api.post('/api/spaces', {'name': name});
    if (res['error'] == null) {
      await fetchSpaces();
      return true;
    }
    return false;
  }

  Future<bool> renameSpace(String spaceId, String newName) async {
    final res = await _api.put('/api/spaces/$spaceId', {'name': newName});
    if (res['error'] == null) {
      await fetchSpaces();
      return true;
    }
    return false;
  }

  Future<bool> deleteSpace(String spaceId) async {
    final res = await _api.delete('/api/spaces/$spaceId');
    if (res['error'] == null) {
      await fetchSpaces();
      if (_activeSpace?['_id'] == spaceId && _spaces.isNotEmpty) {
        _activeSpace = _spaces.first;
        await refreshDashboard();
      }
      return true;
    }
    return false;
  }

  Future<void> refreshDashboard() async {
    if (_activeSpace == null) return;
    final spaceId = _activeSpace!['_id'];
    const tz = 'UTC';

    final res = await _api.get('/api/transactions/dashboard?spaceId=$spaceId&timezone=$tz');
    if (res['error'] == null) {
      _dashboardData = res;
      notifyListeners();
    }
  }

  Future<void> fetchAnalytics([String period = 'month']) async {
    if (_activeSpace == null) return;
    _isAnalyticsLoading = true;
    notifyListeners();

    final spaceId = _activeSpace!['_id'];
    final res = await _api.get('/api/transactions/analytics?spaceId=$spaceId&period=$period&timezone=UTC');
    if (res['error'] == null) {
      _analyticsData = res;
    }
    _isAnalyticsLoading = false;
    notifyListeners();
  }

  Future<void> fetchTitles([String? query]) async {
    if (_activeSpace == null) return;
    final spaceId = _activeSpace!['_id'];
    final q = query != null && query.isNotEmpty ? '&q=$query' : '';
    final res = await _api.get('/api/titles?spaceId=$spaceId$q');
    if (res['data'] is List) {
      _titles = List<Map<String, dynamic>>.from(res['data']);
      notifyListeners();
    } else if (res['titles'] is List) {
      _titles = List<Map<String, dynamic>>.from(res['titles']);
      notifyListeners();
    }
  }

  Future<bool> addTransaction({
    required double amount,
    required String title,
    required String type,
    String? importance,
    String? date,
    String? note,
  }) async {
    if (_activeSpace == null) return false;

    final nowIso = date ?? DateTime.now().toIso8601String();
    final localId = 'local_${DateTime.now().microsecondsSinceEpoch}';
    final body = {
      'spaceId': _activeSpace!['_id'],
      'amount': amount,
      'title': title,
      'type': type,
      'importance': type == 'expense' ? (importance ?? 'essential') : null,
      'date': nowIso,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    };

    // Optimistic local-first write (0ms offline-capable)
    await LocalDb.instance.upsertTransaction({
      '_id': localId,
      ...body,
    });
    await LocalDb.instance.enqueueOutboxEvent(
      eventId: localId,
      eventType: 'ADD_TXN',
      payload: body,
    );
    notifyListeners();

    final synced = await SyncEngine.instance.flushOutbox();
    if (synced > 0) {
      await refreshDashboard();
      await fetchAnalytics();
      await fetchTitles();
    }
    return true;
  }

  Future<void> refreshInbox() async {
    final res = await _api.get('/api/inbox');
    if (res['error'] == null) {
      // Clean any server-side inbox copy of notifications that were already
      // auto-logged/handled locally (works even with older backend versions).
      try {
        final handled = await LocalDb.instance.getHandledNotificationKeys();
        if (handled.isNotEmpty) {
          final idsToDismiss = <String>[];

          if (res['unmatchedEvents'] is List) {
            final kept = <dynamic>[];
            for (final ev in res['unmatchedEvents'] as List) {
              final key = (ev is Map) ? ev['idempotencyKey']?.toString() : null;
              if (key != null && handled.contains(key)) {
                final id = (ev['_id'] ?? ev['notificationId'])?.toString();
                if (id != null && id.isNotEmpty) idsToDismiss.add(id);
              } else {
                kept.add(ev);
              }
            }
            res['unmatchedEvents'] = kept;
          }

          if (res['mediumMatches'] is List) {
            final kept = <dynamic>[];
            for (final match in res['mediumMatches'] as List) {
              final ev = (match is Map) ? match['event'] : null;
              final key = (ev is Map) ? ev['idempotencyKey']?.toString() : null;
              if (key != null && handled.contains(key)) {
                final id = (ev['_id'] ?? ev['notificationId'])?.toString();
                if (id != null && id.isNotEmpty) idsToDismiss.add(id);
              } else {
                kept.add(match);
              }
            }
            res['mediumMatches'] = kept;
          }

          final mm = (res['mediumMatches'] as List?)?.length ?? 0;
          final ue = (res['unmatchedEvents'] as List?)?.length ?? 0;
          final ua = (res['unknownAttempts'] as List?)?.length ?? 0;
          res['unreadCount'] = mm + ue + ua;

          for (final id in idsToDismiss) {
            await _api.post('/api/inbox/dismiss', {'id': id, 'itemId': id});
          }
        }
      } catch (_) {}

      _inboxData = res;
      notifyListeners();
      await syncServerHandledNotifications();
    }
  }

  Future<bool> acceptInboxMatch({
    required String eventId,
    required String attemptId,
    required String title,
    required String importance,
    String? note,
    String? idempotencyKey,
  }) async {
    if (_activeSpace == null) return false;

    if (_inboxData != null && _inboxData!['mediumMatches'] is List) {
      (_inboxData!['mediumMatches'] as List).removeWhere(
        (x) =>
            x['event']?['_id']?.toString() == eventId ||
            x['event']?['notificationId']?.toString() == eventId ||
            x['suggestedAttempt']?['_id']?.toString() == attemptId ||
            x['suggestedAttempt']?['paymentAttemptId']?.toString() == attemptId,
      );
      final mm = (_inboxData!['mediumMatches'] as List?)?.length ?? 0;
      final ue = (_inboxData!['unmatchedEvents'] as List?)?.length ?? 0;
      final ua = (_inboxData!['unknownAttempts'] as List?)?.length ?? 0;
      _inboxData!['unreadCount'] = mm + ue + ua;
      notifyListeners();
    }

    final res = await _api.post('/api/inbox/accept-match', {
      'eventId': eventId,
      'notificationEventId': eventId,
      'attemptId': attemptId,
      'paymentAttemptId': attemptId,
      'spaceId': _activeSpace!['_id'],
      'title': title,
      'importance': importance,
      'note': note,
    });

    if (res['error'] == null) {
      await _markLocalNotificationHandled(idempotencyKey, converted: true);
      await refreshInbox();
      await refreshDashboard();
      await fetchAnalytics();
      return true;
    }
    return false;
  }

  Future<bool> convertInboxItem({
    required String itemId,
    required String itemType,
    required String title,
    required String importance,
    String? category,
    String? note,
    String? idempotencyKey,
  }) async {
    if (_activeSpace == null) return false;

    // Optimistically remove from inbox data in memory so UI reflects immediately
    if (_inboxData != null) {
      if (_inboxData!['unknownAttempts'] is List) {
        (_inboxData!['unknownAttempts'] as List).removeWhere(
          (x) => x['_id']?.toString() == itemId || x['paymentAttemptId']?.toString() == itemId,
        );
      }
      if (_inboxData!['unmatchedEvents'] is List) {
        (_inboxData!['unmatchedEvents'] as List).removeWhere(
          (x) => x['_id']?.toString() == itemId || x['notificationId']?.toString() == itemId,
        );
      }
      final mm = (_inboxData!['mediumMatches'] as List?)?.length ?? 0;
      final ue = (_inboxData!['unmatchedEvents'] as List?)?.length ?? 0;
      final ua = (_inboxData!['unknownAttempts'] as List?)?.length ?? 0;
      _inboxData!['unreadCount'] = mm + ue + ua;
      notifyListeners();
    }

    final res = await _api.post('/api/inbox/convert', {
      'id': itemId,
      'itemId': itemId,
      'source': itemType == 'attempt' ? 'payment_attempt' : itemType,
      'itemType': itemType,
      'spaceId': _activeSpace!['_id'],
      'title': title,
      'category': category,
      'importance': importance,
      'note': note,
    });

    if (res['error'] == null) {
      await _markLocalNotificationHandled(idempotencyKey, converted: true);
      await refreshInbox();
      await refreshDashboard();
      await fetchAnalytics();
      return true;
    }
    return false;
  }

  Future<bool> dismissInboxItem(
    String itemId,
    String itemType, {
    String? idempotencyKey,
  }) async {
    // 1. Optimistically remove from inbox data in memory so UI reflects immediately
    if (_inboxData != null) {
      if (_inboxData!['unknownAttempts'] is List) {
        (_inboxData!['unknownAttempts'] as List).removeWhere(
          (x) => x['_id']?.toString() == itemId || x['paymentAttemptId']?.toString() == itemId,
        );
      }
      if (_inboxData!['unmatchedEvents'] is List) {
        (_inboxData!['unmatchedEvents'] as List).removeWhere(
          (x) => x['_id']?.toString() == itemId || x['notificationId']?.toString() == itemId,
        );
      }
      if (_inboxData!['mediumMatches'] is List) {
        (_inboxData!['mediumMatches'] as List).removeWhere(
          (x) =>
              x['event']?['_id']?.toString() == itemId ||
              x['event']?['notificationId']?.toString() == itemId ||
              x['suggestedAttempt']?['_id']?.toString() == itemId ||
              x['suggestedAttempt']?['paymentAttemptId']?.toString() == itemId,
        );
      }
      final mm = (_inboxData!['mediumMatches'] as List?)?.length ?? 0;
      final ue = (_inboxData!['unmatchedEvents'] as List?)?.length ?? 0;
      final ua = (_inboxData!['unknownAttempts'] as List?)?.length ?? 0;
      _inboxData!['unreadCount'] = mm + ue + ua;
      notifyListeners();
    }

    final res = await _api.post('/api/inbox/dismiss', {
      'id': itemId,
      'itemId': itemId,
      'source': (itemType == 'attempt' || itemType == 'payment_attempt') ? 'payment_attempt' : 'notification',
      'itemType': (itemType == 'attempt' || itemType == 'payment_attempt') ? 'payment_attempt' : 'notification',
    });

    if (res['error'] == null) {
      await _markLocalNotificationHandled(idempotencyKey, converted: false);
    }
    await refreshInbox();
    return res['error'] == null;
  }

  Future<void> refreshSummary() async {
    if (_activeSpace == null) return;
    final now = DateTime.now();
    final monthStr = '${now.year}-${now.month.toString().padLeft(2, '0')}';
    final spaceId = _activeSpace!['_id'];

    final res = await _api.get('/api/summaries/current?spaceId=$spaceId&month=$monthStr');
    if (res['error'] == null) {
      _summaryData = res;
      notifyListeners();
    }
  }

  Future<bool> setOpeningBalance(double amount) async {
    if (_activeSpace == null) return false;
    final now = DateTime.now();
    final monthStr = '${now.year}-${now.month.toString().padLeft(2, '0')}';

    final res = await _api.post('/api/summaries/opening', {
      'spaceId': _activeSpace!['_id'],
      'month': monthStr,
      'amount': amount,
    });

    if (res['error'] == null) {
      await refreshDashboard();
      await refreshSummary();
      return true;
    }
    return false;
  }

  Future<bool> finalizeClosingBalance(double amount) async {
    if (_activeSpace == null) return false;
    final now = DateTime.now();
    final monthStr = '${now.year}-${now.month.toString().padLeft(2, '0')}';

    final res = await _api.post('/api/summaries/closing', {
      'spaceId': _activeSpace!['_id'],
      'month': monthStr,
      'amount': amount,
      'isLocked': true,
    });

    if (res['error'] == null) {
      await refreshDashboard();
      await refreshSummary();
      return true;
    }
    return false;
  }
}
