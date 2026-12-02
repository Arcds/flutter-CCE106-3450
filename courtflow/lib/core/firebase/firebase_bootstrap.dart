import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';

import '../config/app_config.dart';

/// Points the Firebase SDKs at the local emulator suite when running in
/// Firebase mode. Safe to call when emulators are disabled (no-op).
Future<void> connectFirebaseEmulators() async {
  if (!AppConfig.useFirebase) return;

  // Offline persistence lets the scanner keep the roster and queue check-ins
  // when the desk loses its connection. Web defaults to memory-only, so this
  // must be set before the first Firestore operation.
  FirebaseFirestore.instance.settings = const Settings(
    persistenceEnabled: true,
  );

  if (!AppConfig.useEmulators) return;

  final host = AppConfig.emulatorHost;
  FirebaseAuth.instance.useAuthEmulator(host, AppConfig.authEmulatorPort);
  FirebaseFirestore.instance.useFirestoreEmulator(
    host,
    AppConfig.firestoreEmulatorPort,
  );
  FirebaseFunctions.instanceFor(region: AppConfig.functionsRegion)
      .useFunctionsEmulator(host, AppConfig.functionsEmulatorPort);
  FirebaseStorage.instance.useStorageEmulator(
    host,
    AppConfig.storageEmulatorPort,
  );
}
