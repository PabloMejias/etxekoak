import 'dart:collection';
import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

import '../p2p_network/network_models.dart';

/// Cifrado autenticado (AES-256-GCM) de las tramas P2P con la clave familiar.
///
/// Cada trama viaja como `{"v":1,"n":nonce,"c":cifrado,"m":mac}`. Solo los
/// dispositivos emparejados (que escanearon el QR del Home Hub) conocen la
/// clave, así que la trama es confidencial y no se puede adulterar ni forjar.
class FrameCipher {
  static const int version = 1;

  final AesGcm _algorithm = AesGcm.with256bits();
  final SecretKey _key;

  FrameCipher(String familySecret)
      : _key = SecretKey(
          crypto.sha256.convert(utf8.encode('familymesh-frame-v1:$familySecret')).bytes,
        );

  /// Indica si una trama recibida tiene formato cifrado
  static bool isSealedFrame(String raw) {
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map && decoded['v'] == version && decoded['c'] is String;
    } catch (_) {
      return false;
    }
  }

  Future<String> seal(P2PEnvelope envelope) async {
    final box = await _algorithm.encrypt(utf8.encode(envelope.encode()), secretKey: _key);
    return jsonEncode({
      'v': version,
      'n': base64.encode(box.nonce),
      'c': base64.encode(box.cipherText),
      'm': base64.encode(box.mac.bytes),
    });
  }

  /// Descifra y valida la trama. Devuelve `null` si la clave no coincide,
  /// la trama fue manipulada o no tiene formato válido.
  Future<P2PEnvelope?> open(String raw) async {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['v'] != version) return null;
      final box = SecretBox(
        base64.decode(decoded['c'] as String),
        nonce: base64.decode(decoded['n'] as String),
        mac: Mac(base64.decode(decoded['m'] as String)),
      );
      final clear = await _algorithm.decrypt(box, secretKey: _key);
      return P2PEnvelope.tryDecode(utf8.decode(clear));
    } catch (_) {
      return null;
    }
  }
}

/// Protección anti-repetición: rechaza tramas antiguas o ya vistas.
class ReplayGuard {
  final Duration maxSkew;
  final int capacity;
  final LinkedHashSet<String> _seen = LinkedHashSet<String>();

  // Margen amplio: un móvil viejo puede tener el reloj algo desincronizado
  ReplayGuard({this.maxSkew = const Duration(hours: 1), this.capacity = 4000});

  bool accept(P2PEnvelope envelope) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if ((now - envelope.timestamp).abs() > maxSkew.inMilliseconds) return false;
    if (!_seen.add(envelope.id)) return false;
    if (_seen.length > capacity) {
      _seen.remove(_seen.first);
    }
    return true;
  }
}
