import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/constants/app_colors.dart';
import '../../core/services/license_service.dart';
import '../../core/services/local_wifi_sync_service.dart';
import '../../core/services/supabase_sync_service.dart';
import '../../models/cabinet_auth.dart';

/// Boîte de dialogue de synchronisation locale Wi-Fi (et mixte Wi-Fi + Cloud si autorisé par la licence)
class WifiSyncDialog extends StatefulWidget {
  const WifiSyncDialog({super.key});

  static Future<void> show(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (_) => const WifiSyncDialog(),
    );
  }

  @override
  State<WifiSyncDialog> createState() => _WifiSyncDialogState();
}

class _WifiSyncDialogState extends State<WifiSyncDialog> {
  final _manualIpController = TextEditingController();
  StreamSubscription<WifiSyncStatus>? _wifiSub;
  StreamSubscription<SyncStatus>? _cloudSub;
  bool _isSyncingWifi = false;
  bool _isSyncingCloud = false;

  @override
  void initState() {
    super.initState();
    _wifiSub = LocalWifiSyncService.instance.onSyncStatusChanged.listen((_) {
      if (mounted) setState(() {});
    });
    _cloudSub = SupabaseSyncService.instance.onSyncStatusChanged.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _wifiSub?.cancel();
    _cloudSub?.cancel();
    _manualIpController.dispose();
    super.dispose();
  }

