// AyuGram push relay (Bark variant) — runs on your own server, no Apple Developer account needed.
//
// Telegram cannot send APNs pushes to a fork: it holds no certificate for our bundle id. It can,
// however, deliver a Web Push (token type 10) to any HTTPS endpoint, encrypted with RFC 8291
// (aes128gcm). This service decrypts that body and forwards the notification to the Bark app,
// which owns the APNs certificate. The banner therefore comes from Bark, not from AyuGram.
//
// Run:
//   BARK_KEY=<device key from the Bark app> PORT=8080 node server.js
//
// Optional: BARK_SERVER (default https://api.day.app), BARK_GROUP (default AyuGram).

import http from 'node:http';
import crypto from 'node:crypto';

const PORT = Number(process.env.PORT || 8080);
const HOST = process.env.HOST || '0.0.0.0';
const BARK_KEY = process.env.BARK_KEY || '';
const BARK_SERVER = (process.env.BARK_SERVER || 'https://api.day.app').replace(/\/+$/, '');
const BARK_GROUP = process.env.BARK_GROUP || 'AyuGram';

// subscription id -> { privateKey, auth, barkKey, updated }
const subscriptions = new Map();

// ---------------------------------------------------------------- RFC 8291 decryption

function hkdf(ikm, salt, info, length) {
  return Buffer.from(crypto.hkdfSync('sha256', ikm, salt, info, length));
}

/// Decrypts one aes128gcm body produced by Telegram's push service.
/// The body is: salt(16) | rs(4) | idlen(1) | keyid(idlen) | ciphertext+tag.
function decryptPush(body, privateKey, authSecret) {
  const salt = body.subarray(0, 16);
  const idlen = body[20];
  const keyId = body.subarray(21, 21 + idlen);
  const ciphertext = body.subarray(21 + idlen);
  if (keyId.length !== 65 || ciphertext.length < 17) {
    throw new Error('bad body');
  }

  const ecdh = crypto.createECDH('prime256v1');
  ecdh.setPrivateKey(privateKey);
  const sharedSecret = ecdh.computeSecret(keyId);

  // ikm = HKDF(auth_secret, ecdh_secret, "WebPush: info" || 0x00 || ua_public || as_public, 32)
  const keyInfo = Buffer.concat([Buffer.from('WebPush: info\0'), keyId, ecdh.getPublicKey()]);
  const ikm = hkdf(sharedSecret, authSecret, keyInfo, 32);

  const cek = hkdf(ikm, salt, Buffer.from('Content-Encoding: aes128gcm\0'), 16);
  const nonce = hkdf(ikm, salt, Buffer.from('Content-Encoding: nonce\0'), 12);

  const decipher = crypto.createDecipheriv('aes-128-gcm', cek, nonce);
  decipher.setAuthTag(ciphertext.subarray(ciphertext.length - 16));
  const padded = Buffer.concat([
    decipher.update(ciphertext.subarray(0, ciphertext.length - 16)),
    decipher.final()
  ]);

  // Record padding: zero bytes after the 0x02 delimiter.
  let end = padded.length - 1;
  while (end >= 0 && padded[end] === 0) {
    end -= 1;
  }
  if (end < 0 || padded[end] !== 0x02) {
    throw new Error('bad padding');
  }
  return padded.subarray(0, end);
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
      // tg:// opens AyuGram itself, straight in that chat.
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
    // Tapping the banner opens the chat instead of the Bark app.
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

  // The app registers its subscription keys and, optionally, its own Bark key.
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
      updated: Date.now()
    });
    console.log(`registered ${id} (${subscriptions.size} total)`);
    return json(res, 200, { ok: true });
  }

  // Telegram delivers here; the subscription id is the last path segment.
  if (req.method === 'POST' && url.pathname.startsWith('/push/')) {
    const id = url.pathname.slice('/push/'.length);
    const subscription = subscriptions.get(id);
    if (!subscription) {
      // Acknowledge anyway so Telegram does not retry a subscription we do not know.
      return json(res, 200, { ok: true, skipped: 'unknown' });
    }
    // The app is on screen: the message is already visible, so no banner.
    if ((subscription.activeUntil || 0) > Date.now()) {
      return json(res, 200, { ok: true, skipped: 'active' });
    }
    const body = await readBody(req);
    let message;
    try {
      message = readPushPayload(decryptPush(body, subscription.privateKey, subscription.auth));
    } catch (error) {
      console.log(`decrypt failed for ${id}: ${error.message}`);
      return json(res, 200, { ok: true, skipped: 'decrypt' });
    }
    if (!subscription.barkKey) {
      console.log(`no Bark key for ${id}; notification dropped`);
      return json(res, 200, { ok: true, skipped: 'no-key' });
    }
    console.log(`push ${id}: ${message.title} — ${message.body.slice(0, 60)}`);
    try {
      const result = await sendBark(subscription.barkKey, message);
      if (result.status !== 200) {
        console.log(`bark ${result.status}: ${result.detail}`);
      }
    } catch (error) {
      console.log(`bark failed: ${error.message}`);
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
