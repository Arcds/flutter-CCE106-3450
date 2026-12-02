import {
  createHash,
  createPrivateKey,
  createPublicKey,
  KeyObject,
  randomUUID,
  sign,
  verify,
} from 'node:crypto';

import { defineSecret } from 'firebase-functions/params';

/** Secret Manager value: a base64url 32-byte Ed25519 seed or a PKCS#8 PEM. */
export const QR_SIGNING_KEY = defineSecret('QR_SIGNING_KEY');

const EMULATOR = process.env.FUNCTIONS_EMULATOR === 'true';
const VALID_BEFORE_MS = 30 * 60 * 1000;
const ED25519_PKCS8_PREFIX = Buffer.from(
  '302e020100300506032b657004220420',
  'hex'
);
const ED25519_SPKI_PREFIX = Buffer.from(
  '302a300506032b6570032100',
  'hex'
);

// Deterministic emulator-only key. Production never falls back to this: a
// missing QR_SIGNING_KEY throws instead.
const DEV_SEED = createHash('sha256')
  .update('courtflow-dev-qr-signing-key-v1')
  .digest();

export interface QrSigningMaterial {
  privateKey: KeyObject;
  /** Raw 32-byte Ed25519 public key, base64url. */
  publicKey: string;
}

export interface QrPayload {
  bookingId: string;
  facilityId: string;
  /** Unix seconds; slot start minus 30 minutes. */
  nbf: number;
  /** Unix seconds; slot end. */
  exp: number;
  nonce: string;
}

function seedFromValue(value: string): Buffer {
  const normalized = value.trim().replace(/-/g, '+').replace(/_/g, '/');
  const seed = Buffer.from(normalized, 'base64');
  if (seed.length !== 32) {
    throw new Error(
      'QR_SIGNING_KEY must be a 32-byte base64url Ed25519 seed or a PKCS#8 PEM.'
    );
  }
  return seed;
}

function materialFromPrivateKey(privateKey: KeyObject): QrSigningMaterial {
  const jwk = createPublicKey(privateKey).export({ format: 'jwk' });
  if (typeof jwk.x !== 'string' || jwk.x.length === 0) {
    throw new Error('Could not derive the Ed25519 public key.');
  }
  return { privateKey, publicKey: jwk.x };
}

export function signingMaterialFromSeed(seed: Buffer): QrSigningMaterial {
  if (seed.length !== 32) {
    throw new Error('An Ed25519 seed must be exactly 32 bytes.');
  }
  const privateKey = createPrivateKey({
    key: Buffer.concat([ED25519_PKCS8_PREFIX, seed]),
    format: 'der',
    type: 'pkcs8',
  });
  return materialFromPrivateKey(privateKey);
}

/**
 * Loads the signing key. The emulator always uses the deterministic
 * development key so its tokens match `assets/qr_public_key.txt`, even when
 * the developer's machine can reach a production secret. Production requires
 * the Secret Manager value and throws when it is missing.
 */
export function qrSigningMaterial(): QrSigningMaterial {
  if (EMULATOR) {
    return signingMaterialFromSeed(DEV_SEED);
  }
  const trimmed = QR_SIGNING_KEY.value().trim();
  if (!trimmed) {
    throw new Error(
      'QR_SIGNING_KEY is not configured. Set the Secret Manager secret.'
    );
  }
  if (trimmed.includes('BEGIN')) {
    return materialFromPrivateKey(createPrivateKey(trimmed));
  }
  return signingMaterialFromSeed(seedFromValue(trimmed));
}

export function signQrToken(
  input: {
    bookingId: string;
    facilityId: string;
    startsAt: Date;
    endsAt: Date;
    nonce?: string;
  },
  material: QrSigningMaterial
): string {
  const nbf = Math.floor(
    (input.startsAt.getTime() - VALID_BEFORE_MS) / 1000
  );
  const exp = Math.floor(input.endsAt.getTime() / 1000);
  if (!(exp > nbf)) {
    throw new Error('QR validity window is invalid.');
  }
  const payload: QrPayload = {
    bookingId: input.bookingId,
    facilityId: input.facilityId,
    nbf,
    exp,
    nonce: input.nonce ?? randomUUID(),
  };
  const encoded = Buffer.from(JSON.stringify(payload), 'utf8').toString(
    'base64url'
  );
  const signature = sign(
    null,
    Buffer.from(encoded, 'utf8'),
    material.privateKey
  ).toString('base64url');
  return `${encoded}.${signature}`;
}

function publicKeyObject(publicKey: string): KeyObject {
  const raw = Buffer.from(
    publicKey.trim().replace(/-/g, '+').replace(/_/g, '/'),
    'base64'
  );
  if (raw.length !== 32) {
    throw new Error('An Ed25519 public key must be exactly 32 bytes.');
  }
  return createPublicKey({
    key: Buffer.concat([ED25519_SPKI_PREFIX, raw]),
    format: 'der',
    type: 'spki',
  });
}

/** Verifies the signature only. Callers must still enforce the time window. */
export function verifyQrToken(
  token: string,
  publicKey: string
): QrPayload | null {
  const parts = token.split('.');
  if (parts.length !== 2) return null;
  const [encoded, signature] = parts;
  if (!encoded || !signature) return null;
  try {
    const valid = verify(
      null,
      Buffer.from(encoded, 'utf8'),
      publicKeyObject(publicKey),
      Buffer.from(signature, 'base64url')
    );
    if (!valid) return null;
    const payload = JSON.parse(
      Buffer.from(encoded, 'base64url').toString('utf8')
    ) as Partial<QrPayload>;
    if (
      typeof payload.bookingId !== 'string' ||
      typeof payload.facilityId !== 'string' ||
      typeof payload.nbf !== 'number' ||
      typeof payload.exp !== 'number' ||
      typeof payload.nonce !== 'string' ||
      !Number.isInteger(payload.nbf) ||
      !Number.isInteger(payload.exp)
    ) {
      return null;
    }
    return payload as QrPayload;
  } catch {
    return null;
  }
}

export function qrPayloadIsWithinWindow(
  payload: QrPayload,
  now: Date = new Date()
): boolean {
  const seconds = Math.floor(now.getTime() / 1000);
  return seconds >= payload.nbf && seconds <= payload.exp;
}
