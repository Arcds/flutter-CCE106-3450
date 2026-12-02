// Generates an Ed25519 keypair for signed QR passes.
//
// Run:
//   node tools/qr/generate-keypair.mjs [output-directory]
//
// The private seed is written to <output-directory>/qr_signing_key.txt and the
// public key to <output-directory>/qr_public_key.txt. Upload the private seed
// to Secret Manager, then copy the public key to assets/qr_public_key.txt and
// rebuild the app. Never commit the private seed.
import { generateKeyPairSync } from 'node:crypto';
import { mkdirSync, writeFileSync } from 'node:fs';
import { join, resolve } from 'node:path';

const outputDirectory = resolve(process.argv[2] ?? 'tools/qr/out');
mkdirSync(outputDirectory, { recursive: true });

const { privateKey, publicKey } = generateKeyPairSync('ed25519');
const pkcs8 = privateKey.export({ format: 'der', type: 'pkcs8' });
const seed = Buffer.from(pkcs8).subarray(-32).toString('base64url');
const publicKeyValue = publicKey.export({ format: 'jwk' }).x;

if (typeof publicKeyValue !== 'string') {
  throw new Error('Could not export the Ed25519 public key.');
}

const privatePath = join(outputDirectory, 'qr_signing_key.txt');
const publicPath = join(outputDirectory, 'qr_public_key.txt');
writeFileSync(privatePath, `${seed}\n`, { mode: 0o600 });
writeFileSync(publicPath, `${publicKeyValue}\n`);

console.log(`Private seed written to ${privatePath}`);
console.log(`Public key written to ${publicPath}`);
console.log('Keep the private seed out of git and upload it to Secret Manager.');
