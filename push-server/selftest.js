// Self test: encrypts a push exactly the way Telegram does, using the key pair the app registered,
// and posts it to the relay. If the relay decrypts it, the stored pair and the crypto are
// consistent — and any push that still fails is encrypted to a different key.
//
//   node selftest.js [baseURL] [subscriptionId]
//
// Defaults: http://127.0.0.1:8080 and the first subscription in SUBS_FILE (./subscriptions.json).

import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const BASE = (process.argv[2] || 'http://127.0.0.1:8080').replace(/\/+$/, '');
const WANTED = process.argv[3] || null;
const SUBS_FILE = process.env.SUBS_FILE || path.join(process.cwd(), 'subscriptions.json');

const hkdf = (ikm, salt, info, len) => Buffer.from(crypto.hkdfSync('sha256', ikm, salt, info, len));
const b64u = (b) => Buffer.from(b).toString('base64url');

let stored;
try {
  stored = JSON.parse(fs.readFileSync(SUBS_FILE, 'utf8'));
} catch (error) {
  console.log(`cannot read ${SUBS_FILE}: ${error.message}`);
  process.exit(1);
}

const ids = Object.keys(stored);
const id = WANTED || ids[0];
if (!id || !stored[id]) {
  console.log(`no subscription ${id || '(any)'} in ${SUBS_FILE}; known: ${ids.join(', ') || 'none'}`);
  process.exit(1);
}

const subscription = stored[id];
const privateKey = Buffer.from(subscription.privateKey, 'base64url');
const authSecret = Buffer.from(subscription.auth, 'base64url');

// The key pair the app registered: our public key is derived from its private key.
const ua = crypto.createECDH('prime256v1');
ua.setPrivateKey(privateKey);
const uaPublic = ua.getPublicKey();

// Telegram's side: a fresh ephemeral key per push.
const as = crypto.createECDH('prime256v1');
as.generateKeys();
const asPublic = as.getPublicKey();
const secret = as.computeSecret(uaPublic);
const salt = crypto.randomBytes(16);

const prk = hkdf(secret, authSecret, Buffer.from('Content-Encoding: auth\0'), 32);
const context = Buffer.concat([
  Buffer.from('P-256\0'),
  Buffer.from([uaPublic.length >> 8, uaPublic.length & 0xff]),
  uaPublic,
  Buffer.from([asPublic.length >> 8, asPublic.length & 0xff]),
  asPublic
]);
const ikm = hkdf(prk, Buffer.alloc(0), context, 32);
const cek = hkdf(ikm, salt, Buffer.from('Content-Encoding: aesgcm\0'), 16);
const nonce = hkdf(ikm, salt, Buffer.from('Content-Encoding: nonce\0'), 12);

const payload = JSON.stringify({
  data: JSON.stringify({
    messages: [{ title: 'SelfTest', body: 'Пуш, зашифрованный ключом из /register', chat_id: 1, msg_id: 1 }]
  })
});
const padded = Buffer.concat([Buffer.from(payload, 'utf8'), Buffer.from([0x02])]);
const cipher = crypto.createCipheriv('aes-128-gcm', cek, nonce);
const body = Buffer.concat([cipher.update(padded), cipher.final(), cipher.getAuthTag()]);

console.log(`subscription ${id}`);
console.log(`public key (derived) ${b64u(uaPublic)}`);
console.log(`auth ${b64u(authSecret)} (${authSecret.length} bytes), body ${body.length} bytes`);

const response = await fetch(`${BASE}/push/${id}`, {
  method: 'POST',
  headers: {
    'content-type': 'application/octet-stream',
    'content-encoding': 'aesgcm',
    encryption: `salt=${b64u(salt)};rs=4096`,
    'crypto-key': `dh=${b64u(asPublic)}`
  },
  body
});

let result = {};
try {
  result = await response.json();
} catch {}

console.log(`relay answered ${response.status} ${JSON.stringify(result)}`);

if (result.skipped === 'decrypt') {
  console.log('\nRESULT: the relay could NOT decrypt a push built from its own stored key pair.');
  console.log('That is a bug in the relay, not in the app.');
  process.exit(1);
}
if (result.skipped === 'no-key') {
  console.log('\nRESULT: decrypted, but no Bark key — set BARK_KEY in the environment.');
  process.exit(0);
}
console.log('\nRESULT: decrypted and forwarded. The stored pair is consistent.');
console.log('If Telegram pushes still fail, Telegram is encrypting to a different public key.');
