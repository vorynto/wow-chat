import { supa } from './supa.js';
import {
  ensureRegistered, peerDevice, encryptFor, decryptFrom, deviceId,
} from './signal.js';
import { syncMessagesFromBackup, backupMessage, fetchBackupMessage } from './backup.js';
import { avatarNode } from './avatar.js';
import { openSettings } from './settings.js';
import { app, renderTodo, escapeHtml, toast, showModal, setChatOpen, isChatOpen, LS } from './app.js';
import { encryptMedia, uploadMedia, fetchMedia, mimeFor, isImage, isVideo } from './media.js';
import { openVault, vaultBytes } from './vault.js';
import { openViewer, saveFile } from './viewer.js';
import { pickFile } from './privacy.js';
import { buildPreview, previewCard, linkify, firstUrl } from './link_preview.js';

let me = null;
let conv = null; // {id, peerId, handle, peerDev}
let channel = null;
const plainCache = () => LS.get('chat.cache', {});
function cachePlain(id, body) { const c = plainCache(); c[id] = body; LS.set('chat.cache', c); }

export async function enterChat() {
  setChatOpen(true);
  const { data: { user } } = await supa.auth.getUser();
  me = user?.id;
  try { await ensureRegistered(); } catch (e) { /* keys best-effort */ }
  // Fill in any history this browser can't decrypt itself (it's a new Signal
  // device) from the shared cloud backup. Idempotent; no-op if not unlocked.
  try { await syncMessagesFromBackup(); } catch (_) {}
  if (!isChatOpen()) return; // the tab was hidden while we were loading
  renderConversations();
}

export function leaveChatToTodo() {
  setChatOpen(false);
  if (channel) { try { supa.removeChannel(channel); } catch (_) {} channel = null; }
  conv = null;
  // Tear down the full-screen chat overlay (and any open modal) so the To-Do
  // cover is actually shown — the overlay lives on <body>, above #app, so just
  // re-rendering #app underneath would leave the chat visible. This is what
  // makes the privacy snap-back (tab hidden / app switch) and the back button work.
  document.querySelectorAll('.chat, .scrim').forEach((n) => n.remove());
  renderTodo();
}

// ───────────────────────── conversations ─────────────────────────
async function renderConversations() {
  conv = null;
  app.innerHTML = '';
  const root = document.createElement('div'); root.className = 'chat';
  root.innerHTML = `
    <div class="bar"><button class="back" id="back">‹</button><div class="title">Chats</div>
      <button class="back" id="settings" title="Settings">⚙</button>
      <button class="back" id="vault" title="Vault">🗄</button></div>
    <div class="list" id="list"><div class="center">Loading…</div></div>
    <button class="plus" id="plus">✎</button>`;
  document.body.appendChild(root);
  // keep a single chat overlay
  cleanupOverlays(root);
  root.querySelector('#back').onclick = leaveChatToTodo;
  root.querySelector('#plus').onclick = newChat;
  root.querySelector('#settings').onclick = () => openSettings(renderConversations);
  root.querySelector('#vault').onclick = () => openVault(me, { onBack: renderConversations, onSend: shareFromVault });

  const list = root.querySelector('#list');
  const { data: convs, error } = await supa
    .from('conversations').select('id, is_group, created_at').order('created_at', { ascending: false });
  if (error) { list.innerHTML = `<div class="center">Couldn’t load chats: ${escapeHtml(error.message)}</div>`; return; }
  if (!convs || !convs.length) { list.innerHTML = `<div class="center">No conversations yet.<br>Tap ✎ to start one.</div>`; return; }
  // Being in the app = incoming messages are "delivered" (double tick for the sender).
  for (const c of convs) supa.rpc('mark_messages_delivered', { p_conversation: c.id }).then(() => {}, () => {});
  list.innerHTML = '';
  for (const c of convs) {
    const peer = await conversationPeer(c.id);
    const el = document.createElement('div'); el.className = 'conv';
    const h = peer ? '@' + peer.handle : 'Chat';
    el.appendChild(avatarNode(peer?.userId || '', peer?.handle || '?', 44));
    const info = document.createElement('div');
    info.innerHTML = `<div class="nm">${escapeHtml(h)}</div><div class="pv">Encrypted</div>`;
    el.appendChild(info);
    el.onclick = () => openConversation(c.id, peer);
    list.appendChild(el);
  }
}

