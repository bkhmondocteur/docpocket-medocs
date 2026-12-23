import 'wifi_sync_types.dart';

typedef WifiPeerDiscoveredCallback = void Function(WifiPeerInfo peer);
typedef WifiSyncPayloadSupplier = Future<String> Function();
typedef WifiRemotePayloadConsumer = Future<bool> Function(String remoteJson, String? remoteAction);
typedef WifiRevisionSupplier = String Function();
typedef WifiAuthIdentitySupplier = ({
  String deviceId,
  String cabinetId,
  String wifiSyncKey,
  String displayName,
  String roleLabel,
})? Function();

abstract class WifiSyncEngine {
  bool get isSupported;
  bool get isRunning;
  int? get listeningPort;
  List<String> get localIpAddresses;

  Future<void> start({
    required WifiAuthIdentitySupplier identitySupplier,
    required WifiRevisionSupplier revisionSupplier,
    required WifiSyncPayloadSupplier payloadSupplier,
    required WifiRemotePayloadConsumer remoteConsumer,
    required WifiPeerDiscoveredCallback onPeerDiscovered,
  });

  Future<void> stop();
  Future<void> sendDiscoveryBeacon();
  Future<int> scanLocalSubnet();
  Future<bool> syncWithEndpoint({required String ipAddress, required int port, String? actionDescription});
}
