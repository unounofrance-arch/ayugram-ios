// AyuGram push relay (Bark variant) — runs on your own server, no Apple Developer account needed.
//
// Telegram delivers notifications to a Web Push subscription (token type 10) over HTTPS. Two
// encodings exist in the wild and this service accepts both:
//
//   aes128gcm  RFC 8291 — header salt(16) | rs(4) | idlen(1) | keyid | ciphertext+tag
//   aesgcm     older draft — same header layout, different key derivation and padding
//
// The body is decrypted, the notification text is read, and the message is forwarded to Bark,
// which owns the APNs certificate. Everything that fails is logged with the first bytes of the
// body, because a silent drop is impossible to debug from the phone.
//
// Run:
//   BARK_KEY=<device key from the Bark app> PORT=8080 node server.js
//
// Optional: BARK_SERVER (default https://api.day.app), BARK_GROUP (default AyuGram), HOST.

import http from 'node:http';
import crypto from 'node:crypto';

const PORT = Number(process.env.PORT || 8080);
const HOST = process.env.HOST || '0.0.0.0';
const BARK_KEY = process.env.BARK_KEY || '';
const BARK_SERVER = (process.env.BARK_SERVER || 'https://api.day.app').replace(/\/+$/, '');
const BARK_GROUP = process.env.BARK_GROUP || 'AyuGram';

// subscription id -> { privateKey, auth, barkKey, activeUntil, updated }
const subscriptions = new Map();

// ---------------------------------------------------------------- decryption

function hkdf(ikm, salt, info, length) {
  return Buffer.from(crypto.hkdfSync('sha256', ikm, salt, info, length));
}

/// Parses the shared header both encodings use. Returns null when the body cannot be one of them.
function readHeader(body) {
  if (body.length < 22) {
    return null;
  }
  const salt = body.subarray(0, 16);
  const rs = body.readUInt32BE(16);
  const idlen = body[20];
  if (idlen !== 65 || body.length < 21 + idlen + 16) {
    return null;
  }
  return {
    salt,
    rs,
    keyId: body.subarray(21, 21 + idlen),
    ciphertext: body.subarray(21 + idlen)
  };
}

function sharedSecret(privateKey, keyId) {
  const ecdh = crypto.createECDH('prime256v1');
  ecdh.setPrivateKey(privateKey);
  return { secret: ecdh.computeSecret(keyId), publicKey: ecdh.getPublicKey() };
}

function stripPadding(padded, delimiter) {
  let end = padded.length - 1;
  while (end >= 0 && padded[end] === 0) {
    end -= 1;
  }
  if (end < 0 || padded[end] !== delimiter) {
    return null;
  }
  return padded.subarray(0, end);
}

/// RFC 8291: ikm = HKDF(auth, ecdh, "WebPush: info" || 0x00 || ua_public || as_public).
function decryptAes128Gcm(header, privateKey, authSecret) {
  const { secret, publicKey } = sharedSecret(privateKey, header.keyId);
  const keyInfo = Buffer.concat([Buffer.from('WebPush: info\0'), header.keyId, publicKey]);
  const ikm = hkdf(secret, authSecret, keyInfo, 32);
  const cek = hkdf(ikm, header.salt, Buffer.from('Content-Encoding: aes128gcm\0'), 16);
  const nonce = hkdf(ikm, header.salt, Buffer.from('Content-Encoding: nonce\0'), 12);

  const decipher = crypto.createDecipheriv('aes-128-gcm', cek, nonce);
  decipher.setAuthTag(header.ciphertext.subarray(header.ciphertext.length - 16));
  const padded = Buffer.concat([
    decipher.update(header.ciphertext.subarray(0, header.ciphertext.length - 16)),
    decipher.final()
  ]);
  return stripPadding(padded, 0x02);
}

