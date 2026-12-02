import { HttpsError, onCall } from 'firebase-functions/v2/https';

import { db } from './admin';
import { REGION } from './domain';
import { requireString, requireUid } from './validation';

function participantIds(data: Record<string, unknown>): string[] {
  const raw = data.participantIds;
  if (!Array.isArray(raw)) return [];
  return raw.filter((value): value is string => typeof value === 'string');
}

/**
 * Joins an open-play session atomically. Capacity is derived from the roster,
 * so two simultaneous joins cannot overbook the last slot.
 */
export const joinOpenPlay = onCall({ region: REGION }, async (request) => {
  const uid = requireUid(request);
  const facilityId = requireString(request.data, 'facilityId');
  const sessionId = requireString(request.data, 'sessionId');
  const sessionRef = db.doc(
    `venues/${facilityId}/openPlaySessions/${sessionId}`
  );

  await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(sessionRef);
    if (!snapshot.exists) {
      throw new HttpsError('not-found', 'That open-play session was not found.');
    }
    const data = snapshot.data() ?? {};
    const current = participantIds(data);
    if (current.includes(uid)) return;

    const maxCapacity = Number(data.maxCapacity) || 0;
    if (maxCapacity <= 0 || current.length >= maxCapacity) {
      throw new HttpsError(
        'resource-exhausted',
        'This session is already full.'
      );
    }

    const next = [...current, uid];
    transaction.update(sessionRef, {
      participantIds: next,
      currentCount: next.length,
    });
  });

  return { ok: true };
});

/** Leaves an open-play session and releases the roster spot. */
export const leaveOpenPlay = onCall({ region: REGION }, async (request) => {
  const uid = requireUid(request);
  const facilityId = requireString(request.data, 'facilityId');
  const sessionId = requireString(request.data, 'sessionId');
  const sessionRef = db.doc(
    `venues/${facilityId}/openPlaySessions/${sessionId}`
  );

  await db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(sessionRef);
    if (!snapshot.exists) {
      throw new HttpsError('not-found', 'That open-play session was not found.');
    }
    const data = snapshot.data() ?? {};
    const current = participantIds(data);
    if (!current.includes(uid)) return;

    const next = current.filter((participant) => participant !== uid);
    transaction.update(sessionRef, {
      participantIds: next,
      currentCount: next.length,
    });
  });

  return { ok: true };
});