function cleanupOverlays(keep) {
  document.querySelectorAll('.chat').forEach((n) => { if (n !== keep) n.remove(); });
}

async function conversationPeer(convId) {
  const { data: members } = await supa
    .from('conversation_members').select('user_id').eq('conversation_id', convId).neq('user_id', me);
  if (!members || !members.length) return null;
  const otherId = members[0].user_id;
  const { data: mem } = await supa.from('memberships').select('handle').eq('user_id', otherId).maybeSingle();
  const dev = await peerDevice(otherId);
  return { userId: otherId, handle: mem?.handle || 'user', dev };
}

async function newChat() {
  const { data: rows } = await supa.from('memberships').select('user_id, handle').neq('user_id', me);
  if (!rows || !rows.length) { toast('No other members in your workspace yet.'); return; }
  showModal(`<h3>New chat</h3><div id="people"></div><button class="btn ghost" id="cancel">Cancel</button>`,
    (modal, close) => {
      const box = modal.querySelector('#people');
      rows.forEach((r) => {
        const b = document.createElement('button'); b.className = 'btn'; b.style.marginBottom = '8px';
        b.textContent = '@' + r.handle;
        b.onclick = async () => {
          close();
          const { data: cid, error } = await supa.rpc('get_or_create_direct', { p_other: r.user_id });
          if (error) { toast('Could not start chat: ' + error.message); return; }
          const peer = { userId: r.user_id, handle: r.handle, dev: await peerDevice(r.user_id) };
          openConversation(cid, peer);
        };
        box.appendChild(b);
      });
      modal.querySelector('#cancel').onclick = close;
    });
}

// ───────────────────────── one conversation ─────────────────────────
async function openConversation(id, peer) {
  conv = { id, peerId: peer?.userId, handle: peer?.handle || 'user', peerDev: peer?.dev };
  const root = document.querySelector('.chat');
  root.innerHTML = `
    <div class="bar">
      <button class="back" id="back">‹</button>
      <span id="peerava"></span>
      <div style="flex:1;min-width:0"><div class="title">@${escapeHtml(conv.handle)}</div><div class="lock" id="sub">🔒 end-to-end encrypted</div></div>
    </div>
    <div class="messages" id="msgs"><div class="center">Loading…</div></div>
    <div class="composer">
      <button class="send" id="attach" style="background:#3a3550">📎</button>
      <textarea id="inp" rows="1" placeholder="Message"></textarea>
      <button class="send" id="send">➤</button>
    </div>
    <input type="file" id="file" class="hidden" />`;
  root.querySelector('#back').onclick = renderConversations;
  if (conv.peerId) root.querySelector('#peerava').replaceWith(avatarNode(conv.peerId, conv.handle, 38));
  else root.querySelector('#peerava').remove();
  updateLastSeen(root.querySelector('#sub'));
  const inp = root.querySelector('#inp');
  inp.oninput = () => { inp.style.height = 'auto'; inp.style.height = Math.min(inp.scrollHeight, 120) + 'px'; };
  root.querySelector('#send').onclick = sendCurrent;
  inp.onkeydown = (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); sendCurrent(); } };
  const fileInput = root.querySelector('#file');
  const here = conv; // keep sending to this chat, whatever is on screen when it's ready
  root.querySelector('#attach').onclick = () => showModal(`
    <h3>Attach</h3>
    <button class="btn" id="dev">From this device</button>
    <button class="btn" id="vlt" style="margin-top:8px">From vault</button>
    <button class="btn ghost" id="cancel">Cancel</button>`, (modal, close) => {
    modal.querySelector('#dev').onclick = () => { close(); pickFile(fileInput); };
    modal.querySelector('#vlt').onclick = () => {
      close(); openVault(me, { pick: true, onSend: (items) => sendVaultItems(here, items) });
    };
    modal.querySelector('#cancel').onclick = close;
  });
  fileInput.onchange = () => { const f = fileInput.files[0]; if (f) sendFile(here, f); fileInput.value = ''; };

  await loadMessages();
  subscribe();
}

