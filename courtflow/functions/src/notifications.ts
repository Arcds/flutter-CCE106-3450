import { FieldValue } from 'firebase-admin/firestore';
import { getMessaging } from 'firebase-admin/messaging';
import { logger } from 'firebase-functions';
import { onDocumentUpdated } from 'firebase-functions/v2/firestore';

import { db } from './admin';
import { REGION } from './domain';

const EMULATOR = process.env.FUNCTIONS_EMULATOR === 'true';

function participantIds(data: Record<string, unknown>): string[] {
  const raw = data.participantIds;
  if (!Array.isArray(raw)) return [];
  return raw.filter((value): value is string => typeof value === 'string');
}

function formatHour(value: unknown): string {
  const hour = Number(value);
  if (!Number.isInteger(hour) || hour < 0 || hour > 23) return 'your slot';
  const suffix = hour >= 12 ? 'PM' : 'AM';
  const display = hour % 12 === 0 ? 12 : hour % 12;
  return `${display}:00 ${suffix}`;
}

async function tokensForUsers(uids: string[]): Promise<string[]> {
  const unique = [
    ...new Set(uids.filter((uid) => typeof uid === 'string' && uid.length > 0)),
  ];
  if (unique.length === 0) return [];
  const snapshots = await db.getAll(
    ...unique.map((uid) => db.doc(`users/${uid}`))
  );
  const tokens = new Set<string>();
  for (const snapshot of snapshots) {
    if (!snapshot.exists) continue;
    const raw = snapshot.data()?.fcmTokens;
    if (!Array.isArray(raw)) continue;
    for (const token of raw) {
      if (typeof token === 'string' && token.length > 0) tokens.add(token);
    }
  }
  return [...tokens];
}

async function sendToUsers(
  uids: string[],
  title: string,
  body: string,
  data: Record<string, string>
): Promise<void> {
  if (EMULATOR) {
    logger.info('Skipping FCM send in the emulator', { title, body, uids });
    return;
  }
  const tokens = await tokensForUsers(uids);
  if (tokens.length === 0) return;

  for (let offset = 0; offset < tokens.length; offset += 500) {
    const batch = tokens.slice(offset, offset + 500);
    try {
      const response = await getMessaging().sendEachForMulticast({
        tokens: batch,
        notification: { title, body },
        data,
        android: {
          priority: 'high',
          notification: { channelId: 'courtflow_updates' },
        },
        apns: { payload: { aps: { sound: 'default' } } },
      });

      const stale: string[] = [];
      response.responses.forEach((result, index) => {
        if (result.success) return;
        const code = result.error?.code;
        if (
          code === 'messaging/registration-token-not-registered' ||
          code === 'messaging/invalid-registration-token'
        ) {
          stale.push(batch[index]);
        }
      });
      if (stale.length > 0) {
        await Promise.all(
          uids.map((uid) =>
            db
              .doc(`users/${uid}`)
              .update({ fcmTokens: FieldValue.arrayRemove(...stale) })
              .catch(() => undefined)
          )
        );
      }
    } catch (error) {
      logger.error('FCM send failed', error);
    }
  }
}

function bookingMessage(
  before: Record<string, unknown>,
  after: Record<string, unknown>
): { title: string; body: string } | null {
  const status = after.status;
  const previous = before.status;
  if (status === previous) return null;

  const facility =
    typeof after.facilityName === 'string' ? after.facilityName : 'your club';
  const court =
    typeof after.courtName === 'string' ? after.courtName : 'your court';
  const when = `${after.date ?? ''} at ${formatHour(after.startHour)}`;

  switch (status) {
    case 'payment_review':
      return {
        title: 'Payment proof received',
        body: `We received your proof for ${court} at ${facility}. Staff will review it shortly.`,
      };
    case 'verified':
      return {
        title: 'Booking verified',
        body: `Your ${court} booking at ${facility} is confirmed for ${when}.`,
      };
    case 'pending_payment':
      if (previous === 'payment_review') {
        return {
          title: 'Payment proof needs another look',
          body: `Staff could not approve the proof for ${court} at ${facility}. Upload a new screenshot before the hold expires.`,
        };
      }
      return null;
    case 'checked_in':
      return {
        title: 'Checked in',
        body: `You are checked in for ${court} at ${facility}.`,
      };
    case 'expired':
      return {
        title: 'Hold expired',
        body: `The hold for ${court} at ${facility} expired. The slot is available again.`,
      };
    default:
      return null;
  }
}

/** Sends booking status updates to the player's registered devices. */
export const notifyBookingStatus = onDocumentUpdated(
  {
    region: REGION,
    document: 'venues/{facilityId}/bookings/{bookingId}',
  },
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;
    const playerId = after.playerId;
    if (typeof playerId !== 'string' || playerId.length === 0) return;
    const message = bookingMessage(before, after);
    if (!message) return;
    await sendToUsers([playerId], message.title, message.body, {
      type: 'booking',
      facilityId: event.params.facilityId,
      bookingId: event.params.bookingId,
      status: String(after.status ?? ''),
      route: '/notifications',
    });
  }
);

/** Sends roster updates to everyone in an open-play session. */
export const notifyOpenPlayRoster = onDocumentUpdated(
  {
    region: REGION,
    document: 'venues/{facilityId}/openPlaySessions/{sessionId}',
  },
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    const beforeIds = participantIds(before);
    const afterIds = participantIds(after);
    if (
      beforeIds.length === afterIds.length &&
      beforeIds.every((id, index) => id === afterIds[index])
    ) {
      return;
    }
    if (afterIds.length === 0) return;

    const title =
      typeof after.title === 'string' ? after.title : 'Open play';
    const maxCapacity = Number(after.maxCapacity) || 0;
    const body =
      maxCapacity > 0
        ? `${title} now has ${afterIds.length}/${maxCapacity} players.`
        : `${title} now has ${afterIds.length} players.`;
    await sendToUsers(afterIds, 'Open play roster updated', body, {
      type: 'open_play',
      facilityId: event.params.facilityId,
      sessionId: event.params.sessionId,
      route: '/notifications',
    });
  }
);
