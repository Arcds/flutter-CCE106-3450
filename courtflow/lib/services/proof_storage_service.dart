import 'dart:typed_data';

import 'package:firebase_storage/firebase_storage.dart';

/// Uploads e-wallet proof screenshots. The Firestore callable only receives the
/// resulting Storage path; Storage rules scope writes to the booking owner.
class ProofStorageService {
  ProofStorageService({FirebaseStorage? storage})
    : _storage = storage ?? FirebaseStorage.instance;

  final FirebaseStorage _storage;

  Future<String> uploadPaymentProof({
    required String facilityId,
    required String bookingId,
    required Uint8List bytes,
    required String contentType,
  }) async {
    final extension = switch (contentType) {
      'image/png' => 'png',
      'image/webp' => 'webp',
      _ => 'jpg',
    };
    final path =
        'paymentProofs/$facilityId/$bookingId/${DateTime.now().millisecondsSinceEpoch}.$extension';
    await _storage
        .ref(path)
        .putData(bytes, SettableMetadata(contentType: contentType));
    return path;
  }
}
