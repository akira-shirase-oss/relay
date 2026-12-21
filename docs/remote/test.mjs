// node docs/remote/test.mjs — checks the page's code against the vector
// pinned in Tests/RelayCoreTests/RemoteTests.swift, and prints a sealed
// message for the Swift side to open.
import assert from 'node:assert/strict';
import { channel, seal, open, parseFragment, validServer, b64urlEncode } from './relay-remote.js';

const secret = Uint8Array.from({ length: 32 }, (_, i) => i);
const ch = await channel({ secret, server: 'https://ntfy.sh' });
console.log('macTopic   ', ch.macTopic);
console.log('phoneTopic ', ch.phoneTopic);
console.log('fingerprint', ch.fingerprint);

const expected = process.argv[2] && JSON.parse(process.argv[2]);
if (expected) {
  assert.equal(ch.macTopic, expected.macTopic);
  assert.equal(ch.phoneTopic, expected.phoneTopic);
  assert.equal(ch.fingerprint, expected.fingerprint);
}

// Round trip, and no reflection between directions.
const msg = { k: 'hello', n: 'testvector01', t: 1700000000000 };
const sealed = await seal(msg, ch.phoneKey, ch.phoneTopic, new Uint8Array(12).fill(7));
assert.deepEqual(await open(sealed, ch.phoneKey, ch.phoneTopic), msg);
assert.equal(await open(sealed, ch.macKey, ch.phoneTopic), null);
assert.equal(await open(sealed, ch.phoneKey, ch.macTopic), null);
assert.equal(await open('1.AAAA', ch.phoneKey, ch.phoneTopic), null);
console.log('pageSealed ', sealed);

// Pairing links.
const frag = '1.' + b64urlEncode(secret) + '.' + b64urlEncode(new TextEncoder().encode('https://ntfy.sh'));
assert.equal(parseFragment('#' + frag).server, 'https://ntfy.sh');
assert.equal(parseFragment('#2.' + frag.slice(2)), null);
assert.equal(validServer('http://ntfy.sh'), null);
assert.equal(validServer('http://localhost:8080/'), 'http://localhost:8080');

// A message sealed by Swift (argv[3]) opens here.
if (process.argv[3]) {
  const fromSwift = await open(process.argv[3], ch.macKey, ch.macTopic);
  assert.ok(fromSwift && fromSwift.k, 'Swift-sealed message did not open');
  console.log('fromSwift  ', JSON.stringify(fromSwift));
}
console.log('ok');

// Transport (mirrors RemoteTransportTests.swift).
{
  const { isFirebase, streamURL, postRequest, clearURL, deleteURL, firebaseEvents } = await import('./relay-remote.js');
  const fb = 'https://relay-x-default-rtdb.firebaseio.com';
  const t = 'relay' + 'ab'.repeat(16);
  assert.equal(isFirebase('https://ntfy.sh'), false);
  assert.equal(isFirebase(fb), true);
  assert.equal(isFirebase('https://firebaseio.com.evil.example'), false);
  assert.equal(streamURL('https://ntfy.sh', t), `https://ntfy.sh/${t}/sse`);
  assert.equal(streamURL(fb, t), `${fb}/t/${t}.json`);
  assert.deepEqual(postRequest(fb, t, '1.abc'), [`${fb}/t/${t}.json`, { method: 'POST', body: '"1.abc"' }]);
  assert.equal(postRequest('https://ntfy.sh', t, '1.abc')[1].headers.Priority, 'min');
  assert.equal(clearURL('https://ntfy.sh', t), null);
  assert.equal(deleteURL(fb, t, '../x'), null);
  assert.equal(deleteURL(fb, t, '-P1'), `${fb}/t/${t}/-P1.json`);
  const snap = JSON.stringify({ path: '/', data: { '-B': '1.b', '-A': '1.a', 'bad/id': '1.c', '-C': { x: 1 } } });
  assert.deepEqual(firebaseEvents('put', snap).map((e) => e.id), ['-A', '-B']);
  assert.deepEqual(firebaseEvents('put', JSON.stringify({ path: '/-D', data: '1.d' })), [{ id: '-D', message: '1.d' }]);
  assert.deepEqual(firebaseEvents('put', JSON.stringify({ path: '/-D', data: null })), []);
  assert.deepEqual(firebaseEvents('put', snap, '-A').map((e) => e.id), ['-B']);
  assert.deepEqual(firebaseEvents('keep-alive', 'null'), []);
  console.log('transport ok');
}
