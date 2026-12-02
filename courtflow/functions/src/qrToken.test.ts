import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { test } from 'node:test';

import {
  qrPayloadIsWithinWindow,
  signQrToken,
  signingMaterialFromSeed,
  verifyQrToken,
} from './qrToken';

const material = signingMaterialFromSeed(
  createHash('sha256').update('courtflow-test-key').digest()
);
const otherMaterial = signingMaterialFromSeed(
  createHash('sha256').update('courtflow-other-key').digest()
);
const startsAt = new Date('2026-12-01T02:00:00.000Z');
const endsAt = new Date('2026-12-01T04:00:00.000Z');

function issue(): string {
  return signQrToken(
    {
      bookingId: 'booking-1',
      facilityId: 'facility-1',
      startsAt,
      endsAt,
      nonce: 'nonce-1',
    },
    material
  );
}

test('signed QR tokens verify and carry the expected window', () => {
  const token = issue();
  assert.equal(token.split('.').length, 2);

  const payload = verifyQrToken(token, material.publicKey);
  assert.ok(payload);
  assert.equal(payload.bookingId, 'booking-1');
  assert.equal(payload.facilityId, 'facility-1');
  assert.equal(payload.nonce, 'nonce-1');
  assert.equal(
    payload.nbf,
    Math.floor(startsAt.getTime() / 1000) - 30 * 60
  );
  assert.equal(payload.exp, Math.floor(endsAt.getTime() / 1000));
});

test('a tampered payload invalidates the signature', () => {
  const token = issue();
  const signature = token.split('.')[1];
  const forged = Buffer.from(
    JSON.stringify({
      bookingId: 'booking-2',
      facilityId: 'facility-1',
      nbf: 0,
      exp: 9999999999,
      nonce: 'forged',
    }),
    'utf8'
  ).toString('base64url');

  assert.equal(verifyQrToken(`${forged}.${signature}`, material.publicKey), null);
});

test('a token signed by another key is rejected', () => {
  const token = issue();
  assert.equal(verifyQrToken(token, otherMaterial.publicKey), null);
});

test('the validity window starts 30 minutes before the slot', () => {
  const payload = verifyQrToken(issue(), material.publicKey);
  assert.ok(payload);

  assert.equal(
    qrPayloadIsWithinWindow(
      payload,
      new Date(startsAt.getTime() - 30 * 60 * 1000)
    ),
    true
  );
  assert.equal(
    qrPayloadIsWithinWindow(
      payload,
      new Date(startsAt.getTime() - 30 * 60 * 1000 - 1000)
    ),
    false
  );
  assert.equal(qrPayloadIsWithinWindow(payload, endsAt), true);
  assert.equal(
    qrPayloadIsWithinWindow(payload, new Date(endsAt.getTime() + 1000)),
    false
  );
});

test('the development public key is stable', () => {
  const dev = signingMaterialFromSeed(
    createHash('sha256')
      .update('courtflow-dev-qr-signing-key-v1')
      .digest()
  );
  assert.equal(
    dev.publicKey,
    'Un9Gbq4svtIqlActRdt19TVUV9cdV9VbSd4yXnpX4o8'
  );
});