let msgs = [];
async function loadMessages() {
  const { data, error } = await supa
    .from('messages').select('*').eq('conversation_id', conv.id).order('created_at', { ascending: true });
  const box = document.querySelector('#msgs');
  if (error) { if (box) box.innerHTML = `<div class="center">${escapeHtml(error.message)}</div>`; return; }
  msgs = [];
  for (const r of data) msgs.push(await toMessage(r));
  renderMessages();
  // Viewing the conversation = incoming messages are "read" (blue ticks for the sender).
  supa.rpc('mark_messages_read', { p_conversation: conv.id }).then(() => {}, () => {});
}

async function toMessage(r) {
  const mine = r.sender_id === me;
  let text = plainCache()[r.id];
  if (text == null) {
    // Decrypt the copy addressed to this device (v2 fan-out). Works for peer messages and for
    // my own messages sent from another device; own messages from THIS browser are already cached.
    try {
      text = await decryptFrom(r.sender_id, conv.peerDev, r.body_enc);
      cachePlain(r.id, text);
      if (!mine) backupMessage(r.id, text); // so received messages survive on any device
    } catch (_) {
      // Not decryptable here (encrypted for another device). Recover from the cloud backup that
      // whichever device could read it uploaded.
      try { text = await fetchBackupMessage(r.id); } catch (_) { text = null; }
    }
  }
  let content = null;
  if (text != null) { try { content = JSON.parse(text); } catch (_) { content = { kind: 'text', text }; } }
  const m = { id: r.id, mine, at: new Date(r.created_at), kind: 'text', body: mine ? '[sent]' : '[unable to decrypt]',
    delivered: !!r.delivered_at, read: !!r.read_at };
  if (content) {
    if (content.kind === 'media') {
      m.kind = 'media';
      m.media = { path: r.media_path, key: content.key, name: content.name || 'file', type: content.type || mimeFor(content.name || '') };
      m.body = content.caption || '';
    } else {
      m.body = content.text ?? content.sticker ?? '';
      if (content.link) m.link = content.link;
    }
  }
  return m;
}

function renderMessages() {
  const box = document.querySelector('#msgs'); if (!box) return;
  box.innerHTML = '';
  for (const m of msgs) {
    const el = document.createElement('div'); el.className = 'msg ' + (m.mine ? 'me' : 'them');
    if (m.kind === 'media' && m.media && m.media.path && m.media.key) {
      el.appendChild(mediaNode(m.media));
      if (m.body) { const cap = document.createElement('div'); cap.textContent = m.body; el.appendChild(cap); }
    } else {
      const txt = document.createElement('div'); txt.className = 'txt';
      linkify(txt, m.body);
      el.appendChild(txt);
      if (m.link) el.appendChild(previewCard(m.link));
    }
    const t = document.createElement('div'); t.className = 'time';
    const ts = document.createElement('span'); ts.textContent = fmtTime(m.at); t.appendChild(ts);
    if (m.mine) {
      const tick = document.createElement('span');
      tick.className = 'tick' + (m.read ? ' read' : '');
      tick.textContent = (m.delivered || m.read) ? '✓✓' : '✓';
      t.appendChild(tick);
    }
    el.appendChild(t);
    box.appendChild(el);
  }
  box.scrollTop = box.scrollHeight;
}