/// Older draft: the auth secret is the HKDF salt and the context binds both public keys.
function decryptAesGcm(header, privateKey, authSecret) {
  const { secret, publicKey } = sharedSecret(privateKey, header.keyId);
  const prk = hkdf(secret, authSecret, Buffer.from('Content-Encoding: auth\0'), 32);

  const context = Buffer.concat([
    Buffer.from('P-256\0'),
    Buffer.from([0, publicKey.length]),
    publicKey,
    Buffer.from([0, header.keyId.length]),
    header.keyId
  ]);
  const ikm = hkdf(prk, Buffer.alloc(0), context, 32);
  const cek = hkdf(ikm, header.salt, Buffer.from('Content-Encoding: aesgcm\0'), 16);
  const nonce = hkdf(ikm, header.salt, Buffer.from('Content-Encoding: nonce\0'), 12);

  const decipher = crypto.createDecipheriv('aes-128-gcm', cek, nonce);
  decipher.setAuthTag(header.ciphertext.subarray(header.ciphertext.length - 16));
  const padded = Buffer.concat([
    decipher.update(header.ciphertext.subarray(0, header.ciphertext.length - 16)),
    decipher.final()
  ]);
  return stripPadding(padded, 0x02);
}

/// Tries both encodings and reports which one worked, or why nothing did.
function decryptPush(body, privateKey, authSecret) {
  const header = readHeader(body);
  if (!header) {
    return {
      ok: false,
      reason: `unexpected header: ${body.length} bytes, starts ${body.subarray(0, 24).toString('hex')}`
    };
  }
  const attempts = [
    ['aes128gcm', decryptAes128Gcm],
    ['aesgcm', decryptAesGcm]
  ];
  const failures = [];
  for (const [name, decoder] of attempts) {
    try {
      const plaintext = decoder(header, privateKey, authSecret);
      if (plaintext) {
        return { ok: true, encoding: name, plaintext };
      }
      failures.push(`${name}: bad padding`);
    } catch (error) {
      failures.push(`${name}: ${error.message}`);
    }
  }
  return { ok: false, reason: failures.join(' | ') };
}

// ---------------------------------------------------------------- Telegram payload

/// Telegram sends {"data": "<json>"}; the inner JSON carries the text and the peer/message ids.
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

  if (req.method === 'POST' && url.pathname === '/register') {
    let data;
    try {
      data = JSON.parse((await readBody(req)).toString('utf8'));
    } catch {
      return json(res, 400, { error: 'bad json' });
    }
    const { id, privateKey, auth, barkKey } = data;
    if (!id || !privateKey || !auth) {
      return json(res, 400, { error: 'id, privateKey and auth are required' });
    }
    subscriptions.set(id, {
      privateKey: Buffer.from(privateKey, 'base64url'),
      auth: Buffer.from(auth, 'base64url'),
      barkKey: barkKey || BARK_KEY,
      activeUntil: 0,
      updated: Date.now()
    });
    console.log(`registered ${id} (${subscriptions.size} total, key ${Buffer.from(privateKey, 'base64url').length} bytes)`);
    return json(res, 200, { ok: true });
  }

  if (req.method === 'POST' && url.pathname.startsWith('/push/')) {
    const id = url.pathname.slice('/push/'.length);
    const subscription = subscriptions.get(id);
    if (!subscription) {
      return json(res, 200, { ok: true, skipped: 'unknown' });
    }
    if ((subscription.activeUntil || 0) > Date.now()) {
      return json(res, 200, { ok: true, skipped: 'active' });
    }
    const body = await readBody(req);
    const encoding = req.headers['content-encoding'] || '(none)';
    const result = decryptPush(body, subscription.privateKey, subscription.auth);
    if (!result.ok) {
      console.log(`decrypt failed for ${id}: ${result.reason} [encoding=${encoding}, ${body.length} bytes]`);
      return json(res, 200, { ok: true, skipped: 'decrypt' });
    }
    const message = readPushPayload(result.plaintext);
    if (!subscription.barkKey) {
      console.log(`no Bark key for ${id}; notification dropped`);
      return json(res, 200, { ok: true, skipped: 'no-key' });
    }
    console.log(`push ${id} [${result.encoding}]: ${message.title} — ${message.body.slice(0, 60)}`);
    try {
      const sent = await sendBark(subscription.barkKey, message);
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
  console.log(`push relay (Bark) on ${HOST}:${PORT}, bark ${BARK_SERVER}${BARK_KEY ? ', key set' : ', key comes from the app'}`);
});
