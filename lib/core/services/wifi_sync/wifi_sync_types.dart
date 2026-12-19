/// État de la synchronisation locale Wi-Fi (réseau du cabinet)
enum WifiSyncStatus {
  disabled,
  listening,
  syncing,
  synced,
  noPeers,
  error,
}

/// Pair DocPocket détecté sur le réseau Wi-Fi local pour ce même cabinet
class WifiPeerInfo {
  final String deviceId;
  final String displayName;
  final String roleLabel;
  final String ipAddress;
  final int port;
  final String lastRevision;
  final DateTime lastSeenAt;
  final DateTime? lastSyncedAt;
  final bool isManual;

  const WifiPeerInfo({
    required this.deviceId,
    required this.displayName,
    required this.roleLabel,
    required this.ipAddress,
    required this.port,
    required this.lastRevision,
    required this.lastSeenAt,
    this.lastSyncedAt,
    this.isManual = false,
  });

  String get endpoint => '$ipAddress:$port';

  WifiPeerInfo copyWith({
    String? deviceId,
    String? displayName,
    String? roleLabel,
    String? ipAddress,
    int? port,
    String? lastRevision,
    DateTime? lastSeenAt,
    DateTime? lastSyncedAt,
    bool? isManual,
  }) {
    return WifiPeerInfo(
      deviceId: deviceId ?? this.deviceId,
      displayName: displayName ?? this.displayName,
      roleLabel: roleLabel ?? this.roleLabel,
      ipAddress: ipAddress ?? this.ipAddress,
      port: port ?? this.port,
      lastRevision: lastRevision ?? this.lastRevision,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      isManual: isManual ?? this.isManual,
    );
  }
}
