import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/config/app_config.dart';
import '../core/utils/formatters.dart';
import '../core/utils/qr_token.dart';
import '../models/app_user_model.dart';
import '../models/booking_model.dart';
import '../models/court_model.dart';
import '../models/open_play_model.dart';
import '../models/slot_model.dart';
import '../models/venue_model.dart';
import '../providers/backend_providers.dart';
import '../services/firestore_paths.dart';
import 'demo_store.dart';

export 'demo_store.dart' show ScanOutcome, ScanResult, SlotConflictException;

const _unset = Object();

/// Synchronous UI state. Demo mode mirrors [DemoStore]; Firebase mode mirrors
/// the Firestore listeners owned by [AppStore].
class AppState {
  const AppState({
    this.user,
    this.venues = const [],
    this.slots = const [],
    this.bookings = const [],
    this.sessions = const [],
    this.isLoading = false,
    this.error,
  });

  factory AppState.fromDemo(DemoState demo) {
    return AppState(
      user: demo.user,
      venues: demo.venues,
      slots: demo.slots,
      bookings: demo.bookings,
      sessions: demo.sessions,
    );
  }

  final AppUser? user;
  final List<Venue> venues;
  final List<Slot> slots;
  final List<Booking> bookings;
  final List<OpenPlaySession> sessions;
  final bool isLoading;
  final String? error;

