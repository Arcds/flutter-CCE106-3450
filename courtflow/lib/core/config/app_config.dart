import 'package:flutter/foundation.dart';

/// Demo mode remains the default so `flutter run` and widget tests work
/// without Firebase. Enable the Firestore-backed app with:
///
/// ```bash
/// flutter run --dart-define=USE_FIREBASE=true
/// ```
///
/// Emulators are used automatically in debug builds unless
/// `--dart-define=USE_EMULATORS=false` is passed. The default flips to Firebase
/// after the emulator suite is verified on a machine with JDK 17+.
class AppConfig {
  const AppConfig._();

  static const bool useFirebase = bool.fromEnvironment('USE_FIREBASE');

  static const bool useEmulators = bool.fromEnvironment(
    'USE_EMULATORS',
    defaultValue: kDebugMode,
  );

  static const String functionsRegion = 'asia-southeast1';

  static const int authEmulatorPort = 9099;
  static const int firestoreEmulatorPort = 8081;
  static const int functionsEmulatorPort = 5001;
  static const int storageEmulatorPort = 9199;

  static String get emulatorHost {
    if (kIsWeb) return '127.0.0.1';
    if (defaultTargetPlatform == TargetPlatform.android) return '10.0.2.2';
    return '127.0.0.1';
  }
}
