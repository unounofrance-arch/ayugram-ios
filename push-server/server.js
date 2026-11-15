// AyuGram push relay (Bark variant) — runs on your own server, no Apple Developer account needed.
//
// Telegram delivers notifications to a Web Push subscription (token type 10). Two encodings exist
// and this service accepts both:
//
//   aes128gcm  RFC 8291 — salt/rs/keyid live in the BODY:
//              salt(16) | rs(4) | idlen(1) | keyid(65) | ciphertext+tag
//   aesgcm     draft-03 — salt and dh live in HTTP HEADERS:
//              Encryption: salt=<b64url>; rs=4096
//              Crypto-Key: dh=<b64url 65-byte point>
//              body is ciphertext+tag only
//
// Subscriptions are persisted to disk, so restarting the service does not lose them.
//
// Run:
//   BARK_KEY=<device key from the Bark app> PORT=8080 node server.js
//
// Optional: BARK_SERVER (default https://api.day.app), BARK_GROUP (default AyuGram),
//           HOST, SUBS_FILE (default ./subscriptions.json).

import http from 'node:http';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const PORT = Number(process.env.PORT || 8080);
const HOST = process.env.HOST || '0.0.0.0';
const BARK_KEY = process.env.BARK_KEY || '';
const BARK_SERVER = (process.env.BARK_SERVER || 'https://api.day.app').replace(/\/+$/, '');
const BARK_GROUP = process.env.BARK_GROUP || 'AyuGram';
const SUBS_FILE = process.env.SUBS_FILE || path.join(process.cwd(), 'subscriptions.json');

// id -> { privateKey: base64url, auth: base64url, barkKey, activeUntil }
const subscriptions = new Map();

// ---------------------------------------------------------------- persistence

function loadSubscriptions() {
  try {
    const raw = fs.readFileSync(SUBS_FILE, 'utf8');
    const stored = JSON.parse(raw);
    for (const [id, value] of Object.entries(stored)) {
      subscriptions.set(id, value);
    }
    console.log(`loaded ${subscriptions.size} subscription(s) from ${SUBS_FILE}`);
  } catch (error) {
    if (error.code !== 'ENOENT') {
      console.log(`could not read ${SUBS_FILE}: ${error.message}`);
    }
  }
}

function saveSubscriptions() {
  const plain = {};
  for (const [id, value] of subscriptions.entries()) {
    plain[id] = value;
  }
  const temporary = `${SUBS_FILE}.tmp`;
  try {
    fs.writeFileSync(temporary, JSON.stringify(plain, null, 2), { mode: 0o600 });
    fs.renameSync(temporary, SUBS_FILE);
  } catch (error) {
    console.log(`could not write ${SUBS_FILE}: ${error.message}`);
  }
}

loadSubscriptions();

// ---------------------------------------------------------------- decryption

function hkdf(ikm, salt, info, length) {
  return Buffer.from(crypto.hkdfSync('sha256', ikm, salt, info, length));
}

function sharedSecret(privateKey, peerPublicKey) {
  const ecdh = crypto.createECDH('prime256v1');
  ecdh.setPrivateKey(privateKey);
  return { secret: ecdh.computeSecret(peerPublicKey), publicKey: ecdh.getPublicKey() };
}

/// Trailing zero padding after a 0x02 delimiter, as both drafts specify.
function stripPadding(padded) {
  let end = padded.length - 1;
  while (end >= 0 && padded[end] === 0) {
    end -= 1;
  }
  if (end < 0 || padded[end] !== 0x02) {
    return null;
  }
  return padded.subarray(0, end);
}

