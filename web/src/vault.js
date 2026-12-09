import { supa } from './supa.js';
import { decryptFrom, peerDevice } from './signal.js';
import { LS, escapeHtml, toast } from './app.js';
import { fetchMedia, isImage, isVideo } from './media.js';

const cacheObj = () => LS.get('chat.cache', {});
function putPlain(id, b) { const c = cacheObj(); c[id] = b; LS.set('chat.cache', c); }

const URL_RE = /((https?:\/\/|www\.)[^\s]+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?:\/[^\s]*)?)/gi;

export async function openVault(me, onBack) {
  const root = document.createElement('div'); root.className = 'chat';
  root.innerHTML = `
    <div class="bar"><button class="back" id="back">‹</button><div class="title">Vault</div></div>
    <div style="display:flex;gap:6px;padding:8px 12px;background:var(--chat-panel);overflow:auto">
      ${['Images','Videos','Documents','Links'].map((t,i)=>`<button class="vtab" data-i="${i}" style="background:${i===0?'#7c4dff':'#2a2640'};color:#fff;border:0;border-radius:16px;padding:6px 14px">${t}</button>`).join('')}
    </div>
    <div class="list" id="vbody"><div class="center">Loading…</div></div>`;
  document.body.appendChild(root);
  root.querySelector('#back').onclick = () => { root.remove(); onBack && onBack(); };

  let data = { images: [], videos: [], documents: [], links: [] };
  try { data = await scan(me); } catch (e) { /* best-effort */ }

  const body = root.querySelector('#vbody');
  const tabs = [...root.querySelectorAll('.vtab')];
  const show = (i) => {
    tabs.forEach((t, j) => (t.style.background = j === i ? '#7c4dff' : '#2a2640'));
    renderTab(body, i, data);
  };
  tabs.forEach((t) => (t.onclick = () => show(+t.dataset.i)));
  show(0);
}

function renderTab(body, i, data) {
  body.innerHTML = '';
  if (i === 0) return renderMediaGrid(body, data.images);
  if (i === 1) return renderMediaGrid(body, data.videos, true);
  if (i === 2) return renderDocs(body, data.documents);
  return renderLinks(body, data.links);
}

function renderMediaGrid(body, items, video) {
  if (!items.length) { body.innerHTML = '<div class="center">Nothing here yet.</div>'; return; }
  const grid = document.createElement('div');
  grid.style.cssText = 'display:grid;grid-template-columns:repeat(3,1fr);gap:4px;padding:4px';
  for (const it of items) {
    const cell = document.createElement('div');
    cell.style.cssText = 'aspect-ratio:1;background:#201d2c;border-radius:6px;overflow:hidden;display:grid;place-items:center';
    if (video) cell.innerHTML = '<span style="font-size:28px">▶</span>';
    fetchMedia(it.path, it.key).then((bytes) => {
      const url = URL.createObjectURL(new Blob([bytes], { type: it.type }));
      if (video) { cell.onclick = () => window.open(url, '_blank'); }
      else { cell.innerHTML = ''; const img = document.createElement('img');
        img.src = url; img.style.cssText = 'width:100%;height:100%;object-fit:cover;cursor:pointer';
        img.onclick = () => window.open(url, '_blank'); cell.appendChild(img); }
    }).catch(() => {});
    grid.appendChild(cell);
  }
  body.appendChild(grid);
}

function renderDocs(body, items) {
  if (!items.length) { body.innerHTML = '<div class="center">No documents yet.</div>'; return; }
  for (const it of items) {
    const row = document.createElement('div'); row.className = 'conv';
    row.innerHTML = `<div class="ava">📄</div><div><div class="nm">${escapeHtml(it.name)}</div></div>`;
    row.onclick = async () => {
      try { const bytes = await fetchMedia(it.path, it.key);
        window.open(URL.createObjectURL(new Blob([bytes], { type: it.type })), '_blank');
      } catch (_) { toast('Open failed'); }
    };
    body.appendChild(row);
  }
}

function renderLinks(body, items) {
  if (!items.length) { body.innerHTML = '<div class="center">No links yet.</div>'; return; }
  for (const u of items) {
    const row = document.createElement('div'); row.className = 'conv';
    row.innerHTML = `<div class="ava">🔗</div><div><div class="nm" style="word-break:break-all">${escapeHtml(u)}</div></div>`;
    row.onclick = () => window.open(/^https?:\/\//i.test(u) ? u : 'https://' + u, '_blank');
    body.appendChild(row);
  }
}

async function scan(me) {
  const out = { images: [], videos: [], documents: [], links: [] };
  const seenLink = new Set();
  const { data: convs } = await supa.from('conversations').select('id').order('created_at', { ascending: false });
  for (const c of convs || []) {
    const { data: members } = await supa.from('conversation_members').select('user_id').eq('conversation_id', c.id).neq('user_id', me);
    const peerId = members?.[0]?.user_id;
    const dev = peerId ? await peerDevice(peerId) : null;
    const { data: rows } = await supa.from('messages').select('id, sender_id, body_enc, media_path, created_at')
      .eq('conversation_id', c.id).order('created_at', { ascending: false }).limit(200);
    for (const r of rows || []) {
      let text = cacheObj()[r.id];
      if (text == null && r.sender_id !== me && peerId && dev) {
        try { text = await decryptFrom(peerId, dev, r.body_enc); putPlain(r.id, text); } catch (_) { continue; }
      }
      if (text == null) continue;
      let content; try { content = JSON.parse(text); } catch (_) { content = { kind: 'text', text }; }
      if (content.kind === 'media' && r.media_path && content.key) {
        const item = { path: r.media_path, key: content.key, name: content.name || 'file', type: content.type || '' };
        if (isImage(item.type)) out.images.push(item);
        else if (isVideo(item.type)) out.videos.push(item);
        else out.documents.push(item);
      } else if (content.text) {
        const ms = content.text.match(URL_RE);
        if (ms) for (const u of ms) { const cl = u.replace(/[),.!?;:'"]+$/, ''); if (!seenLink.has(cl)) { seenLink.add(cl); out.links.push(cl); } }
      }
    }
  }
  return out;
}
