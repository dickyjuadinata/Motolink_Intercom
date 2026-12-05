import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LicenseResult {
  final bool valid;
  final String message;
  final String? expiry;

  LicenseResult({required this.valid, required this.message, this.expiry});
}

class LicenseService {
  static const _deviceIdKey = 'motolink_device_id';
  static const _licenseKey = 'motolink_license_key';

  // Public Key (Only verifies keys signed by your private generator)
  static const List<int> _publicKeyBytes = [
    188, 36, 49, 77, 113, 44, 235, 142,
    12, 179, 11, 199, 202, 68, 159, 134,
    15, 43, 2, 54, 53, 12, 72, 132,
    74, 230, 37, 167, 56, 160, 211, 129,
  ];

  static Future<String> getOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString(_deviceIdKey);
    if (id == null || id.isEmpty) {
      const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      final rng = Random.secure();
      String part(int n) =>
          List.generate(n, (_) => chars[rng.nextInt(chars.length)]).join();
      id = 'ML-${part(4)}-${part(4)}';
      await prefs.setString(_deviceIdKey, id);
    }
    return id;
  }

  static Future<LicenseResult> checkSavedLicense() async {
    final prefs = await SharedPreferences.getInstance();
    final savedKey = prefs.getString(_licenseKey);
    final deviceId = await getOrCreateDeviceId();
    if (savedKey == null || savedKey.isEmpty) {
      return LicenseResult(valid: false, message: 'No license activated.');
    }
    return verifyKey(savedKey, deviceId);
  }

  static Future<LicenseResult> activateLicense(String rawKey) async {
    final deviceId = await getOrCreateDeviceId();
    final res = await verifyKey(rawKey, deviceId);
    if (res.valid) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_licenseKey, rawKey.trim());
    }
    return res;
  }

  static Future<LicenseResult> verifyKey(String rawKey, String deviceId) async {
    try {
      final parts = rawKey.trim().split('.');
      if (parts.length != 3 || parts[0] != 'ML1') {
        return LicenseResult(valid: false, message: 'Invalid license format.');
      }

      final payloadB64 = parts[1];
      final sigBytes = base64Url.decode(base64Url.normalize(parts[2]));

      final algorithm = Ed25519();
      final publicKey = SimplePublicKey(
        _publicKeyBytes,
        type: KeyPairType.ed25519,
      );

      final isAuthentic = await algorithm.verify(
        utf8.encode(payloadB64),
        signature: Signature(sigBytes, publicKey: publicKey),
      );

      if (!isAuthentic) {
        return LicenseResult(valid: false, message: 'Invalid license signature.');
      }

      final payloadJson = utf8.decode(base64Url.decode(base64Url.normalize(payloadB64)));
      final data = jsonDecode(payloadJson) as Map<String, dynamic>;

      if (data['d'] != deviceId) {
        return LicenseResult(valid: false, message: 'License belongs to another device.');
      }

      final expiry = data['e'] as String? ?? '';
      if (expiry != 'LIFETIME') {
        final expDate = DateTime.tryParse(expiry);
        if (expDate == null || DateTime.now().isAfter(expDate.add(const Duration(days: 1)))) {
          return LicenseResult(valid: false, message: 'License expired on $expiry.');
        }
      }

      return LicenseResult(valid: true, message: 'Licensed ($expiry)', expiry: expiry);
    } catch (_) {
      return LicenseResult(valid: false, message: 'Could not verify license key.');
    }
  }
}
