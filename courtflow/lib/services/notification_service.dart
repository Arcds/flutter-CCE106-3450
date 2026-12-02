// firebase_messaging 17 deprecates the token APIs in favour of Firebase
// Installation IDs, but firebase-admin only supports MulticastMessage.tokens.
// Keep using registration tokens until the backend supports FIDs.
// ignore_for_file: deprecated_member_use

import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../core/config/app_config.dart';
import '../firebase_options.dart';

const _channelId = 'courtflow_updates';
const _channelName = 'CourtFlow updates';
const _channelDescription =
    'Booking, payment and open-play updates from CourtFlow.';

/// Mobile push + local notification bridge.
///
/// FCM is intentionally mobile-only for now: web push needs a VAPID key and a
/// service worker, which are not configured in this project yet. On web and
/// desktop the service is a safe no-op.
///
/// This uses legacy FCM registration tokens because Cloud Functions sends
/// through `MulticastMessage.tokens`, which does not accept Firebase
/// Installation IDs (FIDs). The `users/{uid}.fcmTokens` array stores these
/// tokens; the backend removes tokens that FCM reports as stale.
class NotificationService {
  NotificationService._();

  static final NotificationService instance = NotificationService._();

  final _local = FlutterLocalNotificationsPlugin();

  // Resolve Firebase lazily: this singleton is also constructed in demo mode
  // (beforeSignOut), where Firebase.initializeApp has not run.
  FirebaseMessaging get _messaging => FirebaseMessaging.instance;
  FirebaseFirestore get _db => FirebaseFirestore.instance;

  StreamSubscription<RemoteMessage>? _messageSub;
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<User?>? _authSub;

  bool _started = false;
  bool _localReady = false;
  String? _activeUid;
  String? _token;
  int _nextNotificationId = 0;

  bool get _supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  /// Registers foreground/background listeners and follows auth changes.
  ///
  /// Called once from `main` after Firebase is initialized. The FCM token is
  /// only persisted after a user signs in and permission is requested; the
  /// token-refresh stream is active from startup so rotated tokens are not
  /// lost while the app is running.
  Future<void> start() async {
    if (!AppConfig.useFirebase || !_supported || _started) return;
    _started = true;
    try {
      await initializeLocalNotifications();
      FirebaseMessaging.onBackgroundMessage(_backgroundHandler);
      _messageSub = FirebaseMessaging.onMessage.listen((message) {
        showMessage(message).catchError((error) {
          debugPrint('CourtFlow foreground notification failed: $error');
        });
      });
      _tokenRefreshSub = _messaging.onTokenRefresh.listen(_handleTokenRefresh);
      _authSub = FirebaseAuth.instance.authStateChanges().listen(
        (user) => syncForUser(user?.uid),
      );
    } catch (error) {
      debugPrint('CourtFlow notification setup failed: $error');
    }
  }

  /// Cancels listeners. The app keeps the service alive, but this keeps the
  /// subscriptions explicitly owned and makes tests easier.
  Future<void> dispose() async {
    await _messageSub?.cancel();
    await _tokenRefreshSub?.cancel();
    await _authSub?.cancel();
    _messageSub = null;
    _tokenRefreshSub = null;
    _authSub = null;
    _started = false;
  }