/// RFC 8291: salt, keyid and ciphertext all come from the body.
function decryptAes128Gcm(body, privateKey, authSecret) {
  if (body.length < 21 + 65 + 16) {
    return { ok: false, reason: `body too short for aes128gcm (${body.length})` };
  }
  const salt = body.subarray(0, 16);
  const idlen = body[20];
  if (idlen !== 65) {
    return { ok: false, reason: `aes128gcm keyid length ${idlen}` };
  }
  const keyId = body.subarray(21, 21 + idlen);
  const ciphertext = body.subarray(21 + idlen);

  const { secret, publicKey } = sharedSecret(privateKey, keyId);
  // RFC 8291: "WebPush: info" || 0x00 || ua_public || as_public — our key first, Telegram's second.
  const keyInfo = Buffer.concat([Buffer.from('WebPush: info\0'), publicKey, keyId]);
  const ikm = hkdf(secret, authSecret, keyInfo, 32);
  const cek = hkdf(ikm, salt, Buffer.from('Content-Encoding: aes128gcm\0'), 16);
  const nonce = hkdf(ikm, salt, Buffer.from('Content-Encoding: nonce\0'), 12);

  const decipher = crypto.createDecipheriv('aes-128-gcm', cek, nonce);
  decipher.setAuthTag(ciphertext.subarray(ciphertext.length - 16));
  const padded = Buffer.concat([
    decipher.update(ciphertext.subarray(0, ciphertext.length - 16)),
    decipher.final()
  ]);
  const plaintext = stripPadding(padded);
  return plaintext ? { ok: true, encoding: 'aes128gcm', plaintext } : { ok: false, reason: 'aes128gcm bad padding' };
}

/// draft-03: salt and dh come from the Encryption / Crypto-Key headers.
function decryptAesGcm(body, privateKey, authSecret, headers) {
  const salt = headers.salt;
  const peerKey = headers.dh;
  if (!salt || salt.length !== 16) {
    return { ok: false, reason: 'aesgcm needs a 16-byte salt header' };
  }
  if (!peerKey || peerKey.length !== 65) {
    return { ok: false, reason: `aesgcm needs a 65-byte dh header (got ${peerKey ? peerKey.length : 0})` };
  }
  if (body.length < 17) {
    return { ok: false, reason: `body too short for aesgcm (${body.length})` };
  }

  const { secret, publicKey } = sharedSecret(privateKey, peerKey);
  // prk = HKDF(auth_secret as salt, ecdh as ikm, "Content-Encoding: auth\0")
  const prk = hkdf(secret, authSecret, Buffer.from('Content-Encoding: auth\0'), 32);
  // context binds both public keys: "P-256" || 0x00 || len(ua) || ua || len(as) || as
  const context = Buffer.concat([
    Buffer.from('P-256\0'),
    Buffer.from([publicKey.length >> 8, publicKey.length & 0xff]),
    publicKey,
    Buffer.from([peerKey.length >> 8, peerKey.length & 0xff]),
    peerKey
  ]);
  const ikm = hkdf(prk, Buffer.alloc(0), context, 32);
  const cek = hkdf(ikm, salt, Buffer.from('Content-Encoding: aesgcm\0'), 16);
  const nonce = hkdf(ikm, salt, Buffer.from('Content-Encoding: nonce\0'), 12);

  const decipher = crypto.createDecipheriv('aes-128-gcm', cek, nonce);
  decipher.setAuthTag(body.subarray(body.length - 16));
  const padded = Buffer.concat([
    decipher.update(body.subarray(0, body.length - 16)),
    decipher.final()
  ]);
  const plaintext = stripPadding(padded);
  return plaintext ? { ok: true, encoding: 'aesgcm', plaintext } : { ok: false, reason: 'aesgcm bad padding' };
}

/// Reads the two header forms once, tolerating the extra parameters Telegram may add.
function readCryptoHeaders(req) {
  const result = { salt: null, dh: null };
  const encryption = String(req.headers['encryption'] || '');
  for (const part of encryption.split(';')) {
    const [name, value] = part.trim().split('=');
    if (name === 'salt' && value) {
      result.salt = Buffer.from(value.trim(), 'base64url');
    }
  }
  const cryptoKey = String(req.headers['crypto-key'] || '');
  for (const part of cryptoKey.split(';')) {
    const [name, value] = part.trim().split('=');
    if (name === 'dh' && value) {
      result.dh = Buffer.from(value.trim(), 'base64url');
    }
  }
  return result;
}

function decryptPush(body, privateKey, authSecret, req) {
  const headers = readCryptoHeaders(req);
  const attempts = [];

  const modern = decryptAes128Gcm(body, privateKey, authSecret);
  if (modern.ok) {
    return modern;
  }
  attempts.push(modern.reason);

  try {
    const legacy = decryptAesGcm(body, privateKey, authSecret, headers);
    if (legacy.ok) {
      return legacy;
    }
    attempts.push(legacy.reason);
  } catch (error) {
    attempts.push(`aesgcm: ${error.message}`);
  }

  return {
    ok: false,
    reason: `${attempts.join(' | ')} [enc=${req.headers['content-encoding'] || 'none'}, ${body.length} bytes, head=${body.subarray(0, 12).toString('hex')}]`
  };
}

