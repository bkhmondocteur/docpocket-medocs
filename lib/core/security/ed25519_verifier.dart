import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

/// Vérificateur cryptographique Ed25519 (RFC 8032) en Dart pur.
/// Permet la validation hors-ligne des licences DPM2 signées par l'éditeur.
class Ed25519Verifier {
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l = (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d = _mod(
    BigInt.from(-121665) * _modInverse(BigInt.from(121666), _p),
    _p,
  );
  static final BigInt _i = _modPow(
    BigInt.two,
    (_p - BigInt.one) >> 2,
    _p,
  );

  // Point de base B de la courbe Ed25519 (y = 4/5 mod p, x > 0)
  static final BigInt _by = _mod(BigInt.from(4) * _modInverse(BigInt.from(5), _p), _p);
  static final BigInt _bx = _recoverX(_by, false)!;
  static final _ExtPoint _basePoint = _ExtPoint(
    _bx,
    _by,
    BigInt.one,
    _mod(_bx * _by, _p),
  );

  /// Vérifie une signature Ed25519 détachée (64 octets) pour [message] avec la clé publique [publicKey32] (32 octets).
  static bool verify({
    required Uint8List message,
    required Uint8List signature,
    required Uint8List publicKey32,
  }) {
    if (signature.length != 64 || publicKey32.length != 32) return false;

    final aPoint = _decodePoint(publicKey32);
    if (aPoint == null) return false;

    final rBytes = signature.sublist(0, 32);
    final rPoint = _decodePoint(rBytes);
    if (rPoint == null) return false;

    final sScalar = _decodeLittleEndian(signature.sublist(32, 64));
    if (sScalar >= _l) return false;

    // h = SHA-512(R || A || M) mod L
    final digestInput = BytesBuilder(copy: false)
      ..add(rBytes)
      ..add(publicKey32)
      ..add(message);
    final hBytes = Uint8List.fromList(sha512.convert(digestInput.takeBytes()).bytes);
    final hScalar = _decodeLittleEndian(hBytes) % _l;

    // Vérification cofactorless (RFC 8032 §5.1.7) : [8](S*B - R - h*A) == 0
    // Equivalente à [8](S*B) == [8](R + h*A)
    final sb = _scalarMul(_basePoint, sScalar);
    final ha = _scalarMul(aPoint, hScalar);
    final rhs = _add(rPoint, ha);

    final lhs8 = _mulBy8(sb);
    final rhs8 = _mulBy8(rhs);
    return _pointsEqual(lhs8, rhs8);
  }

  /// Extrait la clé publique brute (32 octets) depuis un encodage SPKI base64url (44 octets DER) ou raw 32 octets.
  static Uint8List decodeSpkiPublicKey(String base64UrlKey) {
    final normalized = base64Url.normalize(base64UrlKey.trim());
    final der = base64Url.decode(normalized);
    if (der.length == 32) return der;
    // Préfixe DER SubjectPublicKeyInfo Ed25519 standard : 12 octets avant les 32 octets bruts
    if (der.length == 44) {
      return Uint8List.fromList(der.sublist(12));
    }
    throw ArgumentError('Clé publique Ed25519 invalide (${der.length} octets)');
  }

  static BigInt _mod(BigInt v, BigInt m) {
    final r = v % m;
    return r.isNegative ? r + m : r;
  }

  static BigInt _modPow(BigInt base, BigInt exp, BigInt m) => base.modPow(exp, m);

  static BigInt _modInverse(BigInt a, BigInt m) => _mod(a, m).modInverse(m);

  static BigInt _decodeLittleEndian(List<int> bytes) {
    var result = BigInt.zero;
    for (var idx = bytes.length - 1; idx >= 0; idx--) {
      result = (result << 8) | BigInt.from(bytes[idx]);
    }
    return result;
  }

  static BigInt? _recoverX(BigInt y, bool signBit) {
    if (y >= _p) return null;
    final y2 = _mod(y * y, _p);
    final u = _mod(y2 - BigInt.one, _p);
    final v = _mod(_d * y2 + BigInt.one, _p);
    final v3 = _mod(v * v * v, _p);
    final v7 = _mod(v3 * v3 * v, _p);
    var x = _mod(u * v3 * _modPow(_mod(u * v7, _p), (_p - BigInt.from(5)) >> 3, _p), _p);

    final vx2 = _mod(v * x * x, _p);
    if (vx2 == u) {
      // ok
    } else if (vx2 == _mod(-u, _p)) {
      x = _mod(x * _i, _p);
    } else {
      return null;
    }

    if (x == BigInt.zero && signBit) return null;
    if (x.isOdd != signBit) {
      x = _mod(_p - x, _p);
    }
    return x;
  }

  static _ExtPoint? _decodePoint(List<int> bytes) {
    if (bytes.length != 32) return null;
    final copy = Uint8List.fromList(bytes);
    final signBit = (copy[31] & 0x80) != 0;
    copy[31] &= 0x7F;
    final y = _decodeLittleEndian(copy);
    final x = _recoverX(y, signBit);
    if (x == null) return null;
    return _ExtPoint(x, y, BigInt.one, _mod(x * y, _p));
  }

  static _ExtPoint _add(_ExtPoint p1, _ExtPoint p2) {
    final a = _mod((p1.y - p1.x) * (p2.y - p2.x), _p);
    final b = _mod((p1.y + p1.x) * (p2.y + p2.x), _p);
    final c = _mod(BigInt.two * p1.t * p2.t * _d, _p);
    final d = _mod(BigInt.two * p1.z * p2.z, _p);
    final e = _mod(b - a, _p);
    final f = _mod(d - c, _p);
    final g = _mod(d + c, _p);
    final h = _mod(b + a, _p);
    return _ExtPoint(
      _mod(e * f, _p),
      _mod(g * h, _p),
      _mod(f * g, _p),
      _mod(e * h, _p),
    );
  }

  static _ExtPoint _double(_ExtPoint p1) {
    final a = _mod(p1.x * p1.x, _p);
    final b = _mod(p1.y * p1.y, _p);
    final c = _mod(BigInt.two * p1.z * p1.z, _p);
    final h = _mod(a + b, _p);
    final xPlusY = p1.x + p1.y;
    final e = _mod(h - _mod(xPlusY * xPlusY, _p), _p);
    final g = _mod(a - b, _p);
    final f = _mod(c + g, _p);
    return _ExtPoint(
      _mod(e * f, _p),
      _mod(g * h, _p),
      _mod(f * g, _p),
      _mod(e * h, _p),
    );
  }

  static _ExtPoint _scalarMul(_ExtPoint point, BigInt scalar) {
    var result = _ExtPoint(BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);
    var temp = point;
    var s = scalar;
    while (s > BigInt.zero) {
      if (s.isOdd) {
        result = _add(result, temp);
      }
      temp = _double(temp);
      s >>= 1;
    }
    return result;
  }

  static _ExtPoint _mulBy8(_ExtPoint p1) => _double(_double(_double(p1)));

  static bool _pointsEqual(_ExtPoint p1, _ExtPoint p2) {
    final lhsX = _mod(p1.x * p2.z, _p);
    final rhsX = _mod(p2.x * p1.z, _p);
    final lhsY = _mod(p1.y * p2.z, _p);
    final rhsY = _mod(p2.y * p1.z, _p);
    return lhsX == rhsX && lhsY == rhsY;
  }
}

class _ExtPoint {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;

  const _ExtPoint(this.x, this.y, this.z, this.t);
}
