import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'auto_backup_service.dart';
import 'license_service.dart';
import '../database/database_service.dart';
import 'wifi_sync/wifi_sync_engine.dart';
import 'wifi_sync/wifi_sync_engine_interface.dart';
import 'wifi_sync/wifi_sync_types.dart';

export 'wifi_sync/wifi_sync_types.dart';

/// Service de synchronisation locale Wi-Fi (Android ↔ PC Windows ↔ Secrétaire)
/// - Strictement cloisonné par cabinetId et authentifié par la clé secrète du cabinet
/// - Découverte automatique sur le Wi-Fi + diffusion instantanée lors des saisies
/// - Synchronisation automatique dès reconnexion au réseau Wi-Fi après vérification des sauvegardes locales
class LocalWifiSyncService {
  static final LocalWifiSyncService instance = LocalWifiSyncService._internal();
  LocalWifiSyncService._internal();

  static const String _prefKeyDeviceId = 'docpocket_wifi_device_id_v1';
  static const String _prefKeyManualPeersPrefix = 'docpocket_wifi_manual_peers_v1_';

  final WifiSyncEngine _engine = createWifiSyncEngine();
  final Map<String, WifiPeerInfo> _peers = {};
  final List<String> _manualEndpoints = [];

  final _statusController = StreamController<WifiSyncStatus>.broadcast();
  final _secretaryAccessLostController = StreamController<void>.broadcast();

  Timer? _beaconTimer;
  String? _deviceId;
  String? _activeCabinetScope;
  WifiSyncStatus _status = WifiSyncStatus.disabled;
  String _lastMessage = 'Wi-Fi local inactif';
  DateTime? _lastSyncTime;
  Future<bool>? _pendingSync;
  bool _resyncQueued = false;
  String? _queuedAction;
  int _beaconTick = 0;
  bool _isStopping = false;

  bool get isSupported => !kIsWeb && _engine.isSupported;
  bool get isRunning => _engine.isRunning;
  WifiSyncStatus get status => _status;
  String get lastMessage => _lastMessage;
  DateTime? get lastSyncTime => _lastSyncTime;
  int? get listeningPort => _engine.listeningPort;
  List<String> get localIpAddresses => _engine.localIpAddresses;
  List<String> get manualEndpoints => List.unmodifiable(_manualEndpoints);
  List<WifiPeerInfo> get peers {
    final list = _peers.values.toList();
    list.sort((a, b) => b.lastSeenAt.compareTo(a.lastSeenAt));
    return List.unmodifiable(list);
  }

  Stream<WifiSyncStatus> get onSyncStatusChanged => _statusController.stream;
  Stream<void> get onSecretaryAccessLost => _secretaryAccessLostController.stream;