  Future<void> _syncWifiNow() async {
    setState(() => _isSyncingWifi = true);
    final ok = await LocalWifiSyncService.instance.syncWithAllPeers(
      actionDescription: 'Synchronisation Wi-Fi manuelle',
    );
    if (!mounted) return;
    setState(() => _isSyncingWifi = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Synchronisation Wi-Fi effectuée !'
              : 'Aucun autre poste du cabinet joignable sur le Wi-Fi.',
        ),
        backgroundColor: ok ? AppColors.tealPrimary : AppColors.alertWarning,
      ),
    );
  }

  Future<void> _addManualIp() async {
    final host = _manualIpController.text.trim();
    if (host.isEmpty) return;
    _manualIpController.clear();
    await LocalWifiSyncService.instance.addManualPeer(host);
    if (mounted) setState(() {});
  }

  Future<void> _syncCloudNow() async {
    setState(() => _isSyncingCloud = true);
    final ok = await SupabaseSyncService.instance.syncStock(
      actionDescription: 'Synchronisation Cloud manuelle',
    );
    if (!mounted) return;
    setState(() => _isSyncingCloud = false);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(ok ? 'Synchronisation Cloud réussie !' : 'Cloud indisponible ou hors-ligne.'),
        backgroundColor: ok ? AppColors.alertValid : AppColors.alertExpired,
      ),
    );
  }

  String _formatTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final license = LicenseService.instance;
    final wifi = LocalWifiSyncService.instance;
    final cloud = SupabaseSyncService.instance;
    final isMixed = license.activeSyncMode == LicenseSyncMode.mixed;
    final ips = wifi.localIpAddresses;
    final port = wifi.listeningPort;
    final peers = wifi.peers;

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 500),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.wifi_tethering_rounded, color: AppColors.tealPrimary, size: 26),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      isMixed ? 'Synchronisation Wi-Fi & Cloud' : 'Synchronisation Wi-Fi Locale',
                      style: const TextStyle(
                        fontSize: 17.5,
                        fontWeight: FontWeight.w800,
                        color: AppColors.slateDark,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, color: AppColors.slateMedium),
                    onPressed: () => Navigator.of(context).pop(),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Cabinet ${license.activeCabinetId} • ${license.activeSyncMode.label}',
                style: const TextStyle(fontSize: 12, color: AppColors.slateMedium, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 14),

              // Section Wi-Fi local
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: wifi.status == WifiSyncStatus.synced ? AppColors.tealLight : const Color(0xFFF4F8FF),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: wifi.status == WifiSyncStatus.synced
                        ? AppColors.tealPrimary.withValues(alpha: 0.4)
                        : const Color(0xFFD6E4F8),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          wifi.status == WifiSyncStatus.synced ? Icons.wifi_rounded : Icons.wifi_find_rounded,
                          size: 20,
                          color: AppColors.tealPrimary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            wifi.lastMessage,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                              color: AppColors.slateDark,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (ips.isNotEmpty && port != null)
                      Text(
                        'Adresse de cet appareil : ${ips.join(", ")}:$port',
                        style: const TextStyle(fontSize: 11.5, fontFamily: 'monospace', color: AppColors.slateDark),
                      )
                    else
                      Text(
                        wifi.isSupported
                            ? 'Activez le Wi-Fi ou le point d’accès pour découvrir les postes.'
                            : 'Mode navigateur Web : utilisez l’APK Android ou l’application Windows pour le Wi-Fi local.',
                        style: const TextStyle(fontSize: 11.5, color: AppColors.slateMedium),
                      ),
                    if (wifi.lastSyncTime != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Dernière synchro Wi-Fi : ${_formatTime(wifi.lastSyncTime!)}',
                        style: const TextStyle(fontSize: 11.5, color: AppColors.slateMedium, fontStyle: FontStyle.italic),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),

              if (peers.isNotEmpty) ...[
                Text(
                  'Appareils du cabinet sur ce Wi-Fi (${peers.length})',
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: AppColors.slateDark),
                ),
                const SizedBox(height: 6),
                for (final peer in peers)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.slateLight),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.devices_rounded, size: 18, color: AppColors.tealPrimary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${peer.displayName} (${peer.roleLabel})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                              ),
                              Text(
                                peer.lastSyncedAt != null
                                    ? '${peer.endpoint} • Synchro ${_formatTime(peer.lastSyncedAt!)}'
                                    : peer.endpoint,
                                style: const TextStyle(fontSize: 11, color: AppColors.slateMedium),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 6),
              ],

              if (wifi.isSupported) ...[
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _manualIpController,
                        decoration: const InputDecoration(
                          labelText: 'IP manuelle (si routeur bloque)',
                          hintText: 'Ex : 192.168.1.25',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                        ),
                        onSubmitted: (_) => _addManualIp(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton(
                      onPressed: _addManualIp,
                      child: const Text('Connecter'),
                    ),
                  ],
                ),
                if (wifi.manualEndpoints.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: wifi.manualEndpoints
                        .map(
                          (ep) => InputChip(
                            label: Text(ep, style: const TextStyle(fontSize: 11)),
                            onDeleted: () async {
                              await wifi.removeManualPeer(ep);
                              if (mounted) setState(() {});
                            },
                          ),
                        )
                        .toList(),
                  ),
                ],
                const SizedBox(height: 12),
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.tealPrimary,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: _isSyncingWifi ? null : _syncWifiNow,
                  icon: _isSyncingWifi
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded),
                  label: Text(_isSyncingWifi ? 'Synchronisation Wi-Fi...' : 'Synchroniser en Wi-Fi maintenant'),
                ),
              ],

              if (isMixed) ...[
                const Divider(height: 26),
                const Row(
                  children: [
                    Icon(Icons.cloud_sync_rounded, color: AppColors.primaryBlue, size: 22),
                    SizedBox(width: 8),
                    Text(
                      'Cloud Supabase (Complément Mixte)',
                      style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: AppColors.slateDark),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Synchronisation Cloud automatique',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Désactivé par défaut pour privilégier le Wi-Fi local.',
                    style: TextStyle(fontSize: 11.5, color: AppColors.slateMedium),
                  ),
                  value: license.isMixedCloudAutoEnabled,
                  onChanged: (val) async {
                    await license.setMixedCloudAutoEnabled(val);
                    if (mounted) setState(() {});
                  },
                ),
                Text(
                  'État Cloud : ${cloud.lastSyncMessage}',
                  style: const TextStyle(fontSize: 12, color: AppColors.slateMedium),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _isSyncingCloud ? null : _syncCloudNow,
                  icon: _isSyncingCloud
                      ? const SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.cloud_upload_outlined),
                  label: Text(_isSyncingCloud ? 'Envoi Cloud...' : 'Synchroniser avec le Cloud maintenant'),
                ),
              ],

              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Fermer'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
