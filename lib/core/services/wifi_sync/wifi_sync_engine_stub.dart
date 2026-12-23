import 'wifi_sync_engine_interface.dart';

WifiSyncEngine createWifiSyncEngine() => _WifiSyncEngineStub();

class _WifiSyncEngineStub implements WifiSyncEngine {
  @override
  bool get isSupported => false;

  @override
  bool get isRunning => false;

  @override
  int? get listeningPort => null;

  @override
  List<String> get localIpAddresses => const [];

  @override
  Future<void> start({
    required WifiAuthIdentitySupplier identitySupplier,
    required WifiRevisionSupplier revisionSupplier,
    required WifiSyncPayloadSupplier payloadSupplier,
    required WifiRemotePayloadConsumer remoteConsumer,
    required WifiPeerDiscoveredCallback onPeerDiscovered,
  }) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> sendDiscoveryBeacon() async {}

  @override
  Future<int> scanLocalSubnet() async => 0;

  @override
  Future<bool> syncWithEndpoint({
    required String ipAddress,
    required int port,
    String? actionDescription,
  }) async =>
      false;
}