  Future<String> _ensureDeviceId() async {
    if (_deviceId != null && _deviceId!.isNotEmpty) return _deviceId!;
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_prefKeyDeviceId);
    if (id == null || id.isEmpty) {
      final rand = Random.secure().nextInt(1 << 30);
      id = 'DEV_${DateTime.now().microsecondsSinceEpoch}_$rand';
      await prefs.setString(_prefKeyDeviceId, id);
    }
    _deviceId = id;
    return id;
  }

  String get _scopedManualKey => '$_prefKeyManualPeersPrefix${LicenseService.instance.scopedStorageId}';

  Future<void> _loadManualEndpoints() async {
    _manualEndpoints.clear();
    if (LicenseService.instance.scopedStorageId == 'NONE') return;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_scopedManualKey);
    if (saved != null && saved.isNotEmpty) {
      try {
        final list = json.decode(saved) as List<dynamic>;
        _manualEndpoints.addAll(list.map((e) => e.toString()));
      } catch (_) {}
    }
  }

  Future<void> addManualPeer(String hostInput) async {
    final clean = hostInput.trim();
    if (clean.isEmpty) return;
    final parts = clean.split(':');
    final ip = parts[0].trim();
    final port = parts.length > 1 ? (int.tryParse(parts[1].trim()) ?? 45892) : 45892;
    final endpoint = '$ip:$port';
    if (!_manualEndpoints.contains(endpoint)) {
      _manualEndpoints.add(endpoint);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_scopedManualKey, json.encode(_manualEndpoints));
    }
    await syncWithAllPeers(actionDescription: 'Connexion manuelle Wi-Fi');
  }

  Future<void> removeManualPeer(String endpoint) async {
    _manualEndpoints.remove(endpoint);
    _peers.removeWhere((_, p) => p.endpoint == endpoint && p.isManual);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_scopedManualKey, json.encode(_manualEndpoints));
    _emitStatus(_status, _lastMessage);
  }

  void _emitStatus(WifiSyncStatus newStatus, String message) {
    _status = newStatus;
    _lastMessage = message;
    if (newStatus == WifiSyncStatus.synced) {
      _lastSyncTime = DateTime.now();
    }
    if (!_statusController.isClosed) {
      _statusController.add(newStatus);
    }
  }

  /// Démarre la synchronisation Wi-Fi locale si la licence active l'autorise (Wi-Fi ou Mixte)
  Future<void> startIfAllowed() async {
    final licenses = LicenseService.instance;
    if (!isSupported || !licenses.isAuthenticated || !licenses.allowsWifiSync) {
      await stop();
      return;
    }

    final scope = licenses.scopedStorageId;
    if (_engine.isRunning && _activeCabinetScope == scope) {
      await _engine.sendDiscoveryBeacon();
      return;
    }

    _isStopping = false;
    await _ensureDeviceId();
    await _loadManualEndpoints();
    _peers.clear();
    _activeCabinetScope = scope;

    if (licenses.activeWifiSyncKey == null || licenses.activeWifiSyncKey!.isEmpty) {
      _emitStatus(
        WifiSyncStatus.noPeers,
        licenses.isSecretary
            ? 'En attente de la clé Wi-Fi du cabinet'
            : 'Reconnectez la licence DPM2 pour activer le Wi-Fi local',
      );
      return;
    }

    await _engine.start(
      identitySupplier: () {
        final lic = LicenseService.instance;
        final wk = lic.activeWifiSyncKey;
        if (!lic.isAuthenticated || !lic.allowsWifiSync || wk == null || wk.isEmpty) {
          return null;
        }
        return (
          deviceId: _deviceId ?? 'DEV_LOCAL',
          cabinetId: lic.activeCabinetId,
          wifiSyncKey: wk,
          displayName: lic.userDisplayName,
          roleLabel: lic.isDoctor ? 'Médecin' : 'Secrétaire',
        );
      },
      revisionSupplier: () => DatabaseService.instance.computeLocalRevisionTag(),
      payloadSupplier: () => DatabaseService.instance.exportBackupJson(),
      remoteConsumer: _handleRemoteSyncPayload,
      onPeerDiscovered: _handlePeerDiscovered,
    );

    _emitStatus(
      WifiSyncStatus.noPeers,
      'Wi-Fi prêt — en recherche d’appareils du cabinet',
    );

    // Annonce immédiate + scan du sous-réseau Wi-Fi + relance périodique toutes les 3 secondes
    await _engine.sendDiscoveryBeacon();
    unawaited(_engine.scanLocalSubnet());
    await syncWithAllPeers(actionDescription: 'Reconnexion Wi-Fi');

    _beaconTick = 0;
    _beaconTimer?.cancel();
    _beaconTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (_isStopping || !LicenseService.instance.isAuthenticated) return;
      _beaconTick++;
      // Nettoyer les pairs inactifs depuis > 30s (sauf manuels)
      final cutoff = DateTime.now().subtract(const Duration(seconds: 30));
      _peers.removeWhere((_, p) => !p.isManual && p.lastSeenAt.isBefore(cutoff));
      await _engine.sendDiscoveryBeacon();
      if (_peers.isEmpty && _manualEndpoints.isEmpty) {
        if (_beaconTick % 6 == 0) {
          unawaited(_engine.scanLocalSubnet());
        }
        if (_status != WifiSyncStatus.syncing) {
          _emitStatus(WifiSyncStatus.noPeers, 'Aucun autre appareil du cabinet détecté sur le Wi-Fi');
        }
      }
    });
  }

  Future<void> stop() async {
    _isStopping = true;
    _resyncQueued = false;
    _queuedAction = null;
    _beaconTimer?.cancel();
    _beaconTimer = null;
    _peers.clear();
    _activeCabinetScope = null;
    await _engine.stop();
    _emitStatus(WifiSyncStatus.disabled, 'Wi-Fi local désactivé');
  }

  Future<bool> _handleRemoteSyncPayload(String remoteJson, String? remoteAction) async {
    try {
      final decoded = json.decode(remoteJson) as Map<String, dynamic>;
      final revoked = (decoded['revokedWifiSecretaries'] as List<dynamic>? ?? [])
          .map((e) => e.toString())
          .toList();
      if (revoked.isNotEmpty) {
        final myRevoked = await LicenseService.instance.mergeRevokedWifiSecretaries(revoked);
        if (myRevoked) {
          _secretaryAccessLostController.add(null);
          return false;
        }
      }
    } catch (_) {}

    final changed = await DatabaseService.instance.mergeRemoteStockJson(
      remoteJson,
      remoteAction: remoteAction,
    );
    if (changed) {
      await AutoBackupService.instance.triggerAutoBackup();
    }
    _emitStatus(
      WifiSyncStatus.synced,
      changed ? 'Stock mis à jour via Wi-Fi local' : 'Synchronisé en Wi-Fi local',
    );
    return changed;
  }

  void _handlePeerDiscovered(WifiPeerInfo peer) {
    final existing = _peers[peer.deviceId];
    final isNew = existing == null;
    final revChanged = existing != null && existing.lastRevision != peer.lastRevision;
    _peers[peer.deviceId] = existing == null
        ? peer
        : peer.copyWith(lastSyncedAt: peer.lastSyncedAt ?? existing.lastSyncedAt);

    if (isNew || revChanged) {
      unawaited(syncWithAllPeers(actionDescription: 'Synchronisation Wi-Fi automatique'));
    } else if (_status == WifiSyncStatus.noPeers) {
      _emitStatus(WifiSyncStatus.synced, 'Connecté à ${_peers.length} appareil(s) sur le Wi-Fi');
    }
  }

  /// Diffusion instantanée après une modification locale (entrée, sortie, édition, suppression)
  Future<void> notifyLocalMutation({String? actionDescription}) async {
    if (!LicenseService.instance.allowsWifiSync || !_engine.isRunning) return;
    await _engine.sendDiscoveryBeacon();
    if (_peers.isEmpty && _manualEndpoints.isEmpty) {
      await _engine.scanLocalSubnet();
    }
    await syncWithAllPeers(actionDescription: actionDescription ?? 'Mise à jour instantanée Wi-Fi');
  }

  /// Vérifie les sauvegardes locales puis synchronise avec tous les appareils du cabinet sur le Wi-Fi
  Future<bool> syncWithAllPeers({String? actionDescription}) {
    if (_isStopping || !LicenseService.instance.allowsWifiSync) return Future.value(false);
    final pending = _pendingSync;
    if (pending != null) {
      _resyncQueued = true;
      _queuedAction = actionDescription ?? _queuedAction;
      return pending;
    }

    final task = _runSyncAll(actionDescription: actionDescription);
    _pendingSync = task;
    return task.whenComplete(() {
      _pendingSync = null;
      if (_resyncQueued && !_isStopping && LicenseService.instance.allowsWifiSync) {
        final nextAction = _queuedAction;
        _resyncQueued = false;
        _queuedAction = null;
        unawaited(syncWithAllPeers(actionDescription: nextAction));
      }
    });
  }

  Future<bool> _runSyncAll({String? actionDescription}) async {
    if (!_engine.isRunning) {
      await startIfAllowed();
      if (!_engine.isRunning) return false;
    }

    // Vérifier d'abord la dernière sauvegarde locale / base si la mémoire vient de s'initialiser
    await DatabaseService.instance.init();
    await AutoBackupService.instance.init();

    final endpoints = <({String ip, int port})>[];
    for (final peer in _peers.values) {
      endpoints.add((ip: peer.ipAddress, port: peer.port));
    }
    for (final manual in _manualEndpoints) {
      final parts = manual.split(':');
      if (parts.length == 2) {
        final p = int.tryParse(parts[1]);
        if (p != null && !endpoints.any((e) => e.ip == parts[0] && e.port == p)) {
          endpoints.add((ip: parts[0], port: p));
        }
      }
    }

    if (endpoints.isEmpty) {
      await _engine.sendDiscoveryBeacon();
      _emitStatus(WifiSyncStatus.noPeers, 'Aucun autre appareil du cabinet trouvé sur le Wi-Fi');
      return false;
    }

    _emitStatus(WifiSyncStatus.syncing, 'Synchronisation Wi-Fi en cours...');
    var anySuccess = false;
    for (final ep in endpoints) {
      final ok = await _engine.syncWithEndpoint(
        ipAddress: ep.ip,
        port: ep.port,
        actionDescription: actionDescription,
      );
      if (ok) anySuccess = true;
    }

    if (anySuccess) {
      _emitStatus(WifiSyncStatus.synced, 'Synchronisé en Wi-Fi (${endpoints.length} poste(s))');
    } else {
      _emitStatus(WifiSyncStatus.error, 'Impossible de joindre les autres postes sur le Wi-Fi');
    }
    return anySuccess;
  }

  /// Empreinte courte pour calculer une révision rapide des données locales
  static String hashSignature(String raw) => sha256.convert(utf8.encode(raw)).toString().substring(0, 12);
}