// ---------------------------------------------------------------- Telegram payload

function readPushPayload(plaintext) {
  let text = plaintext.toString('utf8');
  try {
    const outer = JSON.parse(text);
    if (typeof outer.data === 'string') {
      text = outer.data;
    }
  } catch {
    // Not JSON: keep the raw text.
  }

  let title = 'AyuGram';
  let body = '';
  let url = null;
  try {
    const inner = JSON.parse(text);
    const first = Array.isArray(inner.messages) && inner.messages.length > 0 ? inner.messages[0] : inner;
    title = first.title || first.sender || first.sender_name || title;
    body = first.body || first.text || first.message || body;
    const peer = first.chat_id ?? first.peer_id ?? first.dialog_id;
    const messageId = first.msg_id ?? first.message_id;
    if (peer !== undefined && messageId !== undefined) {
      url = `tg://openmessage?chat_id=${encodeURIComponent(peer)}&message_id=${encodeURIComponent(messageId)}`;
    }
  } catch {
    body = text.slice(0, 400);
  }
  return {
    title: String(title || 'AyuGram').slice(0, 120),
    body: String(body || 'New message').slice(0, 400),
    url
  };
}

// ---------------------------------------------------------------- Bark

async function sendBark(key, message) {
  const payload = {
    title: message.title,
    body: message.body,
    group: BARK_GROUP,
    sound: 'default',
    ...(message.url ? { url: message.url } : {})
  };
  const response = await fetch(`${BARK_SERVER}/${encodeURIComponent(key)}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json; charset=utf-8' },
    body: JSON.stringify(payload)
  });
  let detail = '';
  try {
    detail = JSON.stringify(await response.json()).slice(0, 200);
  } catch {
    detail = String(response.status);
  }
  return { status: response.status, detail };
}

// ---------------------------------------------------------------- HTTP

function json(res, status, data) {
  const body = Buffer.from(JSON.stringify(data));
  res.writeHead(status, { 'content-type': 'application/json', 'content-length': body.length });
  res.end(body);
}

async function readBody(req) {
  const chunks = [];
  for await (const chunk of req) {
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, `http://${req.headers.host || 'localhost'}`);

  // The relay owns the key pair: the app asks for a subscription and only ever holds the public
  // half. Telegram encrypts to that public key, the relay decrypts with the private one it never
  // handed out, so the two can never drift apart.
  if (req.method === 'POST' && url.pathname === '/subscribe') {
    let data = {};
    try {
      const raw = (await readBody(req)).toString('utf8');
      data = raw ? JSON.parse(raw) : {};
    } catch {
      return json(res, 400, { error: 'bad json' });
    }
    const ecdh = crypto.createECDH('prime256v1');
    ecdh.generateKeys();
    const id = crypto.randomBytes(12).toString('hex');
    const auth = crypto.randomBytes(16).toString('base64url');
    const publicKey = ecdh.getPublicKey().toString('base64url');
    subscriptions.set(id, {
      privateKey: ecdh.getPrivateKey().toString('base64url'),
      auth,
      barkKey: data.barkKey || BARK_KEY,
      activeUntil: 0
    });
    saveSubscriptions();
    console.log(`subscribed ${id} (relay-generated key ${publicKey.slice(0, 16)}…)`);
    return json(res, 200, { id, publicKey, auth, path: `/push/${id}` });
  }

  if (req.method === 'POST' && url.pathname === '/register') {
    let data;
    try {
      data = JSON.parse((await readBody(req)).toString('utf8'));
    } catch {
      return json(res, 400, { error: 'bad json' });
    }
    const { id, privateKey, auth, barkKey, publicKey } = data;
    if (!id) {
      return json(res, 400, { error: 'id is required' });
    }
    // A client that obtained its subscription from /subscribe only updates the Bark key here: the
    // private key already lives on this server and must not be replaced by anything else.
    if (!privateKey) {
      const existing = subscriptions.get(id);
      if (!existing) {
        return json(res, 404, { error: 'unknown subscription; call /subscribe first' });
      }
      if (barkKey) {
        existing.barkKey = barkKey;
        saveSubscriptions();
      }
      console.log(`updated ${id} (bark key ${barkKey ? 'set' : 'kept'}, key ${existing.privateKey.slice(0, 8)}…)`);
      return json(res, 200, { ok: true });
    }
    if (!auth) {
      return json(res, 400, { error: 'auth is required with a private key' });
    }
    const key = Buffer.from(privateKey, 'base64url');
    const ecdh = crypto.createECDH('prime256v1');
    ecdh.setPrivateKey(key);
    const derived = ecdh.getPublicKey().toString('base64url');
    const claimed = typeof publicKey === 'string' && publicKey ? publicKey : null;
    const match = claimed ? (claimed === derived ? 'MATCH' : 'MISMATCH') : 'unreported';
    subscriptions.set(id, {
      privateKey,
      auth,
      barkKey: barkKey || BARK_KEY,
      activeUntil: 0
    });
    saveSubscriptions();
    console.log(`registered ${id} (${subscriptions.size} total, private key ${key.length} bytes, public key ${derived} ${match})`);
    if (match === 'MISMATCH') {
      console.log(`  the app says ${claimed}; the relay derives ${derived} — Telegram encrypts to the app's key`);
    }
    return json(res, 200, { ok: true, publicKey: derived, match });
  }

  if (req.method === 'POST' && url.pathname.startsWith('/push/')) {
    const id = url.pathname.slice('/push/'.length);
    const subscription = subscriptions.get(id);
    if (!subscription) {
      console.log(`push for unknown subscription ${id}`);
      return json(res, 200, { ok: true, skipped: 'unknown' });
    }
    if ((subscription.activeUntil || 0) > Date.now()) {
      return json(res, 200, { ok: true, skipped: 'active' });
    }
    const body = await readBody(req);
    let result;
    try {
      result = decryptPush(body, Buffer.from(subscription.privateKey, 'base64url'), Buffer.from(subscription.auth, 'base64url'), req);
    } catch (error) {
      result = { ok: false, reason: error.message };
    }
    if (!result.ok) {
      console.log(`decrypt failed for ${id}: ${result.reason}`);
      return json(res, 200, { ok: true, skipped: 'decrypt' });
    }
    const message = readPushPayload(result.plaintext);
    // A subscription stored before BARK_KEY was set carries no key of its own.
    const barkKey = subscription.barkKey || BARK_KEY;
    if (!barkKey) {
      console.log(`no Bark key for ${id}; decrypted "${message.title} — ${message.body.slice(0, 40)}" but cannot deliver`);
      return json(res, 200, { ok: true, skipped: 'no-key' });
    }
    console.log(`push ${id} [${result.encoding}]: ${message.title} — ${message.body.slice(0, 60)}`);
    try {
      const sent = await sendBark(barkKey, message);
      if (sent.status !== 200) {
        console.log(`bark ${sent.status}: ${sent.detail}`);
      }
    } catch (error) {
      console.log(`bark failed: ${error.message}`);
    }
    return json(res, 200, { ok: true });
  }

  if (req.method === 'POST' && url.pathname === '/active') {
    const id = url.searchParams.get('id');
    const subscription = subscriptions.get(id);
    if (subscription) {
      subscription.activeUntil = Date.now() + 60 * 1000;
    }
    return json(res, 200, { ok: true });
  }

  if (req.method === 'POST' && url.pathname === '/test') {
    if (!BARK_KEY) {
      return json(res, 400, { error: 'BARK_KEY is not set in the environment' });
    }
    try {
      const sent = await sendBark(BARK_KEY, {
        title: 'AyuGram',
        body: 'Тестовое уведомление с релея',
        url: null
      });
      console.log(`bark test: ${sent.status} ${sent.detail}`);
      return json(res, 200, { ok: sent.status === 200, status: sent.status, detail: sent.detail });
    } catch (error) {
      console.log(`bark test failed: ${error.message}`);
      return json(res, 500, { error: error.message });
    }
  }

  if (req.method === 'GET' && url.pathname === '/health') {
    return json(res, 200, {
      ok: true,
      subscriptions: subscriptions.size,
      barkKey: Boolean(BARK_KEY)
    });
  }

  json(res, 404, { error: 'not found' });
});

server.listen(PORT, HOST, () => {
  console.log(`push relay (Bark) on ${HOST}:${PORT}, bark ${BARK_SERVER}, subs ${SUBS_FILE}${BARK_KEY ? ', key set' : ', key comes from the app'}`);
});