  AppState copyWith({
    Object? user = _unset,
    List<Venue>? venues,
    List<Slot>? slots,
    List<Booking>? bookings,
    List<OpenPlaySession>? sessions,
    bool? isLoading,
    Object? error = _unset,
  }) {
    return AppState(
      user: identical(user, _unset) ? this.user : user as AppUser?,
      venues: venues ?? this.venues,
      slots: slots ?? this.slots,
      bookings: bookings ?? this.bookings,
      sessions: sessions ?? this.sessions,
      isLoading: isLoading ?? this.isLoading,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

/// Backend-aware store used by every screen.
///
/// Demo mode delegates to [DemoStore]. Firebase mode subscribes to public
/// directory data plus the signed-in player's/staff's scoped data, and routes
/// every mutation through callables so clients never decide prices, holds or
/// payment outcomes.
class AppStore extends Notifier<AppState> {
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _venueDataSubscriptions = <StreamSubscription<dynamic>>[];
  final _bookingSubscriptions = <StreamSubscription<dynamic>>[];
  final _slotsByVenue = <String, List<Slot>>{};
  final _sessionsByVenue = <String, List<OpenPlaySession>>{};
  final _staffBookingsByVenue = <String, List<Booking>>{};

  List<Booking> _playerBookings = const [];
  AppUser? _currentUser;
  String? _venueDataKey;
  String? _bookingKey;
  bool _started = false;
  bool _disposed = false;
  final String _deviceId =
      'dev_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  DemoStore get _demo => ref.read(demoStoreProvider.notifier);

  @override
  AppState build() {
    if (!AppConfig.useFirebase) {
      final demo = ref.watch(demoStoreProvider);
      return AppState.fromDemo(demo);
    }

    ref.onDispose(() {
      _disposed = true;
      _cancelAll();
    });
    final initialUser = ref.read(firebaseAuthUserProvider).value;
    ref.listen(firebaseAuthUserProvider, (_, next) {
      _onUserChanged(next.value);
    });
    Future.microtask(() => _onUserChanged(initialUser));
    return AppState(user: initialUser, isLoading: true);
  }

  // ---------------------------------------------------------------------------
  // Firebase listeners
  // ---------------------------------------------------------------------------

  void _onUserChanged(AppUser? user) {
    if (_disposed) return;
    final changed = _currentUser?.uid != user?.uid;
    _currentUser = user;
    if (!_started || changed) {
      _started = true;
      _restart(user);
    } else {
      state = state.copyWith(user: user);
    }
  }

  void _restart(AppUser? user) {
    _cancelAll();
    _slotsByVenue.clear();
    _sessionsByVenue.clear();
    _staffBookingsByVenue.clear();
    _playerBookings = const [];
    state = AppState(user: user, isLoading: true);
    _subscriptions.add(_venueStream(user).listen(_onVenues, onError: _onError));
    _subscribeBookings(user, const []);
  }

  Stream<List<Venue>> _venueStream(AppUser? user) {
    final repo = ref.read(venueRepositoryProvider);
    if (user == null || !user.isStaff) {
      return repo.watchDirectory();
    }
    if (user.role == UserRole.owner) {
      return repo.watchAllVenues();
    }
    final managed = user.clubRoles.keys.toList();
    if (managed.isEmpty) return repo.watchDirectory();
    return _mergeVenues(repo.watchDirectory(), [
      for (final facilityId in managed) repo.watchVenue(facilityId),
    ]);
  }

  Stream<List<Venue>> _mergeVenues(
    Stream<List<Venue>> public,
    List<Stream<Venue?>> managed,
  ) {
    final controller = StreamController<List<Venue>>();
    final publicById = <String, Venue>{};
    final managedById = <String, Venue>{};
    final subscriptions = <StreamSubscription<dynamic>>[];
    var closed = false;

    void emit() {
      if (closed) return;
      final merged = <String, Venue>{...publicById, ...managedById};
      final venues = merged.values.toList()
        ..sort((a, b) => a.name.compareTo(b.name));
      controller.add(venues);
    }

    subscriptions.add(
      public.listen((venues) {
        publicById
          ..clear()
          ..addEntries(venues.map((venue) => MapEntry(venue.id, venue)));
        emit();
      }, onError: controller.addError),
    );
    for (final stream in managed) {
      subscriptions.add(
        stream.listen((venue) {
          if (venue == null) return;
          managedById[venue.id] = venue;
          emit();
        }, onError: controller.addError),
      );
    }
    controller.onCancel = () {
      closed = true;
      for (final subscription in subscriptions) {
        subscription.cancel();
      }
    };
    return controller.stream;
  }

  void _onVenues(List<Venue> venues) {
    if (_disposed) return;
    state = state.copyWith(venues: venues, isLoading: false, error: null);
    _subscribeVenueData(venues);
    _subscribeBookings(_currentUser, venues);
  }

  void _subscribeVenueData(List<Venue> venues) {
    final key = venues
        .map((venue) => '${venue.id}:${venue.openHour}:${venue.closeHour}')
        .join('|');
    if (_venueDataKey == key) return;
    _venueDataKey = key;
    _cancelVenueData();
    _slotsByVenue.clear();
    _sessionsByVenue.clear();

    final venueRepo = ref.read(venueRepositoryProvider);
    final openPlayRepo = ref.read(openPlayRepositoryProvider);
    final startDate = dateKey(DateTime.now());
    final endDate = dateKey(DateTime.now().add(const Duration(days: 6)));

    for (final venue in venues) {
      _slotsByVenue[venue.id] = const [];
      _sessionsByVenue[venue.id] = const [];
      _venueDataSubscriptions.add(
        venueRepo
            .watchFacilitySlots(
              facilityId: venue.id,
              startDate: startDate,
              endDate: endDate,
              openHour: venue.openHour,
              closeHour: venue.closeHour,
            )
            .listen((slots) {
              if (_disposed) return;
              _slotsByVenue[venue.id] = slots;
              _publishSlots();
            }, onError: _onError),
      );
      _venueDataSubscriptions.add(
        openPlayRepo.watchFacilitySessions(venue.id).listen((sessions) {
          if (_disposed) return;
          _sessionsByVenue[venue.id] = sessions;
          _publishSessions();
        }, onError: _onError),
      );
    }
    _publishSlots();
    _publishSessions();
  }

  void _subscribeBookings(AppUser? user, List<Venue> venues) {
    if (user == null) {
      _cancelBookings();
      _playerBookings = const [];
      _staffBookingsByVenue.clear();
      _bookingKey = null;
      _publishBookings();
      return;
    }

    final managed = user.role == UserRole.owner
        ? [for (final venue in venues) venue.id]
        : user.clubRoles.keys.toList();
    final key = '${user.uid}|${managed.join(',')}';
    if (_bookingKey == key) return;
    _bookingKey = key;
    _cancelBookings();
    _playerBookings = const [];
    _staffBookingsByVenue.clear();

    final repo = ref.read(bookingRepositoryProvider);
    _bookingSubscriptions.add(
      repo.watchPlayerBookings(user.uid).listen((bookings) {
        if (_disposed) return;
        _playerBookings = bookings;
        _publishBookings();
      }, onError: _onError),
    );
    for (final facilityId in managed) {
      _staffBookingsByVenue[facilityId] = const [];
      _bookingSubscriptions.add(
        repo.watchFacilityBookings(facilityId).listen((bookings) {
          if (_disposed) return;
          _staffBookingsByVenue[facilityId] = bookings;
          _publishBookings();
        }, onError: _onError),
      );
    }
    _publishBookings();
  }

  void _publishSlots() {
    final slots =
        <Slot>[for (final venueSlots in _slotsByVenue.values) ...venueSlots]
          ..sort((a, b) {
            final facility = a.facilityId.compareTo(b.facilityId);
            if (facility != 0) return facility;
            final court = a.courtId.compareTo(b.courtId);
            if (court != 0) return court;
            final date = a.date.compareTo(b.date);
            if (date != 0) return date;
            return a.startHour.compareTo(b.startHour);
          });
    state = state.copyWith(slots: slots);
  }

  void _publishSessions() {
    final sessions = <OpenPlaySession>[
      for (final venueSessions in _sessionsByVenue.values) ...venueSessions,
    ]..sort((a, b) => a.date.compareTo(b.date));
    state = state.copyWith(sessions: sessions);
  }

  void _publishBookings() {
    final byKey = <String, Booking>{};
    for (final booking in _playerBookings) {
      byKey['${booking.facilityId}/${booking.id}'] = booking;
    }
    for (final venueBookings in _staffBookingsByVenue.values) {
      for (final booking in venueBookings) {
        byKey['${booking.facilityId}/${booking.id}'] = booking;
      }
    }
    final bookings = byKey.values.toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    state = state.copyWith(bookings: bookings);
  }

  void _onError(Object error, [StackTrace? stackTrace]) {
    if (_disposed) return;
    state = state.copyWith(isLoading: false, error: error.toString());
  }

  void _cancelAll() {
    _cancelVenueData();
    _cancelBookings();
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _venueDataKey = null;
  }

  void _cancelVenueData() {
    for (final subscription in _venueDataSubscriptions) {
      subscription.cancel();
    }
    _venueDataSubscriptions.clear();
  }

  void _cancelBookings() {
    for (final subscription in _bookingSubscriptions) {
      subscription.cancel();
    }
    _bookingSubscriptions.clear();
  }

  AppUser? get _firebaseUser =>
      _currentUser ?? ref.read(firebaseAuthUserProvider).value;

  Future<T> _run<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FirebaseFunctionsException catch (error) {
      throw SlotConflictException(
        error.message ?? 'The request could not be completed.',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Reservations
  // ---------------------------------------------------------------------------

  Future<Booking> reserveSlot({
    required Venue venue,
    required Court court,
    required String date,
    required int startHour,
    required int durationHours,
    required PaymentMethod paymentMethod,
  }) async {
    if (!AppConfig.useFirebase) {
      return _demo.reserveSlot(
        venue: venue,
        court: court,
        date: date,
        startHour: startHour,
        durationHours: durationHours,
        paymentMethod: paymentMethod,
      );
    }

    final player = _firebaseUser;
    if (player == null) {
      throw const SlotConflictException('Sign in to reserve a court.');
    }
    final result = await _run(
      () => ref
          .read(bookingRepositoryProvider)
          .reserveSlot(
            facilityId: venue.id,
            courtId: court.id,
            date: date,
            startHour: startHour,
            durationHours: durationHours,
            paymentMethod: paymentMethod,
          ),
    );
    final booking = Booking(
      id: result.bookingId,
      facilityId: venue.id,
      facilityName: venue.name,
      courtId: court.id,
      courtName: court.name,
      playerId: player.uid,
      playerName: player.name,
      date: date,
      startHour: startHour,
      durationHours: durationHours,
      slotIds: [
        for (var offset = 0; offset < durationHours; offset++)
          '${date}_${startHour + offset}',
      ],
      totalFee: result.totalFee,
      paymentMethod: paymentMethod,
      status: BookingStatus.pendingPayment,
      createdAt: DateTime.now(),
      holdExpiresAt: result.holdExpiresAt,
    );
    _upsertBooking(booking);
    _holdSlots(booking);
    return booking;
  }

  Future<void> completeOnlinePayment(Booking booking) async {
    if (!AppConfig.useFirebase) {
      _demo.completeOnlinePayment(booking.id);
      return;
    }
    await _run(
      () => ref
          .read(bookingRepositoryProvider)
          .completeMockPayment(
            facilityId: booking.facilityId,
            bookingId: booking.id,
          ),
    );
    _updateBooking(
      booking.id,
      (current) => current.copyWith(
        status: BookingStatus.verified,
        verifiedBy: 'demo-online',
        paidAt: DateTime.now(),
        clearHold: true,
      ),
    );
    _reserveSlotsFor(booking.id);
  }

  Future<void> submitPaymentProof(
    Booking booking,
    String reference, {
    String? proofPath,
  }) async {
    if (!AppConfig.useFirebase) {
      _demo.submitPaymentProof(booking.id, reference);
      return;
    }
    await _run(
      () => ref
          .read(bookingRepositoryProvider)
          .submitPaymentProof(
            facilityId: booking.facilityId,
            bookingId: booking.id,
            reference: reference,
            proofPath: proofPath,
          ),
    );
    _updateBooking(
      booking.id,
      (current) => current.copyWith(
        status: BookingStatus.paymentReview,
        paymentRef: reference,
        proofPath: proofPath,
        clearHold: true,
      ),
    );
  }

  Future<void> approvePayment(Booking booking) async {
    if (!AppConfig.useFirebase) {
      _demo.approvePayment(booking.id);
      return;
    }
    await _run(
      () => ref
          .read(bookingRepositoryProvider)
          .approvePayment(
            facilityId: booking.facilityId,
            bookingId: booking.id,
          ),
    );
    _updateBooking(
      booking.id,
      (current) => current.copyWith(
        status: BookingStatus.verified,
        verifiedBy: _firebaseUser?.uid,
        paidAt: DateTime.now(),
        clearHold: true,
      ),
    );
    _reserveSlotsFor(booking.id);
  }

  Future<void> rejectPayment(Booking booking) async {
    if (!AppConfig.useFirebase) {
      _demo.rejectPayment(booking.id);
      return;
    }
    await _run(
      () => ref
          .read(bookingRepositoryProvider)
          .rejectPayment(facilityId: booking.facilityId, bookingId: booking.id),
    );
    final expiry = DateTime.now().add(const Duration(minutes: 15));
    _updateBooking(
      booking.id,
      (current) => current.copyWith(
        status: BookingStatus.pendingPayment,
        holdExpiresAt: expiry,
      ),
    );
    _setHoldExpiry(booking.id, expiry);
  }

  Future<void> verifyAndCheckIn(Booking booking) async {
    if (!AppConfig.useFirebase) {
      _demo.verifyAndCheckIn(booking.id);
      return;
    }
    await _run(
      () => ref
          .read(bookingRepositoryProvider)
          .verifyAndCheckIn(
            facilityId: booking.facilityId,
            bookingId: booking.id,
          ),
    );
    final now = DateTime.now();
    _updateBooking(
      booking.id,
      (current) => current.copyWith(
        status: BookingStatus.checkedIn,
        verifiedBy: _firebaseUser?.uid,
        checkedInAt: now,
        paidAt: current.paidAt ?? now,
        clearHold: true,
      ),
    );
    _reserveSlotsFor(booking.id);
  }

  // ---------------------------------------------------------------------------
  // Open play
  // ---------------------------------------------------------------------------

  Future<void> joinOpenPlay(OpenPlaySession session) async {
    if (!AppConfig.useFirebase) {
      _demo.joinOpenPlay(session.id);
      return;
    }
    final player = _firebaseUser;
    if (player == null) {
      throw const SlotConflictException('Sign in to join open play.');
    }
    await _run(
      () => ref
          .read(openPlayRepositoryProvider)
          .joinSession(facilityId: session.facilityId, sessionId: session.id),
    );
    _updateSession(
      session.id,
      (current) => current.hasParticipant(player.uid)
          ? current
          : current.copyWith(
              participantIds: [...current.participantIds, player.uid],
            ),
    );
  }

  Future<void> leaveOpenPlay(OpenPlaySession session) async {
    if (!AppConfig.useFirebase) {
      _demo.leaveOpenPlay(session.id);
      return;
    }
    final uid = _firebaseUser?.uid;
    if (uid == null) return;
    await _run(
      () => ref
          .read(openPlayRepositoryProvider)
          .leaveSession(facilityId: session.facilityId, sessionId: session.id),
    );
    _updateSession(
      session.id,
      (current) => current.copyWith(
        participantIds: current.participantIds
            .where((id) => id != uid)
            .toList(),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Demo-only helpers
  // ---------------------------------------------------------------------------

  void expireStaleHolds() {
    if (!AppConfig.useFirebase) _demo.expireStaleHolds();
  }

  Future<ScanResult> scanToken({
    required String token,
    required String facilityId,
  }) async {
    if (!AppConfig.useFirebase) {
      return _demo.scanToken(token: token, facilityId: facilityId);
    }

    final user = _firebaseUser;
    if (user == null || !user.manages(facilityId)) {
      return const ScanResult(
        outcome: ScanOutcome.invalidToken,
        message: 'Staff access is required to check in passes.',
      );
    }

    final publicKey = await loadQrPublicKey();
    final verified = await QrTokenVerifier.verify(
      token: token,
      publicKey: publicKey,
      expectedFacilityId: facilityId,
    );
    if (!verified.isValid) {
      return ScanResult(
        outcome: switch (verified.failure) {
          QrVerificationFailure.wrongFacility => ScanOutcome.wrongFacility,
          QrVerificationFailure.notYetValid ||
          QrVerificationFailure.expired => ScanOutcome.outsideWindow,
          _ => ScanOutcome.invalidToken,
        },
        message: verified.message,
      );
    }

    final payload = verified.payload!;
    Booking? booking;
    for (final candidate in state.bookings) {
      if (candidate.id == payload.bookingId &&
          candidate.facilityId == facilityId) {
        booking = candidate;
        break;
      }
    }
    if (booking == null) {
      return const ScanResult(
        outcome: ScanOutcome.unknownBooking,
        message: 'Booking not found in the offline roster.',
      );
    }
    if (booking.status == BookingStatus.checkedIn) {
      return ScanResult(
        outcome: ScanOutcome.alreadyCheckedIn,
        message: '${booking.playerName} is already checked in.',
      );
    }
    if (booking.status != BookingStatus.verified) {
      return ScanResult(
        outcome: ScanOutcome.unverified,
        message: 'Payment is not verified for ${booking.playerName}.',
      );
    }

    final checkInRef = FirestorePaths.checkIns(
      FirebaseFirestore.instance,
      facilityId,
    ).doc(FirestorePaths.checkInId(booking.id, _deviceId));

    // No pre-read: the cached roster already tells us whether the pass is
    // unused, and the deterministic document id keeps this write idempotent.
    // A read would stall the scanner when the device has no connection.
    var queuedOffline = false;
    try {
      await checkInRef.set({
        'bookingId': booking.id,
        'staffId': user.uid,
        'deviceId': _deviceId,
        'scannedAt': FieldValue.serverTimestamp(),
        'result': 'valid',
      });
    } on FirebaseException catch (error) {
      // A second create on the same deterministic id is blocked by the rules.
      // That is how a repeat scan from this device is detected.
      if (error.code == 'permission-denied' ||
          error.code == 'already-exists') {
        return ScanResult(
          outcome: ScanOutcome.alreadyCheckedIn,
          message: '${booking.playerName} is already checked in.',
        );
      }
      // Firestore queues writes while offline once persistence is enabled.
      // If persistence is unavailable, keep the local roster updated so the
      // desk can continue and flag that the write still needs to sync.
      if (error.code == 'unavailable' || error.code == 'deadline-exceeded') {
        queuedOffline = true;
      } else {
        return ScanResult(
          outcome: ScanOutcome.invalidToken,
          message:
              'Could not record the check-in: ${error.message ?? error.code}',
        );
      }
    }

    _updateBooking(
      booking.id,
      (current) => current.copyWith(
        status: BookingStatus.checkedIn,
        checkedInAt: DateTime.now(),
        verifiedBy: user.uid,
      ),
    );
    return ScanResult(
      outcome: queuedOffline ? ScanOutcome.offlineQueued : ScanOutcome.valid,
      message: queuedOffline
          ? '${booking.playerName} · check-in saved offline; it will sync when connected.'
          : '${booking.playerName} · ${booking.courtName} · ${booking.timeLabel}',
      bookingId: booking.id,
    );
  }

  // ---------------------------------------------------------------------------
  // Local optimistic updates (Firestore listeners replace these shortly after)
  // ---------------------------------------------------------------------------

  void _upsertBooking(Booking booking) {
    final exists = state.bookings.any((current) => current.id == booking.id);
    state = state.copyWith(
      bookings: exists
          ? [
              for (final current in state.bookings)
                if (current.id == booking.id) booking else current,
            ]
          : [booking, ...state.bookings],
    );
  }

  void _updateBooking(String id, Booking Function(Booking) update) {
    state = state.copyWith(
      bookings: [
        for (final booking in state.bookings)
          if (booking.id == id) update(booking) else booking,
      ],
    );
  }

  void _updateSession(
    String id,
    OpenPlaySession Function(OpenPlaySession) update,
  ) {
    state = state.copyWith(
      sessions: [
        for (final session in state.sessions)
          if (session.id == id) update(session) else session,
      ],
    );
  }

  void _holdSlots(Booking booking) {
    state = state.copyWith(
      slots: [
        for (final slot in state.slots)
          if (slot.facilityId == booking.facilityId &&
              slot.courtId == booking.courtId &&
              slot.date == booking.date &&
              booking.slotIds.contains(slot.id))
            slot.copyWith(
              status: SlotStatus.held,
              bookingId: booking.id,
              holdExpiresAt: booking.holdExpiresAt,
            )
          else
            slot,
      ],
    );
  }

  void _reserveSlotsFor(String bookingId) {
    state = state.copyWith(
      slots: [
        for (final slot in state.slots)
          if (slot.bookingId == bookingId)
            slot.copyWith(status: SlotStatus.reserved, clearHold: true)
          else
            slot,
      ],
    );
  }

  void _setHoldExpiry(String bookingId, DateTime expiry) {
    state = state.copyWith(
      slots: [
        for (final slot in state.slots)
          if (slot.bookingId == bookingId)
            slot.copyWith(status: SlotStatus.held, holdExpiresAt: expiry)
          else
            slot,
      ],
    );
  }
}

final appStoreProvider = NotifierProvider<AppStore, AppState>(AppStore.new);