  /// Creates the Android channel and initializes the local plugin. Safe to call
  /// from the FCM background isolate.
  Future<void> initializeLocalNotifications() async {
    if (!_supported || _localReady) return;
    const settings = InitializationSettings(
      android: AndroidInitializationSettings('ic_stat_courtflow'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    await _local.initialize(
      settings: settings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );
    await _local
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(
          const AndroidNotificationChannel(
            _channelId,
            _channelName,
            description: _channelDescription,
            importance: Importance.high,
          ),
        );
    _localReady = true;
  }

  /// Requests permission and saves this device's FCM token for the signed-in
  /// profile.
  Future<void> syncForUser(String? uid) async {
    if (!_supported) return;
    if (uid == null) {
      // Sign-out removes the token through [beforeSignOut] while the user is
      // still authenticated. Do not write from the signed-out state.
      _activeUid = null;
      _token = null;
      return;
    }

    final previousUid = _activeUid;
    if (previousUid == uid && _token != null) return;
    _activeUid = uid;

    try {
      await _requestPermission();
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final apnsToken = await _messaging.getAPNSToken();
        if (apnsToken == null) {
          // onTokenRefresh fires once APNs is ready; the listener will save it.
          debugPrint('CourtFlow is waiting for the APNs token.');
          return;
        }
      }
      final token = await _messaging.getToken();
      if (token == null || token.isEmpty) {
        debugPrint('CourtFlow is waiting for an FCM token.');
        return;
      }
      if (previousUid != null && previousUid != uid) {
        final previousToken = _token;
        if (previousToken != null) {
          await _removeToken(previousUid, previousToken);
        }
      }
      _token = token;
      await _saveToken(uid, token);
    } catch (error) {
      debugPrint('CourtFlow FCM registration failed: $error');
    }
  }

  /// Removes this device's token before the auth session is cleared.
  Future<void> beforeSignOut() async {
    if (!_started) return;
    final uid = _activeUid;
    final token = _token;
    // Clear ownership first so a token refresh during deleteToken cannot write
    // to the signed-out profile.
    _activeUid = null;
    _token = null;
    if (uid != null && token != null) {
      await _removeToken(uid, token);
    }
    if (!_supported) return;
    try {
      await _messaging.deleteToken();
    } catch (error) {
      debugPrint('CourtFlow FCM token deletion failed: $error');
    }
  }

  /// Displays a foreground (or data-only background) FCM message locally.
  Future<void> showMessage(RemoteMessage message) async {
    if (!_supported) return;
    await initializeLocalNotifications();
    final notification = message.notification;
    final dataTitle = message.data['title'];
    final dataBody = message.data['body'];
    final dataRoute = message.data['route'];
    final title = notification?.title ??
        (dataTitle is String && dataTitle.isNotEmpty ? dataTitle : 'CourtFlow');
    final body = notification?.body ??
        (dataBody is String && dataBody.isNotEmpty
            ? dataBody
            : 'You have a new CourtFlow update.');
    await _local.show(
      id: _nextNotificationId++,
      title: title,
      body: body,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails(
          _channelId,
          _channelName,
          channelDescription: _channelDescription,
          icon: 'ic_stat_courtflow',
          importance: Importance.high,
          priority: Priority.high,
        ),
        iOS: DarwinNotificationDetails(
          presentAlert: true,
          presentBadge: true,
          presentSound: true,
          presentBanner: true,
          presentList: true,
        ),
      ),
      payload: dataRoute is String && dataRoute.isNotEmpty
          ? dataRoute
          : '/notifications',
    );
  }

  Future<void> _requestPermission() async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      await _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.requestNotificationsPermission();
    }
    await _messaging.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
  }

  Future<void> _handleTokenRefresh(String token) async {
    final previous = _token;
    _token = token;
    final uid = _activeUid;
    if (uid == null || token.isEmpty) return;
    try {
      if (previous != null && previous != token) {
        await _removeToken(uid, previous);
      }
      await _saveToken(uid, token);
    } catch (error) {
      debugPrint('CourtFlow FCM token update failed: $error');
    }
  }

  Future<void> _saveToken(String uid, String token) async {
    await _db.collection('users').doc(uid).update({
      'fcmTokens': FieldValue.arrayUnion([token]),
    });
  }

  Future<void> _removeToken(String uid, String token) async {
    try {
      await _db.collection('users').doc(uid).update({
        'fcmTokens': FieldValue.arrayRemove([token]),
      });
    } catch (error) {
      debugPrint('CourtFlow FCM token removal failed: $error');
    }
  }

  void _onNotificationTap(NotificationResponse response) {
    // The notification payload is kept on the response for a future deep-link
    // handler. Tapping already foregrounds the app; no navigation is required.
    debugPrint('CourtFlow notification tapped: ${response.payload}');
  }
}

@pragma('vm:entry-point')
Future<void> _backgroundHandler(RemoteMessage message) async {
  if (Firebase.apps.isEmpty) {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  }
  final service = NotificationService.instance;
  await service.initializeLocalNotifications();
  // Notification payloads are shown by the system tray. Data-only messages
  // need an explicit local notification.
  if (message.notification == null) {
    await service.showMessage(message);
  }
}
