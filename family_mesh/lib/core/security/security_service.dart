import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Servicio central de Criptografía, Seguridad y Endurecimiento para FamilyMesh
class SecurityService {
  static final SecurityService _instance = SecurityService._internal();
  factory SecurityService() => _instance;
  SecurityService._internal();

  // Salt heredado (formato v1). Solo se usa para verificar hashes antiguos.
  static const String _defaultPinSalt = 'FamilyMesh_Salt_2026_Secure';

  /// Iteraciones PBKDF2-HMAC-SHA256 para el PIN parental. Un PIN de 4 dígitos
  /// tiene solo 10.000 combinaciones: el coste por intento es la única defensa
  /// si alguien extrae el hash del dispositivo.
  static const int pinIterations = 60000;

  static const String _prefFailedAttempts = 'security_failed_attempts';
  static const String _prefLockoutUntil = 'security_lockout_until';

  // ---------------------------------------------------------------------------
  // CONTROL DE FUERZA BRUTA Y BLOQUEO TEMPORAL (RATE LIMITING / LOCKOUT)
  // ---------------------------------------------------------------------------
  int _failedAttempts = 0;
  DateTime? _lockoutUntil;

  int get failedAttempts => _failedAttempts;

  bool get isLockedOut {
    if (_lockoutUntil == null) return false;
    final now = DateTime.now();
    if (now.isBefore(_lockoutUntil!)) {
      return true;
    }
    // El bloqueo expiró
    _lockoutUntil = null;
    return false;
  }

  int get remainingLockoutSeconds {
    if (_lockoutUntil == null) return 0;
    final diff = _lockoutUntil!.difference(DateTime.now()).inSeconds;
    return diff > 0 ? diff : 0;
  }

  /// Registra un intento fallido y calcula penalización progresiva
  /// 3 a 4 intentos -> 30 segundos
  /// 5 o más intentos -> 60 segundos
  void recordFailedAttempt() {
    _failedAttempts++;
    if (_failedAttempts >= 5) {
      _lockoutUntil = DateTime.now().add(const Duration(seconds: 60));
    } else if (_failedAttempts >= 3) {
      _lockoutUntil = DateTime.now().add(const Duration(seconds: 30));
    }
    _persistLockoutState();
  }

  /// Reinicia los intentos tras un desbloqueo exitoso
  void resetAttempts() {
    _failedAttempts = 0;
    _lockoutUntil = null;
    _persistLockoutState();
  }

