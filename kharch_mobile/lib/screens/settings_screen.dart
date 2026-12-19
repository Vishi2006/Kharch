import 'package:flutter/material.dart';
import '../providers/app_state.dart';
import '../services/native_bridge.dart';
import '../theme/arcade_theme.dart';
import '../widgets/arcade_button.dart';
import '../widgets/arcade_card.dart';

class SettingsScreen extends StatefulWidget {
  final AppState appState;

  const SettingsScreen({super.key, required this.appState});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  bool _isLoggingOut = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.appState.checkNativePermissions();
    widget.appState.syncNativeEventsToLocalCache();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      widget.appState.checkNativePermissions();
      widget.appState.syncNativeEventsToLocalCache();
    }
  }

  void _handleLogout() async {
    setState(() => _isLoggingOut = true);
    await widget.appState.logout();
    if (mounted) {
      setState(() => _isLoggingOut = false);
      Navigator.popUntil(context, (route) => route.isFirst);
    }
  }

  String _formatTimestamp(dynamic value) {
    final ms = value is int ? value : (value is num ? value.toInt() : 0);
    if (ms <= 0) return 'Never';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    return '${dt.day}/${dt.month}/${dt.year} ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.appState,
      builder: (context, _) {
        final user = widget.appState.user;
        final isNotifGranted = widget.appState.isNotificationListenerGranted;
        final isSmsGranted = widget.appState.isSmsPermissionGranted;
        final isPushGranted = widget.appState.isNotificationPermissionGranted;
        final isBatteryIgnored = widget.appState.isBatteryOptimizationIgnored;
        final status = widget.appState.pipelineStatus;
        final serviceConnected = status['service_connected'] == true;
        final localCacheCount = widget.appState.localNotifications.length;
        final nativeLocalCount = (status['local_events_count'] as num?)?.toInt() ?? 0;
        final pendingCount = (status['pending_queue_count'] as num?)?.toInt() ?? 0;
        final allActive = isNotifGranted && isSmsGranted;

        return Scaffold(
          backgroundColor: ArcadeTheme.canvas(context),
          appBar: AppBar(
            backgroundColor: ArcadeTheme.canvas(context),
            elevation: 0,
            leading: IconButton(
              icon: Icon(Icons.arrow_back_rounded, color: ArcadeTheme.textPrimary(context)),
              onPressed: () => Navigator.pop(context),
            ),
            title: const Text('SETTINGS', style: ArcadeTheme.screenTitle),
          ),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // LIVE HEALTH PILL
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: ArcadeTheme.quietBox(
                      fillColor: allActive
                          ? ArcadeTheme.mintTint
                          : ArcadeTheme.punchPinkLight,
                      borderColor: allActive
                          ? ArcadeTheme.arcadeGreen
                          : ArcadeTheme.punchPink,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          allActive
                              ? Icons.check_circle_rounded
                              : Icons.pause_circle_filled_rounded,
                          color: allActive ? ArcadeTheme.mintInk : ArcadeTheme.pinkInk,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            allActive
                                ? 'Auto-Track Active — notifications & bank SMS captured on-device'
                                : 'Auto-Track setup incomplete — allow permissions below',
                            style: TextStyle(
                              color: allActive
                                  ? ArcadeTheme.mintInk
                                  : ArcadeTheme.pinkInk,
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),

                  // PRIVACY & CONSENT NOTE
                  ArcadeCard(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(Icons.privacy_tip_rounded,
                            color: ArcadeTheme.punchPink, size: 20),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'Kharch reads payment alerts locally on your phone. OTPs, personal chats and promos are discarded on-device. Only parsed transaction details (amount, merchant, time, source app) and the matching alert text are synced to your Kharch account; alert text auto-expires after 7 days. You can revoke any permission from Android Settings at any time.',
                            style: TextStyle(
                              color: ArcadeTheme.slateDark,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              height: 1.35,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),

                  // PERMISSIONS & AUTO-TRACKING
                  const Text(
                    'PERMISSIONS & AUTO-TRACKING',
                    style: ArcadeTheme.sectionTitle,
                  ),
                  const SizedBox(height: 10),

                  // 1. Notification Access
                  _buildPermissionCard(
                    title: 'NOTIFICATION ACCESS',
                    icon: Icons.notifications_active_rounded,
                    granted: isNotifGranted,
                    grantedLabel: 'ACTIVE',
                    deniedLabel: 'PERMISSION NEEDED',
                    description:
                        'Reads payment alerts from PhonePe, Google Pay, Paytm, CRED, bank apps and SMS apps. Runs event-driven with 0% idle CPU.',
                    extraStatus: isNotifGranted
                        ? (serviceConnected
                            ? 'Listener service connected & listening'
                            : 'Access granted — service will connect automatically')
                        : null,
                    actionLabel: 'ALLOW NOTIFICATION ACCESS',
                    actionIcon: Icons.security_rounded,
                    actionColor: ArcadeTheme.acidYellow,
                    onAction: () => widget.appState.openNotificationSettings(),
                    footer: !isNotifGranted
                        ? TextButton.icon(
                            onPressed: () => NativeBridge.openAppInfoSettings(),
                            icon: const Icon(
                                Icons.admin_panel_settings_rounded,
                                size: 16),
                            label: const Text(
                              'Android 13+ blocked? App info → ⋮ → Allow restricted settings',
                              style: TextStyle(fontSize: 11.5),
                            ),
                          )
                        : null,
                  ),
                  const SizedBox(height: 12),

                  // 2. Bank SMS Permission
                  _buildPermissionCard(
                    title: 'BANK SMS ALERTS',
                    icon: Icons.sms_rounded,
                    granted: isSmsGranted,
                    grantedLabel: 'ACTIVE',
                    deniedLabel: 'PERMISSION NEEDED',
                    description:
                        'Reads bank / card / UPI transaction SMS alerts on-device. Personal messages, OTPs and promo SMS are ignored automatically.',
                    extraStatus: status['last_sms_seen_at'] != null &&
                            ((status['last_sms_seen_at'] as num?)?.toInt() ?? 0) > 0
                        ? 'Last bank SMS checked ${_formatTimestamp(status['last_sms_seen_at'])}'
                        : null,
                    actionLabel: 'ALLOW SMS ACCESS',
                    actionIcon: Icons.sms_rounded,
                    actionColor: ArcadeTheme.acidYellow,
                    onAction: () => widget.appState.requestAutoTrackPermissions(),
                  ),
                  const SizedBox(height: 12),

                  // 3. Notifications runtime permission (Android 13+)
                  _buildPermissionCard(
                    title: 'APP NOTIFICATIONS',
                    icon: Icons.notifications_rounded,
                    granted: isPushGranted,
                    grantedLabel: 'ACTIVE',
                    deniedLabel: 'OPTIONAL',
                    description:
                        'Required on Android 13+ for Kharch to show capture status alerts and keep background auto-sync reliable.',
                    actionLabel: 'ALLOW NOTIFICATIONS',
                    actionIcon: Icons.notifications_active_outlined,
                    actionColor: ArcadeTheme.acidYellow,
                    onAction: () => widget.appState.requestAutoTrackPermissions(),
                  ),
                  const SizedBox(height: 12),

                  // 4. Battery Optimization Exemption
                  _buildPermissionCard(
                    title: 'BATTERY OPTIMIZATION',
                    icon: Icons.battery_charging_full_rounded,
                    granted: isBatteryIgnored,
                    grantedLabel: 'EXEMPTED',
                    deniedLabel: 'RECOMMENDED',
                    description:
                        'Prevents aggressive OEM task killers from stopping the background listener. Also enable Auto-Start / Allow background activity in your phone\'s OEM settings for reliable capture after swiping Kharch away.',
                    actionLabel: 'EXEMPT FROM BATTERY OPTIMIZATION',
                    actionIcon: Icons.battery_charging_full_rounded,
                    actionColor: ArcadeTheme.punchPink,
                    actionTextColor: ArcadeTheme.pureWhite,
                    onAction: () => widget.appState.requestBatteryOptimization(),
                    footer: TextButton.icon(
                      onPressed: () => NativeBridge.openAutoStartSettings(),
                      icon: const Icon(Icons.settings_power_rounded, size: 16),
                      label: const Text(
                        'Open Auto-Start / Background settings for Kharch',
                        style: TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),

                  // 5. App settings shortcut
                  ArcadeCard(
                    child: Row(
                      children: [
                        const Icon(Icons.tune_rounded,
                            color: ArcadeTheme.pureBlack, size: 20),
                        const SizedBox(width: 10),
                        const Expanded(
                          child: Text(
                            'App permissions, notifications & restricted settings',
                            style: TextStyle(
                              color: ArcadeTheme.pureBlack,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => NativeBridge.openAppInfoSettings(),
                          child: const Text(
                            'OPEN',
                            style: TextStyle(
                              color: ArcadeTheme.punchPink,
                              fontWeight: FontWeight.w900,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 22),

                  // PIPELINE DIAGNOSTICS
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'PIPELINE HEALTH',
                        style: ArcadeTheme.sectionTitle,
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          await widget.appState.checkNativePermissions();
                          await widget.appState.syncNativeEventsToLocalCache();
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 15),
                        label: const Text(
                          'REFRESH',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ArcadeCard(
                    child: Column(
                      children: [
                        _buildDiagnosticRow(
                          'Listener service',
                          serviceConnected ? 'Connected' : 'Not connected',
                          good: serviceConnected,
                        ),

                        const Divider(height: 16, color: ArcadeTheme.lightBorderSubtle),
                        _buildDiagnosticRow(
                          'Last notification seen',
                          _formatTimestamp(status['last_notification_seen_at']),
                        ),
                        const Divider(height: 16, color: ArcadeTheme.lightBorderSubtle),
                        _buildDiagnosticRow(
                          'Last captured package',
                          (status['last_captured_package'] ?? 'None').toString(),
                        ),
                        const Divider(height: 16, color: ArcadeTheme.lightBorderSubtle),
                        _buildDiagnosticRow(
                          'Last bank SMS checked',
                          _formatTimestamp(status['last_sms_seen_at']),
                        ),
                        const Divider(height: 16, color: ArcadeTheme.lightBorderSubtle),
                        _buildDiagnosticRow(
                          'Local captures (this device)',
                          '$nativeLocalCount events / $localCacheCount pending review',
                        ),
                        const Divider(height: 16, color: ArcadeTheme.lightBorderSubtle),
                        _buildDiagnosticRow(
                          'Sync queue',
                          '$pendingCount pending • ${(status['last_sync_status'] ?? 'IDLE')}',
                          good: pendingCount == 0 && status['last_sync_status'] == 'OK',
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // USER ACCOUNT & LOGOUT
                  if (user != null) ...[
                    const Text('USER ACCOUNT', style: ArcadeTheme.sectionTitle),
                    const SizedBox(height: 10),
                    ArcadeCard(
                      fillColor: ArcadeTheme.creamWhite,
                      child: Row(
                        children: [
                          Container(
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: ArcadeTheme.acidYellow,
                              shape: BoxShape.circle,
                              border: Border.all(
                                  color: ArcadeTheme.pureBlack, width: 2),
                              boxShadow: ArcadeTheme.neoShadow(
                                  offset: const Offset(2, 2)),
                            ),
                            child: ClipOval(
                              child: user['picture'] != null &&
                                      (user['picture'] as String).isNotEmpty
                                  ? Image.network(
                                      user['picture'],
                                      width: 46,
                                      height: 46,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => const Center(
                                        child: Icon(Icons.person_rounded,
                                            color: ArcadeTheme.pureBlack,
                                            size: 28),
                                      ),
                                      loadingBuilder:
                                          (context, child, loadingProgress) {
                                        if (loadingProgress == null) return child;
                                        return const Center(
                                          child: Icon(Icons.person_rounded,
                                              color: ArcadeTheme.pureBlack,
                                              size: 28),
                                        );
                                      },
                                    )
                                  : const Center(
                                      child: Icon(Icons.person_rounded,
                                          color: ArcadeTheme.pureBlack, size: 28),
                                    ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  user['name'] ?? 'Kharch User',
                                  style: const TextStyle(
                                    color: ArcadeTheme.pureBlack,
                                    fontWeight: FontWeight.w900,
                                    fontSize: 15,
                                  ),
                                ),
                                Text(
                                  user['email'] ?? '',
                                  style: const TextStyle(
                                    color: ArcadeTheme.slateDark,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    ArcadeButton(
                      text: 'LOG OUT',
                      icon: Icons.logout_rounded,
                      backgroundColor: ArcadeTheme.punchPink,
                      textColor: ArcadeTheme.pureWhite,
                      isLoading: _isLoggingOut,
                      loadingText: 'Logging out...',
                      onTap: _handleLogout,
                      width: double.infinity,
                    ),
                    const SizedBox(height: 32),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPermissionCard({
    required String title,
    required IconData icon,
    required bool granted,
    required String grantedLabel,
    required String deniedLabel,
    required String description,
    String? extraStatus,
    String? actionLabel,
    IconData? actionIcon,
    Color? actionColor,
    Color? actionTextColor,
    VoidCallback? onAction,
    Widget? footer,
  }) {
    final badgeColor =
        granted ? ArcadeTheme.arcadeGreen : ArcadeTheme.acidYellow;
    final badgeTextColor =
        granted ? ArcadeTheme.pureBlack : ArcadeTheme.pureBlack;

    return ArcadeCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: ArcadeTheme.pureBlack, size: 19),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: ArcadeTheme.pureBlack,
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: ArcadeTheme.pureBlack, width: 1.5),
                ),
                child: Text(
                  granted ? grantedLabel : deniedLabel,
                  style: TextStyle(
                    color: badgeTextColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 9.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            description,
            style: const TextStyle(
              color: ArcadeTheme.slateDark,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
          if (extraStatus != null) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                const Icon(Icons.check_circle_rounded,
                    color: ArcadeTheme.arcadeGreen, size: 15),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    extraStatus,
                    style: const TextStyle(
                      color: ArcadeTheme.mintInk,
                      fontWeight: FontWeight.w800,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (!granted && actionLabel != null && onAction != null) ...[
            const SizedBox(height: 12),
            ArcadeButton(
              text: actionLabel,
              icon: actionIcon,
              backgroundColor: actionColor ?? ArcadeTheme.acidYellow,
              textColor: actionTextColor ?? ArcadeTheme.pureBlack,
              onTap: onAction,
              width: double.infinity,
            ),
          ],
          if (footer != null) ...[
            const SizedBox(height: 4),
            footer,
          ],
        ],
      ),
    );
  }

  Widget _buildDiagnosticRow(String label, String value, {bool? good}) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 4,
          child: Text(
            label,
            style: const TextStyle(
              color: ArcadeTheme.slateDark,
              fontWeight: FontWeight.w700,
              fontSize: 11.5,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 5,
          child: Text(
            value,
            textAlign: TextAlign.right,
            style: TextStyle(
              color: good == false
                  ? ArcadeTheme.punchPink
                  : (good == true
                      ? ArcadeTheme.arcadeGreen
                      : ArcadeTheme.pureBlack),
              fontWeight: FontWeight.w900,
              fontSize: 11.5,
            ),
          ),
        ),
      ],
    );
  }
}
