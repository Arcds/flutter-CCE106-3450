import 'package:courtflow/core/utils/formatters.dart';
import 'package:courtflow/data/app_store.dart';
import 'package:courtflow/data/demo_store.dart';
import 'package:courtflow/models/venue_model.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ProviderContainer container;

  setUp(() {
    container = ProviderContainer();
    container.read(demoStoreProvider.notifier).signInAsPlayer();
  });

  tearDown(() => container.dispose());

  test('app store mirrors demo data and delegates reservations', () async {
    final venue = container.read(appStoreProvider).venues.first;
    final court = venue.courts.first;
    final date = dateKey(DateTime.now().add(const Duration(days: 2)));

    expect(container.read(appStoreProvider).venues, isNotEmpty);

    final booking = await container
        .read(appStoreProvider.notifier)
        .reserveSlot(
          venue: venue,
          court: court,
          date: date,
          startHour: 10,
          durationHours: 2,
          paymentMethod: PaymentMethod.online,
        );

    final demoState = container.read(demoStoreProvider);
    final appState = container.read(appStoreProvider);

    expect(demoState.bookings.first.id, booking.id);
    expect(appState.bookings.first.id, booking.id);
    expect(
      appState.slots
          .where(
            (slot) =>
                slot.facilityId == venue.id &&
                slot.courtId == court.id &&
                slot.date == date &&
                (slot.startHour == 10 || slot.startHour == 11),
          )
          .every((slot) => slot.bookingId == booking.id),
      isTrue,
    );
  });

  test('app store delegates open-play joins to the demo store', () async {
    final session = container
        .read(appStoreProvider)
        .sessions
        .firstWhere((candidate) => !candidate.isFull);
    final uid = container.read(appStoreProvider).user!.uid;

    await container.read(appStoreProvider.notifier).joinOpenPlay(session);

    final updated = container
        .read(appStoreProvider)
        .sessions
        .firstWhere((candidate) => candidate.id == session.id);
    expect(updated.hasParticipant(uid), isTrue);
  });
}
