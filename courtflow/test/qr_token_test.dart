import 'dart:convert';
import 'dart:io';

import 'package:courtflow/core/utils/qr_token.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

final _ed25519 = Ed25519();

String _b64u(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll(RegExp(r'='), '');

Future<SimpleKeyPair> _keyPair(List<int> seed) =>
    _ed25519.newKeyPairFromSeed(seed);

Future<String> _publicKey(SimpleKeyPair keyPair) async {
  final publicKey = await keyPair.extractPublicKey();
  return _b64u(publicKey.bytes);
}

Future<String> _issue({
  required SimpleKeyPair keyPair,
  required Map<String, Object> payload,
}) async {
  final encoded = _b64u(utf8.encode(jsonEncode(payload)));
  final signature = await _ed25519.sign(
    utf8.encode(encoded),
    keyPair: keyPair,
  );
  return '$encoded.${_b64u(signature.bytes)}';
}

Map<String, Object> _payload({
  String bookingId = 'booking-1',
  String facilityId = 'facility-1',
  int nbf = 0,
  int exp = 9999999999,
  String nonce = 'nonce-1',
}) {
  return {
    'bookingId': bookingId,
    'facilityId': facilityId,
    'nbf': nbf,
    'exp': exp,
    'nonce': nonce,
  };
}

void main() {
  late SimpleKeyPair keyPair;
  late String publicKey;
  final now = DateTime.utc(2026, 12, 1, 12);
  final nbf = now.millisecondsSinceEpoch ~/ 1000 - 1800;
  final exp = now.millisecondsSinceEpoch ~/ 1000 + 3600;

  setUpAll(() async {
    keyPair = await _keyPair(List<int>.generate(32, (index) => index + 1));
    publicKey = await _publicKey(keyPair);
  });

  group('QrTokenVerifier', () {
    test('accepts a correctly signed, in-window token', () async {
      final token = await _issue(
        keyPair: keyPair,
        payload: _payload(nbf: nbf, exp: exp),
      );

      final result = await QrTokenVerifier.verify(
        token: token,
        publicKey: publicKey,
        expectedFacilityId: 'facility-1',
        now: now,
      );

      expect(result.isValid, isTrue);
      expect(result.payload!.bookingId, 'booking-1');
      expect(result.payload!.nonce, 'nonce-1');
      expect(result.payload!.isInsideWindow(now), isTrue);
    });

    test('rejects a tampered payload', () async {
      final token = await _issue(
        keyPair: keyPair,
        payload: _payload(nbf: nbf, exp: exp),
      );
      final signature = token.split('.')[1];
      final forged = _b64u(
        utf8.encode(
          jsonEncode(_payload(bookingId: 'booking-2', nbf: nbf, exp: exp)),
        ),
      );

      final result = await QrTokenVerifier.verify(
        token: '$forged.$signature',
        publicKey: publicKey,
        now: now,
      );

      expect(result.isValid, isFalse);
      expect(result.failure, QrVerificationFailure.invalidSignature);
    });

    test('rejects a token signed by another key', () async {
      final other = await _keyPair(List<int>.filled(32, 7));
      final token = await _issue(
        keyPair: other,
        payload: _payload(nbf: nbf, exp: exp),
      );

      final result = await QrTokenVerifier.verify(
        token: token,
        publicKey: publicKey,
        now: now,
      );

      expect(result.failure, QrVerificationFailure.invalidSignature);
    });

    test('rejects a pass from another facility', () async {
      final token = await _issue(
        keyPair: keyPair,
        payload: _payload(nbf: nbf, exp: exp),
      );

      final result = await QrTokenVerifier.verify(
        token: token,
        publicKey: publicKey,
        expectedFacilityId: 'facility-2',
        now: now,
      );

      expect(result.failure, QrVerificationFailure.wrongFacility);
    });

    test('enforces the validity window on both ends', () async {
      final token = await _issue(
        keyPair: keyPair,
        payload: _payload(nbf: nbf, exp: exp),
      );

      final early = await QrTokenVerifier.verify(
        token: token,
        publicKey: publicKey,
        now: DateTime.fromMillisecondsSinceEpoch(
          (nbf - 1) * 1000,
          isUtc: true,
        ),
      );
      expect(early.failure, QrVerificationFailure.notYetValid);

      final late = await QrTokenVerifier.verify(
        token: token,
        publicKey: publicKey,
        now: DateTime.fromMillisecondsSinceEpoch(
          (exp + 1) * 1000,
          isUtc: true,
        ),
      );
      expect(late.failure, QrVerificationFailure.expired);
    });

    test('rejects malformed tokens and keys', () async {
      final malformed = await QrTokenVerifier.verify(
        token: 'not-a-token',
        publicKey: publicKey,
      );
      expect(malformed.failure, QrVerificationFailure.malformed);

      final token = await _issue(
        keyPair: keyPair,
        payload: _payload(nbf: nbf, exp: exp),
      );
      final badKey = await QrTokenVerifier.verify(
        token: token,
        publicKey: _b64u(List<int>.filled(16, 1)),
        now: now,
      );
      expect(badKey.failure, QrVerificationFailure.invalidSignature);
    });
  });

  test('bundled dev public key matches the server emulator key', () async {
    final digest = await Sha256().hash(
      utf8.encode('courtflow-dev-qr-signing-key-v1'),
    );
    final devKeyPair = await _keyPair(digest.bytes);
    final devPublicKey = await _publicKey(devKeyPair);
    final bundled = File(
      'assets/qr_public_key.txt',
    ).readAsStringSync().trim();

    expect(devPublicKey, bundled);

    final token = await _issue(
      keyPair: devKeyPair,
      payload: _payload(nbf: nbf, exp: exp),
    );
    final result = await QrTokenVerifier.verify(
      token: token,
      publicKey: bundled,
      expectedFacilityId: 'facility-1',
      now: now,
    );
    expect(result.isValid, isTrue);
  });
}
