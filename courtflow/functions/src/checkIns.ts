import { Timestamp } from 'firebase-admin/firestore';
import { logger } from 'firebase-functions';
import { onDocumentCreated } from 'firebase-functions/v2/firestore';

import { db } from './admin';
import { REGION } from './domain';

interface CheckInData {
  bookingId?: unknown;
  result?: unknown;
  scannedAt?: unknown;
  staffId?: unknown;
}

function isTimestamp(value: unknown): value is Timestamp {
  return value instanceof Timestamp;
}

function checkInMillis(value: unknown, fallback: Timestamp): Timestamp {
  return isTimestamp(value) ? value : fallback;
}

/**
 * Promotes the earliest valid scan to the booking. Later scans are kept for
 * audit but marked duplicate so staff can see every device that scanned the
 * same pass.
 */
export const onCheckInCreated = onDocumentCreated(
  {
    region: REGION,
    document: 'venues/{facilityId}/checkIns/{checkInId}',
  },
  async (event) => {
    const snapshot = event.data;
    if (!snapshot) return;

    const data = snapshot.data() as CheckInData;
    const bookingId = data.bookingId;
    if (typeof bookingId !== 'string' || bookingId.length === 0) {
      logger.warn('Check-in is missing a bookingId', {
        checkInId: snapshot.id,
      });
      return;
    }

    const facilityId = event.params.facilityId;
    const bookingRef = db.doc(`venues/${facilityId}/bookings/${bookingId}`);
    const checkInsQuery = db
      .collection(`venues/${facilityId}/checkIns`)
      .where('bookingId', '==', bookingId);

    await db.runTransaction(async (transaction) => {
      const bookingSnapshot = await transaction.get(bookingRef);
      if (!bookingSnapshot.exists) {
        transaction.set(
          snapshot.ref,
          { result: 'rejected', reason: 'booking_not_found' },
          { merge: true }
        );
        return;
      }

      const booking = bookingSnapshot.data() ?? {};
      const checkInsSnapshot = await transaction.get(checkInsQuery);
      const scans = checkInsSnapshot.docs
        .map((doc) => ({
          ref: doc.ref,
          data: doc.data() as CheckInData,
        }))
        .filter(
          (scan) =>
            scan.data.result !== 'rejected' &&
            scan.data.result !== 'duplicate'
        )
        .map((scan) => ({
          ...scan,
          scannedAt: checkInMillis(
            scan.data.scannedAt,
            snapshot.createTime ?? Timestamp.now()
          ),
        }))
        .sort(
          (a, b) =>
            a.scannedAt.toMillis() - b.scannedAt.toMillis() ||
            a.ref.id.localeCompare(b.ref.id)
        );

      if (scans.length === 0) return;
      const earliest = scans[0];
      const status = booking.status;
      const currentCheckedInAt = isTimestamp(booking.checkedInAt)
        ? booking.checkedInAt
        : null;

      if (status !== 'verified' && status !== 'checked_in') {
        transaction.set(
          snapshot.ref,
          {
            result: 'rejected',
            reason: `booking_${typeof status === 'string' ? status : 'unknown'}`,
          },
          { merge: true }
        );
        return;
      }

      if (
        status === 'checked_in' &&
        currentCheckedInAt != null &&
        earliest.scannedAt.toMillis() >= currentCheckedInAt.toMillis()
      ) {
        if (earliest.ref.id !== snapshot.ref.id) {
          transaction.set(
            snapshot.ref,
            { result: 'duplicate' },
            { merge: true }
          );
        }
        return;
      }

      transaction.update(bookingRef, {
        status: 'checked_in',
        checkedInAt: earliest.scannedAt,
        checkedInBy:
          typeof earliest.data.staffId === 'string'
            ? earliest.data.staffId
            : null,
        holdExpiresAt: null,
        checkInConflict: scans.length > 1,
      });
      transaction.set(
        earliest.ref,
        { result: 'valid' },
        { merge: true }
      );
      for (const scan of scans.slice(1)) {
        transaction.set(scan.ref, { result: 'duplicate' }, { merge: true });
      }
    });
  }
);
