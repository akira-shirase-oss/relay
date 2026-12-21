# Firebase as Relay's message server

Remote Control normally uses ntfy.sh, which limits free use: a live screen
updates slowly, and ntfy.sh refuses messages sent from web pages. A Firebase
Realtime Database on the free Spark plan has no such limit for one Mac and a
phone, and is never paused for inactivity.

Messages stay end-to-end encrypted: the database sees random topic names and
sealed bytes, nothing else. A reader empties its inbox when it connects and
deletes each message once read, so nothing piles up.

## Set up

1. Create a Firebase project (console.firebase.google.com, or
   `npx firebase-tools projects:create <id>`).
2. Create its Realtime Database (Build ▸ Realtime Database ▸ Create database;
   any location; start in locked mode).
3. Put `database.rules.json` from this folder in place, in the console's Rules
   tab, or with `firebase.json` = `{"database":{"rules":"database.rules.json"}}`
   and `npx firebase-tools deploy --only database --project <id>`.
4. In Relay ▸ Settings ▸ Remote Control, set the message server to the
   database address (`https://<id>-default-rtdb.firebaseio.com`, or the
   `…firebasedatabase.app` one outside the US), press Use, and pair your phone
   again.

## What the rules allow

- Nothing at the root: topics cannot be listed.
- Under `t/<topic>`, where a topic is `relay` + 32 hex characters (what Relay
  derives from the pairing secret): reading, adding a sealed message
  (`1.` + base64url, at most 4,000 characters), deleting a message, and
  emptying the topic. Nothing else can be written.

Anyone who knows a topic name can read its sealed messages or add junk, as
with ntfy; they cannot open or forge a message without the pairing key, and
the Mac runs only fresh, correctly sealed commands, once.
