// Relay Remote Control page. Text from the Mac is only ever put in the page
// with textContent; it is never parsed as HTML.
import {
  channel, seal, open, parseFragment, b64urlEncode, b64urlDecode, commandID,
  isFirebase, streamURL, postRequest, clearURL, deleteURL, firebaseEvents,
} from './relay-remote.js';

const $ = (id) => document.getElementById(id);
const STORE = 'relay-remote-pairing';
const KEYS = [
  ['1', '1'], ['2', '2'], ['3', '3'], ['enter', 'Return'], ['esc', 'Esc'],
  ['up', '↑'], ['down', '↓'], ['tab', 'Tab'], ['y', 'y'], ['n', 'n'], ['ctrl-c', 'Ctrl-C'],
];

let ch = null;
let source = null;
let sessions = [];
let host = '';
let screens = new Map();
let current = null; // session id shown in detail
let lastState = 0;
let waitTimer = null;

// ---- Pairing ------------------------------------------------------------

function loadPairing() {
  if (location.hash.length > 1) {
    const p = parseFragment(location.hash);
    // Take the key out of the address bar and history.
    history.replaceState(null, '', location.pathname);
    if (p) {
      localStorage.setItem(STORE, JSON.stringify({ secret: b64urlEncode(p.secret), server: p.server }));
      return p;
    }
    notice('That pairing link is not valid. Scan the code again.');
  }
  try {
    const saved = JSON.parse(localStorage.getItem(STORE) || 'null');
    if (saved) return { secret: b64urlDecode(saved.secret), server: saved.server };
  } catch { /* fall through */ }
  return null;
}

$('unpair').addEventListener('click', () => {
  if (!confirm('Unpair this phone? You will need to scan the code on your Mac again.')) return;
  localStorage.removeItem(STORE);
  source?.close();
  location.reload();
});

// ---- Connection ----------------------------------------------------------

let connecting = false;
async function connect() {
  // Startup and "page visible again" can both ask at once: one stream only.
  if (connecting) return;
  connecting = true;
  try { await openStream(); } finally { connecting = false; }
}

async function openStream() {
  source?.close();
  source = null;
  setDot('connecting');
  if (isFirebase(ch.server)) {
    // Firebase keeps what nobody read: start from an empty inbox.
    try { await fetch(clearURL(ch.server, ch.macTopic), { method: 'DELETE' }); } catch { /* offline: the stream says so */ }
    source = new EventSource(streamURL(ch.server, ch.macTopic));
    let lastID = null;
    let opened = false;
    const onEvent = (name) => async (event) => {
      if (!opened && JSON.parse(event.data || '{}').path === '/') { opened = true; hello(); }
      for (const { id, message } of firebaseEvents(name, event.data, lastID)) {
        lastID = id;
        fetch(deleteURL(ch.server, ch.macTopic, id), { method: 'DELETE' }).catch(() => {});
        await deliver(message);
      }
    };
    source.addEventListener('put', onEvent('put'));
    source.addEventListener('patch', onEvent('patch'));
    source.addEventListener('cancel', () => { setDot('offline'); notice('The database closed the connection.'); });
  } else {
    source = new EventSource(streamURL(ch.server, ch.macTopic));
    source.addEventListener('open', () => { setDot('connecting'); hello(); });
    source.addEventListener('message', async (event) => {
      let outer;
      try { outer = JSON.parse(event.data); } catch { return; }
      if (outer.event !== 'message' || typeof outer.message !== 'string') return;
      await deliver(outer.message);
    });
  }
  source.addEventListener('error', () => setDot('offline'));
}

async function deliver(sealed) {
  const msg = await open(sealed, ch.macKey, ch.macTopic);
  if (!msg || typeof msg.t !== 'number' || Date.now() - msg.t > 10 * 60 * 1000) return;
  receive(msg);
}

async function send(command) {
  const body = await seal({ ...command, n: commandID(), t: Date.now() }, ch.phoneKey, ch.phoneTopic);
  const what = isFirebase(ch.server) ? 'The database' : 'The ntfy server';
  try {
    const r = await fetch(...postRequest(ch.server, ch.phoneTopic, body));
    if (!r.ok) notice(r.status === 429 ? `${what} is rate-limiting. Try again in a minute.` : `${what} answered ${r.status}.`);
  } catch {
    // ntfy.sh refuses messages sent from web pages (CORS 403), which looks
    // the same as being offline here: say both.
    notice(navigator.onLine
      ? `${new URL(ch.server).host} did not accept the message. Public ntfy.sh blocks sending from web pages: use your own ntfy server or Firebase (Relay ▸ Settings ▸ Remote Control).`
      : 'You are offline. Check your connection.');
  }
}

let lastHello = 0;
function hello() {
  // ntfy's stream also sends a named "open" event: one hello is enough.
  if (Date.now() - lastHello < 2000) return;
  const sentAt = Date.now();
  lastHello = sentAt;
  send({ k: 'hello' });
  clearTimeout(waitTimer);
  // No answer in 4 s: ask once more (a message can be lost while the stream
  // opens), then say so at 9 s.
  waitTimer = setTimeout(() => {
    if (lastState >= sentAt) return;
    send({ k: 'hello' });
    waitTimer = setTimeout(() => {
      if (lastState >= sentAt) return;
      setDot('offline');
      notice('Your Mac did not answer. Is Relay open, with Remote Control on?');
    }, 5000);
  }, 4000);
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState !== 'visible' || !ch) return;
  if (!source || source.readyState === EventSource.CLOSED) connect(); else hello();
});

