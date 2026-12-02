import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

/// Server-signed QR payload. Times are Unix seconds.
class SignedQrPayload {
  const SignedQrPayload({
    required this.bookingId,
    required this.facilityId,
    required this.nbf,
    required this.exp,
    required this.nonce,
  });

  final String bookingId;
  final String facilityId;
  final int nbf;
  final int exp;
  final String nonce;

  DateTime get notBefore =>
      DateTime.fromMillisecondsSinceEpoch(nbf * 1000, isUtc: true);

  DateTime get expiresAt =>
      DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true);

  bool isInsideWindow(DateTime now) {
    final seconds = now.toUtc().millisecondsSinceEpoch ~/ 1000;
    return seconds >= nbf && seconds <= exp;
  }

  static SignedQrPayload? tryParse(String encoded) {
    try {
      final bytes = base64Url.decode(base64Url.normalize(encoded));
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map<String, dynamic>) return null;
      final bookingId = json['bookingId'];
      final facilityId = json['facilityId'];
      final nbf = json['nbf'];
      final exp = json['exp'];
      final nonce = json['nonce'];
      if (bookingId is! String ||
          bookingId.isEmpty ||
          facilityId is! String ||
          facilityId.isEmpty ||
          nbf is! int ||
          exp is! int ||
          nonce is! String) {
        return null;
      }
      if (exp <= nbf) return null;
      return SignedQrPayload(
        bookingId: bookingId,
        facilityId: facilityId,
        nbf: nbf,
        exp: exp,
        nonce: nonce,
      );
    } catch (_) {
      return null;
    }
  }
}

enum QrVerificationFailure {
  malformed,
  invalidSignature,
  wrongFacility,
  notYetValid,
  expired,
}

class QrVerificationResult {
  const QrVerificationResult._({this.payload, this.failure});

  const QrVerificationResult.valid(SignedQrPayload payload)
    : this._(payload: payload);

  const QrVerificationResult.failed(QrVerificationFailure failure)
    : this._(failure: failure);

  final SignedQrPayload? payload;
  final QrVerificationFailure? failure;

  bool get isValid => payload != null;

  String get message => switch (failure) {
    QrVerificationFailure.malformed => 'Invalid token format.',
    QrVerificationFailure.invalidSignature =>
      'Signature could not be verified.',
    QrVerificationFailure.wrongFacility => 'This pass belongs to another club.',
    QrVerificationFailure.notYetValid =>
      'Outside the validity window (opens 30 min before play).',
    QrVerificationFailure.expired =>
      'Outside the validity window (the slot has ended).',
    null => 'Signed pass is valid.',
  };
}

/// Verifies `base64url(payload).base64url(signature)` with Ed25519.
///
/// The public key is a raw 32-byte Ed25519 key encoded with base64url.
class QrTokenVerifier {
  QrTokenVerifier._();

  static final _algorithm = Ed25519();

  static Future<QrVerificationResult> verify({
    required String token,
    required String publicKey,
    String? expectedFacilityId,
    DateTime? now,
  }) async {
    final parts = token.trim().split('.');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      return const QrVerificationResult.failed(
        QrVerificationFailure.malformed,
      );
    }
    final payload = SignedQrPayload.tryParse(parts[0]);
    if (payload == null) {
      return const QrVerificationResult.failed(
        QrVerificationFailure.malformed,
      );
    }

    final signatureBytes = _decode(parts[1]);
    final keyBytes = _decode(publicKey);
    if (signatureBytes == null || keyBytes == null || keyBytes.length != 32) {
      return const QrVerificationResult.failed(
        QrVerificationFailure.invalidSignature,
      );
    }

    bool valid;
    try {
      valid = await _algorithm.verify(
        utf8.encode(parts[0]),
        signature: Signature(
          signatureBytes,
          publicKey: SimplePublicKey(
            keyBytes,
            type: KeyPairType.ed25519,
          ),
        ),
      );
    } catch (_) {
      valid = false;
    }
    if (!valid) {
      return const QrVerificationResult.failed(
        QrVerificationFailure.invalidSignature,
      );
    }

    if (expectedFacilityId != null && payload.facilityId != expectedFacilityId) {
      return const QrVerificationResult.failed(
        QrVerificationFailure.wrongFacility,
      );
    }
    if (!payload.isInsideWindow(now ?? DateTime.now())) {
      final seconds = (now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/
          1000;
      return QrVerificationResult.failed(
        seconds < payload.nbf
            ? QrVerificationFailure.notYetValid
            : QrVerificationFailure.expired,
      );
    }
    return QrVerificationResult.valid(payload);
  }

  static List<int>? _decode(String value) {
    try {
      return base64Url.decode(base64Url.normalize(value.trim()));
    } catch (_) {
      return null;
    }
  }
}

const _publicKeyOverride = String.fromEnvironment('QR_PUBLIC_KEY');

/// Loads the bundled public key, or the `QR_PUBLIC_KEY` dart-define override.
Future<String> loadQrPublicKey() async {
  if (_publicKeyOverride.trim().isNotEmpty) {
    return _publicKeyOverride.trim();
  }
  final value = await rootBundle.loadString('assets/qr_public_key.txt');
  return value.trim();
}
