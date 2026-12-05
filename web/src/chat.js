import { supa } from './supa.js';
import {
  ensureRegistered, peerDevice, encryptFor, decryptFrom,
} from './signal.js';
import { app, renderTodo, escapeHtml, toast, showModal, setChatOpen, LS } from './app.js';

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
  renderConversations();
}

export function leaveChatToTodo() {
  setChatOpen(false);
  if (channel) { try { supa.removeChannel(channel); } catch (_) {} channel = null; }
  conv = null;
  renderTodo();
}

// ───────────────────────── conversations ─────────────────────────
async function renderConversations() {
  conv = null;
  app.innerHTML = '';
  const root = document.createElement('div'); root.className = 'chat';
  root.innerHTML = `
    <div class="bar"><button class="back" id="back">‹</button><div class="title">Chats</div></div>
    <div class="list" id="list"><div class="center">Loading…</div></div>
    <button class="plus" id="plus">✎</button>`;
  document.body.appendChild(root);
  // keep a single chat overlay
  cleanupOverlays(root);
  root.querySelector('#back').onclick = leaveChatToTodo;
  root.querySelector('#plus').onclick = newChat;

  const list = root.querySelector('#list');
  const { data: convs, error } = await supa
    .from('conversations').select('id, is_group, created_at').order('created_at', { ascending: false });
  if (error) { list.innerHTML = `<div class="center">Couldn’t load chats: ${escapeHtml(error.message)}</div>`; return; }
  if (!convs || !convs.length) { list.innerHTML = `<div class="center">No conversations yet.<br>Tap ✎ to start one.</div>`; return; }
  list.innerHTML = '';
  for (const c of convs) {
    const peer = await conversationPeer(c.id);
    const el = document.createElement('div'); el.className = 'conv';
    const h = peer ? '@' + peer.handle : 'Chat';
    el.innerHTML = `<div class="ava">${(peer?.handle || '?').charAt(0).toUpperCase()}</div>
      <div><div class="nm">${escapeHtml(h)}</div><div class="pv">Encrypted</div></div>`;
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
      <div><div class="title">@${escapeHtml(conv.handle)}</div><div class="lock">🔒 end-to-end encrypted</div></div>
    </div>
    <div class="messages" id="msgs"><div class="center">Loading…</div></div>
    <div class="composer">
      <textarea id="inp" rows="1" placeholder="Message"></textarea>
      <button class="send" id="send">➤</button>
    </div>`;
  root.querySelector('#back').onclick = renderConversations;
  const inp = root.querySelector('#inp');
  inp.oninput = () => { inp.style.height = 'auto'; inp.style.height = Math.min(inp.scrollHeight, 120) + 'px'; };
  root.querySelector('#send').onclick = sendCurrent;
  inp.onkeydown = (e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); sendCurrent(); } };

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
}

async function toMessage(r) {
  const mine = r.sender_id === me;
  let text = plainCache()[r.id];
  if (text == null && !mine) {
    try { text = await decryptFrom(conv.peerId, conv.peerDev, r.body_enc); cachePlain(r.id, text); }
    catch (_) { text = null; }
  }
  let body = '…';
  if (text != null) {
    try { const j = JSON.parse(text); body = j.text ?? (j.caption || '[media]'); } catch (_) { body = text; }
  } else body = mine ? '[sent]' : '[unable to decrypt]';
  return { id: r.id, mine, body, at: new Date(r.created_at) };
}

function renderMessages() {
  const box = document.querySelector('#msgs'); if (!box) return;
  box.innerHTML = '';
  for (const m of msgs) {
    const el = document.createElement('div'); el.className = 'msg ' + (m.mine ? 'me' : 'them');
    el.innerHTML = `${escapeHtml(m.body)}<div class="time">${fmtTime(m.at)}</div>`;
    box.appendChild(el);
  }
  box.scrollTop = box.scrollHeight;
}
function fmtTime(d) { let h = d.getHours() % 12; if (h === 0) h = 12; return `${h}:${String(d.getMinutes()).padStart(2, '0')} ${d.getHours() < 12 ? 'AM' : 'PM'}`; }

async function sendCurrent() {
  const inp = document.querySelector('#inp'); const text = inp.value.trim(); if (!text) return;
  inp.value = ''; inp.style.height = 'auto';
  if (!conv.peerDev) { toast('Can’t send yet — the other person must open the app once.'); return; }
  const body = JSON.stringify({ kind: 'text', text });
  try {
    const envelope = await encryptFor(conv.peerId, conv.peerDev, body);
    const tenant = (await supa.rpc('current_tenant_id')).data;
    const { data, error } = await supa.from('messages').insert({
      tenant_id: tenant, conversation_id: conv.id, sender_id: me, body_enc: envelope,
    }).select('id, created_at').single();
    if (error) throw error;
    cachePlain(data.id, body);
    msgs.push({ id: data.id, mine: true, body: text, at: new Date(data.created_at) });
    renderMessages();
  } catch (e) { toast('Send failed: ' + (e.message || e)); }
}

function subscribe() {
  if (channel) { try { supa.removeChannel(channel); } catch (_) {} }
  channel = supa.channel('conv:' + conv.id)
    .on('postgres_changes',
      { event: 'INSERT', schema: 'public', table: 'messages', filter: 'conversation_id=eq.' + conv.id },
      async (payload) => {
        const r = payload.new;
        if (msgs.some((m) => m.id === r.id)) return;
        if (r.sender_id === me) return; // already shown optimistically
        msgs.push(await toMessage(r));
        renderMessages();
      })
    .subscribe();
}
