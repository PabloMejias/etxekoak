import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../security/security_service.dart';

/// Datos que viajan en el QR del Home Hub para emparejar un móvil nuevo
class PairingPayload {
  final String hubId;
  final String hubName;
  final String ip;
  final int port;
  final String familySecret;

  /// Dirección para conectarse desde fuera de casa (p. ej. IP de Tailscale del Hub)
  final String? remoteAddress;

  const PairingPayload({
    required this.hubId,
    required this.hubName,
    required this.ip,
    required this.port,
    required this.familySecret,
    this.remoteAddress,
  });

  String toUri() => Uri(
        scheme: 'familymesh',
        host: 'pair',
        queryParameters: {
          'hub': hubId,
          'name': hubName,
          'ip': ip,
          'port': '$port',
          'k': familySecret,
          if (remoteAddress != null && remoteAddress!.isNotEmpty) 'remote': remoteAddress!,
        },
      ).toString();

  static PairingPayload? tryParse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'familymesh' || uri.host != 'pair') return null;
    final q = uri.queryParameters;
    final secret = q['k'];
    final ip = q['ip'];
    final hub = q['hub'];
    if (secret == null || secret.length < 32 || ip == null || hub == null) return null;
    return PairingPayload(
      hubId: hub,
      hubName: q['name'] ?? 'Home Hub',
      ip: ip,
      port: int.tryParse(q['port'] ?? '') ?? 8765,
      familySecret: secret,
      remoteAddress: q['remote'],
    );
  }
}

/// Identidad persistente de este dispositivo dentro de la red familiar.
///
/// - `nodeId` aleatorio y estable (antes era un literal fijo igual en todos los móviles).
/// - Clave familiar en almacenamiento seguro (Keychain / Keystore).
class FamilyIdentity {
  static const _kNodeId = 'identity_node_id';
  static const _kName = 'identity_device_name';
  static const _kHubIp = 'pairing_hub_ip';
  static const _kHubPort = 'pairing_hub_port';
  static const _kHubId = 'pairing_hub_id';
  static const _kHubName = 'pairing_hub_name';
  static const _kRemote = 'pairing_remote_address';
  static const _kSecret = 'family_secret';

  static const FlutterSecureStorage _secure = FlutterSecureStorage();

  String nodeId;
  String deviceName;
  String? familySecret;
  String? hubId;
  String? hubName;
  String? hubIp;
  int hubPort;
  String? remoteAddress;

  FamilyIdentity({
    required this.nodeId,
    required this.deviceName,
    this.familySecret,
    this.hubId,
    this.hubName,
    this.hubIp,
    this.hubPort = 8765,
    this.remoteAddress,
  });

  bool get isPaired => familySecret != null && hubIp != null;

  static Future<FamilyIdentity> load() async {
    final prefs = await SharedPreferences.getInstance();
    var nodeId = prefs.getString(_kNodeId);
    if (nodeId == null) {
      nodeId = 'node_${const Uuid().v4()}';
      await prefs.setString(_kNodeId, nodeId);
    }
    return FamilyIdentity(
      nodeId: nodeId,
      deviceName: prefs.getString(_kName) ?? 'Mi móvil',
      familySecret: await _readSecret(),
      hubId: prefs.getString(_kHubId),
      hubName: prefs.getString(_kHubName),
      hubIp: prefs.getString(_kHubIp),
      hubPort: prefs.getInt(_kHubPort) ?? 8765,
      remoteAddress: prefs.getString(_kRemote),
    );
  }

  /// Clave familiar del Hub; si este dispositivo aún no tiene, se genera una nueva
  Future<String> ensureFamilySecret() async {
    final existing = familySecret;
    if (existing != null) return existing;
    final secret = SecurityService.generateFamilySecret();
    familySecret = secret;
    await _writeSecret(secret);
    return secret;
  }

  Future<void> setDeviceName(String name) async {
    deviceName = name;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kName, name);
  }

  Future<void> setRemoteAddress(String? address) async {
    remoteAddress = (address == null || address.trim().isEmpty) ? null : address.trim();
    final prefs = await SharedPreferences.getInstance();
    if (remoteAddress == null) {
      await prefs.remove(_kRemote);
    } else {
      await prefs.setString(_kRemote, remoteAddress!);
    }
  }

  Future<void> applyPairing(PairingPayload payload) async {
    familySecret = payload.familySecret;
    hubId = payload.hubId;
    hubName = payload.hubName;
    hubIp = payload.ip;
    hubPort = payload.port;
    await _writeSecret(payload.familySecret);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kHubId, payload.hubId);
    await prefs.setString(_kHubName, payload.hubName);
    await prefs.setString(_kHubIp, payload.ip);
    await prefs.setInt(_kHubPort, payload.port);
    if (payload.remoteAddress != null) await setRemoteAddress(payload.remoteAddress);
  }

  static Future<String?> _readSecret() async {
    try {
      return await _secure.read(key: _kSecret);
    } catch (_) {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_kSecret);
    }
  }

  static Future<void> _writeSecret(String secret) async {
    try {
      await _secure.write(key: _kSecret, value: secret);
    } catch (_) {
      // Plataformas sin almacenamiento seguro (tests de escritorio)
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kSecret, secret);
    }
  }
}