function mediaNode(media) {
  if (isImage(media.type)) {
    const img = document.createElement('img');
    img.style.cssText = 'max-width:220px;max-height:260px;border-radius:10px;display:block;cursor:pointer';
    img.alt = media.name;
    fetchMedia(media.path, media.key).then((bytes) => {
      const url = URL.createObjectURL(new Blob([bytes], { type: media.type }));
      img.src = url; img.onclick = () => openViewer({ url, name: media.name });
    }).catch(() => { img.replaceWith(document.createTextNode('[image unavailable]')); });
    return img;
  }
  if (isVideo(media.type)) {
    const v = document.createElement('video');
    v.controls = true; v.style.cssText = 'max-width:240px;border-radius:10px;display:block';
    fetchMedia(media.path, media.key).then((bytes) => {
      v.src = URL.createObjectURL(new Blob([bytes], { type: media.type }));
    }).catch(() => { v.replaceWith(document.createTextNode('[video unavailable]')); });
    return v;
  }
  const a = document.createElement('button');
  a.className = 'send'; a.style.cssText = 'background:#3a3550;width:auto;height:auto;padding:8px 12px;border-radius:10px;color:#fff';
  a.textContent = '📄 ' + media.name;
  a.onclick = async () => {
    try {
      const bytes = await fetchMedia(media.path, media.key);
      const url = URL.createObjectURL(new Blob([bytes], { type: media.type }));
      saveFile(url, media.name);
    } catch (e) { toast('Open failed'); }
  };
  return a;
}

// Encrypt [body] for every device in the chat, store the message, and show it if that chat is open.
async function sendBody(to, body, mediaPath = null) {
  const envelope = await encryptFor(to.peerId, to.peerDev, body);
  const tenant = (await supa.rpc('current_tenant_id')).data;
  const { data, error } = await supa.from('messages').insert({
    tenant_id: tenant, conversation_id: to.id, sender_id: me, body_enc: envelope,
    ...(mediaPath ? { media_path: mediaPath } : {}),
  }).select('*').single();
  if (error) throw error;
  cachePlain(data.id, body);
  backupMessage(data.id, body);
  if (conv?.id === to.id && !msgs.some((m) => m.id === data.id)) {
    msgs.push(await toMessage(data));
    renderMessages();
  }
}

async function sendMedia(to, bytes, name, type, extra = {}) {
  const { cipher, keymat } = await encryptMedia(bytes);
  const path = await uploadMedia(to.id, cipher);
  await sendBody(to, JSON.stringify({ kind: 'media', name, type, key: keymat, ...extra }), path);
}

async function sendFile(to, file) {
  if (!to.peerDev) { toast('Can’t send yet — the other person must open the app once.'); return; }
  toast('Encrypting…');
  try {
    await sendMedia(to, new Uint8Array(await file.arrayBuffer()), file.name, file.type || mimeFor(file.name));
  } catch (e) { toast('Send failed: ' + (e.message || e)); }
}

async function sendVaultItems(to, items) {
  if (!to.peerDev) { toast('Can’t send yet — the other person must open the app once.'); return; }
  toast(items.length > 1 ? `Sending ${items.length} items…` : 'Sending…');
  let sent = 0;
  try {
    for (const it of items) {
      if (it.kind === 'link') await sendBody(to, JSON.stringify({ kind: 'text', text: it.url }));
      // fv = from my vault, so my phone doesn't save a second copy there.
      else await sendMedia(to, await vaultBytes(it), it.name || 'file', it.mime, { fv: 1 });
      sent++;
    }
    toast('Sent to @' + to.handle);
  } catch (e) {
    toast(`Send failed${items.length > 1 ? ` after ${sent} of ${items.length}` : ''}: ${e.message || e}`);
  }
}