function receive(msg) {
  switch (msg.k) {
    case 'state':
      lastState = Date.now();
      clearTimeout(waitTimer);
      hideNotice();
      setDot('online');
      host = String(msg.host || 'Mac');
      sessions = Array.isArray(msg.sessions) ? msg.sessions : [];
      render();
      break;
    case 'screen':
      if (typeof msg.s === 'string' && typeof msg.text === 'string') {
        screens.set(msg.s, msg.text);
        if (msg.s === current) renderScreen();
      }
      break;
    case 'notice':
      notice(String(msg.text || ''));
      break;
  }
}

// ---- Views ---------------------------------------------------------------

const ORDER = { waiting: 0, working: 1, done: 2, running: 3, idle: 4, exited: 5 };
const LABEL = { waiting: 'needs you', working: 'working', done: 'done', running: 'running', idle: 'idle', exited: 'exited' };

function render() {
  const s = current && sessions.find((x) => x.id === current);
  if (current && !s) current = null;
  current ? renderDetail(s) : renderList();
}

function renderList() {
  $('back').hidden = true;
  $('detail').hidden = true;
  $('title').textContent = 'Relay';
  const waiting = sessions.filter((s) => s.state === 'waiting').length;
  $('subtitle').textContent = `${host} · ${sessions.length} session${sessions.length === 1 ? '' : 's'}` +
    (waiting ? ` · ${waiting} need${waiting === 1 ? 's' : ''} you` : '');
  const list = $('list');
  list.replaceChildren();
  const sorted = [...sessions].sort((a, b) => (ORDER[a.state] ?? 5) - (ORDER[b.state] ?? 5) || a.number - b.number);
  if (!sorted.length) {
    const p = document.createElement('p');
    p.className = 'muted';
    p.textContent = 'No sessions are open on your Mac.';
    list.append(p);
  }
  for (const s of sorted) {
    const card = document.createElement('button');
    card.className = `card ${s.state}`;
    const top = document.createElement('div');
    top.className = 'row';
    const name = document.createElement('strong');
    name.textContent = `${s.number}  ${s.title}`;
    const chip = document.createElement('span');
    chip.className = `chip ${s.state}`;
    chip.textContent = LABEL[s.state] || s.state;
    top.append(name, chip);
    card.append(top);
    const sub = [s.agent, s.folder].filter(Boolean).join(' · ');
    const detail = s.detail || '';
    if (sub || detail) {
      const p = document.createElement('p');
      p.textContent = [sub, detail].filter(Boolean).join(' — ');
      card.append(p);
    }
    card.addEventListener('click', () => openSession(s.id));
    list.append(card);
  }
  list.hidden = false;
}

function openSession(id) {
  current = id;
  render();
  send({ k: 'screen', s: id });
  window.scrollTo(0, 0);
}

function renderDetail(s) {
  $('list').hidden = true;
  $('back').hidden = false;
  $('title').textContent = `${s.number}  ${s.title}`;
  $('subtitle').textContent = [LABEL[s.state] || s.state, s.agent, s.detail].filter(Boolean).join(' · ');
  $('detail').hidden = false;
  $('detail').dataset.state = s.state;
  renderScreen();
}

function renderScreen() {
  const pre = $('screen');
  const text = screens.get(current);
  pre.textContent = text ?? 'Loading the screen…';
  pre.scrollTop = pre.scrollHeight;
}

$('back').addEventListener('click', () => { current = null; render(); });

for (const [key, label] of KEYS) {
  const b = document.createElement('button');
  b.type = 'button';
  b.textContent = label;
  b.className = key === 'ctrl-c' ? 'key danger' : 'key';
  b.addEventListener('click', () => {
    if (!current) return;
    if (key === 'ctrl-c' && !confirm('Send Ctrl-C? It interrupts what is running.')) return;
    send({ k: 'key', s: current, key });
    flash(b);
  });
  $('keys').append(b);
}

$('reply').addEventListener('submit', (e) => {
  e.preventDefault();
  const text = $('text').value;
  if (!current) return;
  send({ k: 'text', s: current, text, enter: true });
  $('text').value = '';
  flash($('send'));
});
$('text').addEventListener('keydown', (e) => {
  if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); $('reply').requestSubmit(); }
});

// ---- Bits ----------------------------------------------------------------

function setDot(state) { $('dot').className = `dot ${state}`; }
function flash(el) { el.classList.add('sent'); setTimeout(() => el.classList.remove('sent'), 400); }
function notice(text) { const n = $('notice'); n.textContent = text; n.hidden = !text; }
function hideNotice() { $('notice').hidden = true; }

// ---- Start ---------------------------------------------------------------

const pairing = loadPairing();
if (!pairing) {
  $('unpaired').hidden = false;
  setDot('offline');
} else {
  ch = await channel(pairing);
  $('fingerprint').textContent = `Code ${ch.fingerprint} · must match your Mac`;
  $('unpair').hidden = false;
  $('subtitle').textContent = 'Connecting…';
  connect();
}