  /// Restaura contador y bloqueo guardados, para que cerrar y reabrir la app
  /// no reinicie la penalización anti-fuerza bruta.
  Future<void> loadPersistedLockout() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _failedAttempts = prefs.getInt(_prefFailedAttempts) ?? _failedAttempts;
      final until = prefs.getInt(_prefLockoutUntil);
      _lockoutUntil = until != null ? DateTime.fromMillisecondsSinceEpoch(until) : _lockoutUntil;
    } catch (_) {}
  }

  Future<void> _persistLockoutState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_prefFailedAttempts, _failedAttempts);
      if (_lockoutUntil != null) {
        await prefs.setInt(_prefLockoutUntil, _lockoutUntil!.millisecondsSinceEpoch);
      } else {
        await prefs.remove(_prefLockoutUntil);
      }
    } catch (_) {
      // Sin almacenamiento disponible (tests): el bloqueo sigue funcionando en memoria
    }
  }

  /// Para uso en pruebas unitarias
  void setLockoutForTesting({required int failedAttempts, DateTime? lockoutUntil}) {
    _failedAttempts = failedAttempts;
    _lockoutUntil = lockoutUntil;
  }

  // ---------------------------------------------------------------------------
  // HASHING DE PIN PARENTAL Y COMPARACIÓN EN TIEMPO CONSTANTE
  // ---------------------------------------------------------------------------

  /// Genera un hash SHA-256 con salt del PIN numérico (formato heredado v1).
  /// Para PINs nuevos usar [hashPinSecure].
  static String hashPin(String pin, {String salt = _defaultPinSalt}) {
    final cleanPin = pin.trim();
    final bytes = utf8.encode('$salt:$cleanPin');
    final digest = sha256.convert(bytes);
    return digest.toString();
  }

  /// Hash robusto del PIN: PBKDF2-HMAC-SHA256 con salt aleatorio por dispositivo.
  /// Formato: `pbkdf2_sha256$<iteraciones>$<salt base64>$<hash hex>`
  static String hashPinSecure(String pin, {int iterations = pinIterations, List<int>? salt}) {
    final saltBytes = salt ?? randomBytes(16);
    final derived = pbkdf2Sha256(utf8.encode(pin.trim()), saltBytes, iterations, 32);
    return 'pbkdf2_sha256\$$iterations\$${base64Url.encode(saltBytes)}\$${_hex(derived)}';
  }

  /// PBKDF2 con HMAC-SHA256 (RFC 8018)
  static List<int> pbkdf2Sha256(List<int> password, List<int> salt, int iterations, int keyLength) {
    final hmac = Hmac(sha256, password);
    final blocks = (keyLength / 32).ceil();
    final out = BytesBuilder();
    for (var block = 1; block <= blocks; block++) {
      final blockIndex = [
        (block >> 24) & 0xff,
        (block >> 16) & 0xff,
        (block >> 8) & 0xff,
        block & 0xff,
      ];
      var u = hmac.convert([...salt, ...blockIndex]).bytes;
      final t = List<int>.from(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < t.length; j++) {
          t[j] ^= u[j];
        }
      }
      out.add(t);
    }
    return out.toBytes().sublist(0, keyLength);
  }

  /// Verifica si el PIN ingresado coincide con el PIN configurado.
  /// Acepta hash PBKDF2 (actual), hash SHA-256 v1 (heredado) o PIN en claro (solo tests).
  /// Utiliza comparación en tiempo constante para mitigar ataques de temporización (timing attacks).
  static bool verifyPin({
    required String enteredPin,
    required String storedPinOrHash,
    String salt = _defaultPinSalt,
  }) {
    final cleanEntered = enteredPin.trim();
    if (cleanEntered.isEmpty) return false;

    if (storedPinOrHash.startsWith('pbkdf2_sha256\$')) {
      final parts = storedPinOrHash.split('\$');
      if (parts.length != 4) return false;
      final iterations = int.tryParse(parts[1]);
      if (iterations == null || iterations < 1) return false;
      final saltBytes = base64Url.decode(parts[2]);
      final expected = parts[3];
      final derived = pbkdf2Sha256(utf8.encode(cleanEntered), saltBytes, iterations, expected.length ~/ 2);
      return fixedTimeEquals(_hex(derived), expected.toLowerCase());
    }

    // Si el PIN almacenado ya es un hash SHA-256 (64 caracteres hexadecimales)
    if (storedPinOrHash.length == 64 && RegExp(r'^[a-fA-F0-9]{64}$').hasMatch(storedPinOrHash)) {
      final enteredHash = hashPin(cleanEntered, salt: salt);
      return fixedTimeEquals(enteredHash, storedPinOrHash.toLowerCase());
    }

    // PIN en texto plano (solo pruebas/compatibilidad; nunca se persiste así)
    final cleanStored = storedPinOrHash.trim();
    return fixedTimeEquals(cleanEntered, cleanStored);
  }

  // ---------------------------------------------------------------------------
  // SECRETOS ALEATORIOS Y TOKENS DE ACCESO
  // ---------------------------------------------------------------------------

  static List<int> randomBytes(int length) {
    final rnd = Random.secure();
    return List<int>.generate(length, (_) => rnd.nextInt(256));
  }

  /// Clave familiar aleatoria (256 bits) que se reparte por QR al emparejar
  static String generateFamilySecret() => base64Url.encode(randomBytes(32)).replaceAll('=', '');

  /// Token corto para el portal micro-web de un nodo concreto (se guarda como
  /// marcador en el navegador del teléfono básico). Derivado de la clave familiar.
  static String webAccessToken({required String nodeId, required String secretKey}) {
    return generateHmacSignature(payload: 'web:$nodeId', secretKey: secretKey).substring(0, 12);
  }

  static String _hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// Comparación en tiempo constante para evitar ataques de canal lateral (Timing Attacks)
  static bool fixedTimeEquals(String a, String b) {
    if (a.length != b.length) {
      return false;
    }
    int result = 0;
    for (int i = 0; i < a.length; i++) {
      result |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return result == 0;
  }

  // ---------------------------------------------------------------------------
  // SANITIZACIÓN HTML Y PREVENCIÓN DE XSS (MICRO-WEB KAIOS)
  // ---------------------------------------------------------------------------

  /// Sanitiza cadenas para prevenir Cross-Site Scripting (XSS) en plantillas HTML
  static String sanitizeHtml(String input) {
    return htmlEscape.convert(input.trim());
  }

  /// Valida y trunca el texto de un mensaje para evitar ataques de desbordamiento
  static String sanitizeAndTruncateText(String input, {int maxLength = 500}) {
    final clean = input.replaceAll(RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]'), '');
    if (clean.length > maxLength) {
      return clean.substring(0, maxLength);
    }
    return clean;
  }

  // ---------------------------------------------------------------------------
  // FIRMAS CRIPTOGRÁFICAS HMAC PARA INTEGRIDAD P2P
  // ---------------------------------------------------------------------------

  /// Genera una firma HMAC-SHA256 para garantizar la integridad de un payload JSON
  static String generateHmacSignature({
    required String payload,
    required String secretKey,
  }) {
    final keyBytes = utf8.encode(secretKey);
    final hmac = Hmac(sha256, keyBytes);
    final digest = hmac.convert(utf8.encode(payload));
    return digest.toString();
  }

  /// Verifica la firma HMAC-SHA256 de un payload en tiempo constante
  static bool verifyHmacSignature({
    required String payload,
    required String signature,
    required String secretKey,
  }) {
    final expectedSignature = generateHmacSignature(payload: payload, secretKey: secretKey);
    return fixedTimeEquals(expectedSignature, signature);
  }
}
