// Relay Remote Control: the phone side of Sources/RelayCore/Remote.swift.
// Same derivation, same envelope: "1." + base64url(iv ‖ ciphertext ‖ tag)
// of the deflated JSON, AES-256-GCM, the topic as authenticated data.
// Runs in browsers and in Node (test.mjs).

const enc = new TextEncoder();
const dec = new TextDecoder();
export const VERSION = '1';
export const MAX_SIZE = 3900;

export function b64urlEncode(bytes) {
  let s = '';
  for (const b of bytes) s += String.fromCharCode(b);
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

export function b64urlDecode(text) {
  if (!/^[A-Za-z0-9_-]*$/.test(text)) throw new Error('bad base64url');
  let s = text.replace(/-/g, '+').replace(/_/g, '/');
  while (s.length % 4) s += '=';
  const bin = atob(s);
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

const hex = (bytes) => Array.from(bytes, (b) => b.toString(16).padStart(2, '0')).join('');

export function validServer(text) {
  let t = String(text).trim().replace(/\/+$/, '');
  let url;
  try { url = new URL(t); } catch { return null; }
  if (url.search || url.hash || url.username || url.password) return null;
  if (url.protocol === 'https:') return t;
  if (url.protocol === 'http:' && ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)) return t;
  return null;
}

/** Reads the fragment of a pairing link: "1.<secret>.<server>". */
export function parseFragment(fragment) {
  const parts = fragment.replace(/^#/, '').split('.');
  if (parts.length !== 3 || parts[0] !== VERSION) return null;
  try {
    const secret = b64urlDecode(parts[1]);
    const server = validServer(dec.decode(b64urlDecode(parts[2])));
    if (secret.length !== 32 || !server) return null;
    return { secret, server };
  } catch { return null; }
}

async function derive(secret, label) {
  const base = await crypto.subtle.importKey('raw', secret, 'HKDF', false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits(
    { name: 'HKDF', hash: 'SHA-256', salt: enc.encode('relay-remote-v1'), info: enc.encode(label) }, base, 256);
  return new Uint8Array(bits);
}

const aesKey = (raw) => crypto.subtle.importKey('raw', raw, 'AES-GCM', false, ['encrypt', 'decrypt']);

/** Topics, keys and the fingerprint for one pairing. */
export async function channel({ secret, server }) {
  const topic = async (label) => 'relay' + hex((await derive(secret, label)).slice(0, 16));
  return {
    server,
    macTopic: await topic('mac-to-phone topic'),
    phoneTopic: await topic('phone-to-mac topic'),
    macKey: await aesKey(await derive(secret, 'mac-to-phone key')),
    phoneKey: await aesKey(await derive(secret, 'phone-to-mac key')),
    fingerprint: hex((await derive(secret, 'fingerprint')).slice(0, 3)).toUpperCase(),
  };
}

async function pipe(bytes, stream) {
  const out = new Blob([bytes]).stream().pipeThrough(stream);
  return new Uint8Array(await new Response(out).arrayBuffer());
}

export async function seal(object, key, topic, iv = crypto.getRandomValues(new Uint8Array(12))) {
  const deflated = await pipe(enc.encode(JSON.stringify(object)), new CompressionStream('deflate-raw'));
  const ct = new Uint8Array(await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv, additionalData: enc.encode(topic) }, key, deflated));
  const combined = new Uint8Array(12 + ct.length);
  combined.set(iv);
  combined.set(ct, 12);
  return VERSION + '.' + b64urlEncode(combined);
}

export async function open(envelope, key, topic) {
  if (typeof envelope !== 'string' || envelope.length > 8192 || !envelope.startsWith(VERSION + '.')) return null;
  try {
    const combined = b64urlDecode(envelope.slice(2));
    if (combined.length <= 28) return null;
    const plain = await crypto.subtle.decrypt(
      { name: 'AES-GCM', iv: combined.slice(0, 12), additionalData: enc.encode(topic) }, key, combined.slice(12));
    const json = await pipe(new Uint8Array(plain), new DecompressionStream('deflate-raw'));
    return JSON.parse(dec.decode(json));
  } catch { return null; }
}

export function commandID() {
  return b64urlEncode(crypto.getRandomValues(new Uint8Array(12)));
}