// From the vault screen: pick a chat, then send there.
async function shareFromVault(items) {
  const { data: convs, error } = await supa
    .from('conversations').select('id, is_group').order('created_at', { ascending: false });
  if (error) { toast('Couldn’t load chats: ' + error.message); return; }
  const targets = [];
  for (const c of convs) {
    if (c.is_group) continue;
    const p = await conversationPeer(c.id);
    if (p) targets.push({ id: c.id, peerId: p.userId, handle: p.handle, peerDev: p.dev });
  }
  if (!isChatOpen()) return;
  if (!targets.length) { toast('Start a chat first, then send to it.'); return; }
  showModal('<h3>Send to</h3><div id="people"></div><button class="btn ghost" id="cancel">Cancel</button>', (modal, close) => {
    for (const t of targets) {
      const b = document.createElement('button'); b.className = 'btn'; b.style.marginBottom = '8px';
      b.textContent = '@' + t.handle;
      b.onclick = () => { close(); sendVaultItems(t, items); };
      modal.querySelector('#people').appendChild(b);
    }
    modal.querySelector('#cancel').onclick = close;
  });
}
function fmtTime(d) { let h = d.getHours() % 12; if (h === 0) h = 12; return `${h}:${String(d.getMinutes()).padStart(2, '0')} ${d.getHours() < 12 ? 'AM' : 'PM'}`; }

// Show the peer's presence in the chat header from memberships.last_seen_at,
// mirroring the mobile "online / last seen" subtitle.
async function updateLastSeen(subEl) {
  if (!subEl || !conv?.peerId) return;
  try {
    const { data } = await supa.from('memberships').select('last_seen_at').eq('user_id', conv.peerId).maybeSingle();
    const ls = data?.last_seen_at;
    if (!ls) return;
    const t = new Date(ls);
    const diff = Date.now() - t.getTime();
    let label;
    if (diff < 60000) label = 'online';
    else {
      const now = new Date();
      const sameDay = t.toDateString() === now.toDateString();
      label = 'last seen ' + (sameDay ? fmtTime(t) : t.toLocaleDateString() + ' ' + fmtTime(t));
    }
    subEl.textContent = '🔒 ' + label;
  } catch (_) {}
}

async function sendCurrent() {
  const inp = document.querySelector('#inp'); const text = inp.value.trim(); if (!text) return;
  inp.value = ''; inp.style.height = 'auto';
  const to = conv;
  if (!to.peerDev) { toast('Can’t send yet — the other person must open the app once.'); return; }
  const content = { kind: 'text', text };
  // Build an Open Graph preview (embedded in the E2E payload, like mobile). Bounded so a slow
  // site never holds the message hostage — send plain if it isn't ready in time.
  if (firstUrl(text)) {
    try {
      const link = await Promise.race([
        buildPreview(text),
        new Promise((r) => setTimeout(() => r(null), 5000)),
      ]);
      if (link) content.link = link;
    } catch (_) {}
  }
  const body = JSON.stringify(content);
  try {
    await sendBody(to, body);
  } catch (e) { toast('Send failed: ' + (e.message || e)); }
}

function senderDevice(envelope) { try { return JSON.parse(envelope).s; } catch (_) { return null; } }

function subscribe() {
  if (channel) { try { supa.removeChannel(channel); } catch (_) {} }
  channel = supa.channel('conv:' + conv.id)
    .on('postgres_changes',
      { event: 'INSERT', schema: 'public', table: 'messages', filter: 'conversation_id=eq.' + conv.id },
      async (payload) => {
        const r = payload.new;
        if (msgs.some((m) => m.id === r.id)) return;
        // Sent from this very browser: sendBody shows it. From my phone: show it here too.
        if (r.sender_id === me && senderDevice(r.body_enc) === deviceId()) return;
        const m = await toMessage(r);
        if (conv?.id !== r.conversation_id || msgs.some((x) => x.id === m.id)) return;
        msgs.push(m);
        renderMessages();
        if (r.sender_id === me) return;
        // I'm looking at this chat, so their new message is read immediately.
        supa.rpc('mark_messages_read', { p_conversation: conv.id }).then(() => {}, () => {});
      })
    .on('postgres_changes',
      { event: 'UPDATE', schema: 'public', table: 'messages', filter: 'conversation_id=eq.' + conv.id },
      (payload) => {
        const r = payload.new;
        const m = msgs.find((x) => x.id === r.id);
        if (!m) return;
        const nextDelivered = !!r.delivered_at, nextRead = !!r.read_at;
        if (m.delivered === nextDelivered && m.read === nextRead) return;
        m.delivered = nextDelivered; m.read = nextRead;
        renderMessages();
      })
    .subscribe();
}
