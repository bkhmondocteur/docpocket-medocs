import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'wifi_sync_engine_interface.dart';
import 'wifi_sync_types.dart';

WifiSyncEngine createWifiSyncEngine() => _WifiSyncEngineIo();

class _WifiSyncEngineIo implements WifiSyncEngine {
  static const int discoveryPort = 45891;
  static const int preferredHttpPort = 45892;

  HttpServer? _server;
  RawDatagramSocket? _udpSocket;
  StreamSubscription<RawSocketEvent>? _udpSub;
  List<String> _localIps = [];
  bool _isScanning = false;

  WifiAuthIdentitySupplier? _identitySupplier;
  WifiRevisionSupplier? _revisionSupplier;
  WifiSyncPayloadSupplier? _payloadSupplier;
  WifiRemotePayloadConsumer? _remoteConsumer;
  WifiPeerDiscoveredCallback? _onPeerDiscovered;

  @override
  bool get isSupported => true;

  @override
  bool get isRunning => _server != null;

  @override
  int? get listeningPort => _server?.port;

  @override
  List<String> get localIpAddresses => List.unmodifiable(_localIps);

  @override
  Future<void> start({
    required WifiAuthIdentitySupplier identitySupplier,
    required WifiRevisionSupplier revisionSupplier,
    required WifiSyncPayloadSupplier payloadSupplier,
    required WifiRemotePayloadConsumer remoteConsumer,
    required WifiPeerDiscoveredCallback onPeerDiscovered,
  }) async {
    await stop();
    _identitySupplier = identitySupplier;
    _revisionSupplier = revisionSupplier;
    _payloadSupplier = payloadSupplier;
    _remoteConsumer = remoteConsumer;
    _onPeerDiscovered = onPeerDiscovered;

    await _refreshLocalIps();

    // 1. Démarrer le serveur HTTP local (port préféré ou port libre si déjà occupé sur la même machine)
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, preferredHttpPort);
    } catch (_) {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    }
    _server!.listen(_handleHttpRequest, onError: (e) {
      debugPrint('[WifiSyncEngine] Erreur serveur HTTP : $e');
    });

    // 2. Démarrer l'écoute UDP pour découverte automatique sur le LAN
    try {
      _udpSocket = await _bindUdpSocket();
      _udpSocket!.broadcastEnabled = true;
      _udpSub = _udpSocket!.listen(_handleUdpEvent, onError: (e) {
        debugPrint('[WifiSyncEngine] Erreur socket UDP : $e');
      });
    } catch (e) {
      debugPrint('[WifiSyncEngine] Découverte UDP indisponible : $e');
    }
  }

  Future<RawDatagramSocket> _bindUdpSocket() async {
    try {
      return await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
      );
    } catch (_) {
      try {
        return await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          discoveryPort,
          reuseAddress: true,
        );
      } catch (_) {
        // Fallback port éphémère pour pouvoir quand même diffuser si 45891 est occupé
        return await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      }
    }
  }

  @override
  Future<void> stop() async {
    await _udpSub?.cancel();
    _udpSub = null;
    _udpSocket?.close();
    _udpSocket = null;
    await _server?.close(force: true);
    _server = null;
    _identitySupplier = null;
    _revisionSupplier = null;
    _payloadSupplier = null;
    _remoteConsumer = null;
    _onPeerDiscovered = null;
  }

  Future<void> _refreshLocalIps() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        type: InternetAddressType.IPv4,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.address.startsWith('169.254.')) {
            ips.add(addr.address);
          }
        }
      }
    } catch (_) {}
    _localIps = ips;
  }

  String _cabinetTag(String cabinetId, String wifiKey) {
    return Hmac(sha256, utf8.encode(wifiKey))
        .convert(utf8.encode('cab:$cabinetId'))
        .toString()
        .substring(0, 16);
  }

  String _sign(String wifiKey, String data) {
    return Hmac(sha256, utf8.encode(wifiKey)).convert(utf8.encode(data)).toString();
  }

  bool _constTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  List<int> _buildBeaconPacket({
    required ({
      String deviceId,
      String cabinetId,
      String wifiSyncKey,
      String displayName,
      String roleLabel,
    }) id,
    required int httpPort,
    bool isReply = false,
  }) {
    final cabTag = _cabinetTag(id.cabinetId, id.wifiSyncKey);
    final rev = _revisionSupplier?.call() ?? '';
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final sig = _sign(id.wifiSyncKey, '${id.deviceId}|$cabTag|$httpPort|$rev|$ts');

    return utf8.encode(json.encode({
      'v': 1,
      'dev': id.deviceId,
      'cabTag': cabTag,
      'port': httpPort,
      'role': id.roleLabel,
      'name': id.displayName,
      'rev': rev,
      'ts': ts,
      'sig': sig,
      if (isReply) 'reply': true,
    }));
  }

  @override
  Future<void> sendDiscoveryBeacon() async {
    final socket = _udpSocket;
    final server = _server;
    final id = _identitySupplier?.call();
    if (socket == null || server == null || id == null || id.wifiSyncKey.isEmpty) return;

    await _refreshLocalIps();
    final packet = _buildBeaconPacket(id: id, httpPort: server.port);

    final targets = <InternetAddress>{
      InternetAddress('255.255.255.255'),
    };
    for (final ip in _localIps) {
      final parts = ip.split('.');
      if (parts.length == 4) {
        targets.add(InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'));
      }
    }

    for (final target in targets) {
      try {
        socket.send(packet, target, discoveryPort);
      } catch (_) {}
    }
  }

  @override
  Future<int> scanLocalSubnet() async {
    if (_isScanning) return 0;
    final server = _server;
    final id = _identitySupplier?.call();
    if (server == null || id == null || id.wifiSyncKey.isEmpty) return 0;

    _isScanning = true;
    var foundCount = 0;
    try {
      await _refreshLocalIps();
      final ownIps = _localIps.toSet();
      final candidates = <String>[];
      final seenPrefixes = <String>{};

      for (final ip in _localIps) {
        final parts = ip.split('.');
        if (parts.length != 4) continue;
        final prefix = '${parts[0]}.${parts[1]}.${parts[2]}';
        if (!seenPrefixes.add(prefix)) continue;
        for (var host = 1; host <= 254; host++) {
          final targetIp = '$prefix.$host';
          if (!ownIps.contains(targetIp)) {
            candidates.add(targetIp);
          }
        }
      }

      const batchSize = 32;
      for (var i = 0; i < candidates.length; i += batchSize) {
        if (_server == null) break;
        final end = (i + batchSize < candidates.length) ? i + batchSize : candidates.length;
        final batch = candidates.sublist(i, end);
        final results = await Future.wait(
          batch.map((ip) => _probePeerEndpoint(ip, preferredHttpPort)),
        );
        for (final ok in results) {
          if (ok) foundCount++;
        }
      }
    } catch (_) {
    } finally {
      _isScanning = false;
    }
    return foundCount;
  }

  Future<bool> _probePeerEndpoint(String ipAddress, int port) async {
    final id = _identitySupplier?.call();
    if (id == null || id.wifiSyncKey.isEmpty || _server == null) return false;

    final client = HttpClient()..connectionTimeout = const Duration(milliseconds: 350);
    try {
      final cabTag = _cabinetTag(id.cabinetId, id.wifiSyncKey);
      final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final sig = _sign(id.wifiSyncKey, 'DISC|$cabTag|$ts');

      final req = await client.get(ipAddress, port, '/v1/discover');
      req.headers.set('x-docpocket-cabtag', cabTag);
      req.headers.set('x-docpocket-ts', ts);
      req.headers.set('x-docpocket-sig', sig);

      final resp = await req.close().timeout(const Duration(milliseconds: 650));
      if (resp.statusCode != HttpStatus.ok) return false;

      final body = await utf8.decoder.bind(resp).join();
      final map = json.decode(body) as Map<String, dynamic>;
      final respTag = map['cabTag']?.toString() ?? '';
      final respTs = map['ts']?.toString() ?? '';
      final peerDeviceId = map['deviceId']?.toString() ?? '';
      final peerPort = (map['httpPort'] as num?)?.toInt() ?? port;
      final peerRev = map['revision']?.toString() ?? '';
      final respSig = map['sig']?.toString() ?? '';

      if (peerDeviceId.isEmpty || peerDeviceId == id.deviceId) return false;
      if (!_constTimeEquals(respTag, cabTag)) return false;
      final expectedSig = _sign(
        id.wifiSyncKey,
        'DISCRESP|$respTag|$respTs|$peerDeviceId|$peerPort|$peerRev',
      );
      if (!_constTimeEquals(respSig, expectedSig)) return false;

      _onPeerDiscovered?.call(
        WifiPeerInfo(
          deviceId: peerDeviceId,
          displayName: map['displayName']?.toString() ?? 'Poste DocPocket',
          roleLabel: map['role']?.toString() ?? 'Cabinet',
          ipAddress: ipAddress,
          port: peerPort,
          lastRevision: peerRev,
          lastSeenAt: DateTime.now(),
        ),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }

  void _handleUdpEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final datagram = _udpSocket?.receive();
    if (datagram == null) return;

    final id = _identitySupplier?.call();
    if (id == null || id.wifiSyncKey.isEmpty) return;

    try {
      final map = json.decode(utf8.decode(datagram.data)) as Map<String, dynamic>;
      if (map['v'] != 1) return;

      final dev = map['dev']?.toString() ?? '';
      if (dev.isEmpty || dev == id.deviceId) return;

      final cabTag = map['cabTag']?.toString() ?? '';
      final expectedTag = _cabinetTag(id.cabinetId, id.wifiSyncKey);
      if (!_constTimeEquals(cabTag, expectedTag)) return;

      final ts = map['ts'];
      final port = map['port'];
      final rev = map['rev']?.toString() ?? '';
      final sig = map['sig']?.toString() ?? '';
      if (ts is! int || port is! int || port <= 0 || port > 65535) return;

      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if ((nowSec - ts).abs() > 300) return;

      final expectedSig = _sign(id.wifiSyncKey, '$dev|$cabTag|$port|$rev|$ts');
      if (!_constTimeEquals(sig, expectedSig)) return;

      // Répondre immédiatement en unicast pour une détection instantanée dans les deux sens
      if (map['reply'] != true && _udpSocket != null && _server != null) {
        try {
          final replyPacket = _buildBeaconPacket(
            id: id,
            httpPort: _server!.port,
            isReply: true,
          );
          _udpSocket!.send(replyPacket, datagram.address, discoveryPort);
        } catch (_) {}
      }

      _onPeerDiscovered?.call(
        WifiPeerInfo(
          deviceId: dev,
          displayName: map['name']?.toString() ?? 'Poste DocPocket',
          roleLabel: map['role']?.toString() ?? 'Cabinet',
          ipAddress: datagram.address.address,
          port: port,
          lastRevision: rev,
          lastSeenAt: DateTime.now(),
        ),
      );
    } catch (_) {}
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    final res = request.response;
    res.headers.contentType = ContentType.json;

    final id = _identitySupplier?.call();
    if (id == null || id.wifiSyncKey.isEmpty) {
      res.statusCode = HttpStatus.serviceUnavailable;
      res.write(json.encode({'error': 'unauthenticated'}));
      await res.close();
      return;
    }

    final expectedTag = _cabinetTag(id.cabinetId, id.wifiSyncKey);

    try {
      if (request.method == 'GET' && request.uri.path == '/v1/discover') {
        final reqCabTag = request.headers.value('x-docpocket-cabtag') ?? '';
        final reqTsStr = request.headers.value('x-docpocket-ts') ?? '';
        final reqSig = request.headers.value('x-docpocket-sig') ?? '';
        final reqTs = int.tryParse(reqTsStr);
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final expectedSig = _sign(id.wifiSyncKey, 'DISC|$reqCabTag|$reqTsStr');

        if (!_constTimeEquals(reqCabTag, expectedTag) ||
            reqTs == null ||
            (nowSec - reqTs).abs() > 300 ||
            !_constTimeEquals(reqSig, expectedSig)) {
          res.statusCode = HttpStatus.forbidden;
          res.write(json.encode({'error': 'forbidden'}));
          await res.close();
          return;
        }

        final myRev = _revisionSupplier?.call() ?? '';
        final myPort = _server?.port ?? preferredHttpPort;
        final respTs = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
        final respSig = _sign(
          id.wifiSyncKey,
          'DISCRESP|$expectedTag|$respTs|${id.deviceId}|$myPort|$myRev',
        );

        res.statusCode = HttpStatus.ok;
        res.write(
          json.encode({
            'cabTag': expectedTag,
            'ts': respTs,
            'deviceId': id.deviceId,
            'displayName': id.displayName,
            'role': id.roleLabel,
            'httpPort': myPort,
            'revision': myRev,
            'sig': respSig,
          }),
        );
        await res.close();
        return;
      }

      if (request.method == 'POST' && request.uri.path == '/v1/sync') {
        final bodyStr = await utf8.decoder.bind(request).join();
        final reqCabTag = request.headers.value('x-docpocket-cabtag') ?? '';
        final reqTsStr = request.headers.value('x-docpocket-ts') ?? '';
        final reqSig = request.headers.value('x-docpocket-sig') ?? '';
        final reqTs = int.tryParse(reqTsStr);

        final bodyHash = sha256.convert(utf8.encode(bodyStr)).toString();
        final expectedSig = _sign(id.wifiSyncKey, 'SYNC|$reqCabTag|$reqTsStr|$bodyHash');
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

        if (!_constTimeEquals(reqCabTag, expectedTag) ||
            reqTs == null ||
            (nowSec - reqTs).abs() > 300 ||
            !_constTimeEquals(reqSig, expectedSig)) {
          res.statusCode = HttpStatus.forbidden;
          res.write(json.encode({'error': 'forbidden'}));
          await res.close();
          return;
        }

        final reqPayload = json.decode(bodyStr) as Map<String, dynamic>;
        final peerDeviceId = reqPayload['deviceId']?.toString() ?? '';
        final peerName = reqPayload['displayName']?.toString() ?? 'Poste Wi-Fi';
        final peerRole = reqPayload['role']?.toString() ?? 'Cabinet';
        final peerPort = (reqPayload['httpPort'] as num?)?.toInt() ?? preferredHttpPort;
        final peerRev = reqPayload['revision']?.toString() ?? '';
        final remoteAction = reqPayload['action']?.toString();
        final remoteStockJson = reqPayload['stockJson']?.toString() ?? '';

        if (remoteStockJson.isNotEmpty && _remoteConsumer != null) {
          await _remoteConsumer!(remoteStockJson, remoteAction);
        }

        if (peerDeviceId.isNotEmpty && peerDeviceId != id.deviceId) {
          final remoteIp = request.connectionInfo?.remoteAddress.address ?? '';
          if (remoteIp.isNotEmpty) {
            _onPeerDiscovered?.call(
              WifiPeerInfo(
                deviceId: peerDeviceId,
                displayName: peerName,
                roleLabel: peerRole,
                ipAddress: remoteIp,
                port: peerPort,
                lastRevision: peerRev,
                lastSeenAt: DateTime.now(),
                lastSyncedAt: DateTime.now(),
              ),
            );
          }
        }

        final myStockJson = _payloadSupplier != null ? await _payloadSupplier!() : '{}';
        final myRev = _revisionSupplier?.call() ?? '';
        final respTs = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
        final stockHash = sha256.convert(utf8.encode(myStockJson)).toString();
        final respSig = _sign(id.wifiSyncKey, 'RESP|$expectedTag|$respTs|$stockHash');

        res.statusCode = HttpStatus.ok;
        res.write(
          json.encode({
            'cabTag': expectedTag,
            'ts': respTs,
            'deviceId': id.deviceId,
            'displayName': id.displayName,
            'role': id.roleLabel,
            'httpPort': _server?.port ?? preferredHttpPort,
            'revision': myRev,
            'stockJson': myStockJson,
            'sig': respSig,
          }),
        );
        await res.close();
        return;
      }

      res.statusCode = HttpStatus.notFound;
      res.write(json.encode({'error': 'not_found'}));
      await res.close();
    } catch (e) {
      res.statusCode = HttpStatus.badRequest;
      res.write(json.encode({'error': 'bad_request'}));
      await res.close();
    }
  }

  @override
  Future<bool> syncWithEndpoint({
    required String ipAddress,
    required int port,
    String? actionDescription,
  }) async {
    final id = _identitySupplier?.call();
    final server = _server;
    if (id == null || id.wifiSyncKey.isEmpty || server == null) return false;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final cabTag = _cabinetTag(id.cabinetId, id.wifiSyncKey);
      final ts = (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      final myStockJson = _payloadSupplier != null ? await _payloadSupplier!() : '{}';
      final myRev = _revisionSupplier?.call() ?? '';

      final bodyStr = json.encode({
        'deviceId': id.deviceId,
        'displayName': id.displayName,
        'role': id.roleLabel,
        'httpPort': server.port,
        'revision': myRev,
        'action': actionDescription ?? 'Synchronisation Wi-Fi locale',
        'stockJson': myStockJson,
      });

      final bodyHash = sha256.convert(utf8.encode(bodyStr)).toString();
      final sig = _sign(id.wifiSyncKey, 'SYNC|$cabTag|$ts|$bodyHash');

      final req = await client.post(ipAddress, port, '/v1/sync');
      req.headers.contentType = ContentType.json;
      req.headers.set('x-docpocket-cabtag', cabTag);
      req.headers.set('x-docpocket-ts', ts);
      req.headers.set('x-docpocket-sig', sig);
      req.add(utf8.encode(bodyStr));

      final resp = await req.close().timeout(const Duration(seconds: 8));
      if (resp.statusCode != HttpStatus.ok) return false;

      final respStr = await utf8.decoder.bind(resp).join();
      final map = json.decode(respStr) as Map<String, dynamic>;

      final respTag = map['cabTag']?.toString() ?? '';
      final respTs = map['ts']?.toString() ?? '';
      final respStockJson = map['stockJson']?.toString() ?? '';
      final respSig = map['sig']?.toString() ?? '';

      if (!_constTimeEquals(respTag, cabTag)) return false;
      final respHash = sha256.convert(utf8.encode(respStockJson)).toString();
      final expectedRespSig = _sign(id.wifiSyncKey, 'RESP|$respTag|$respTs|$respHash');
      if (!_constTimeEquals(respSig, expectedRespSig)) return false;

      if (respStockJson.isNotEmpty && _remoteConsumer != null) {
        await _remoteConsumer!(respStockJson, null);
      }

      final peerDeviceId = map['deviceId']?.toString() ?? '';
      if (peerDeviceId.isNotEmpty && peerDeviceId != id.deviceId) {
        _onPeerDiscovered?.call(
          WifiPeerInfo(
            deviceId: peerDeviceId,
            displayName: map['displayName']?.toString() ?? 'Poste Wi-Fi',
            roleLabel: map['role']?.toString() ?? 'Cabinet',
            ipAddress: ipAddress,
            port: port,
            lastRevision: map['revision']?.toString() ?? '',
            lastSeenAt: DateTime.now(),
            lastSyncedAt: DateTime.now(),
          ),
        );
      }
      return true;
    } catch (e) {
      debugPrint('[WifiSyncEngine] Échec synchro vers $ipAddress:$port ($e)');
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
