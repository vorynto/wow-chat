import { supa } from './supa.js';

// Matches the mobile app's URL detector.
const URL_RE = /((https?:\/\/|www\.)[^\s]+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?:\/[^\s]*)?)/i;
const URL_RE_G = new RegExp(URL_RE.source, 'gi');

export function firstUrl(text) {
  const m = (text || '').match(URL_RE);
  if (!m) return null;
  let u = m[0].replace(/[)\]}>.,!?;:'"]+$/, '');
  if (!/^https?:\/\//i.test(u)) u = 'https://' + u;
  return u;
}

// Ask the edge function (sender-side) to build the OG preview, normalized to the mobile `link`
// shape {url, t, d, img, iu}. Best-effort: any failure returns null and the message is sent plain.
export async function buildPreview(text) {
  const u = firstUrl(text);
  if (!u) return null;
  try {
    const { data, error } = await supa.functions.invoke('link-preview', { body: { url: u } });
    if (error || !data || data.error) return null;
    const link = { url: data.url || u };
    if (data.t) link.t = data.t;
    if (data.d) link.d = data.d;
    if (data.img) link.img = data.img;
    if (data.iu) link.iu = data.iu;
    if (!link.t && !link.d && !link.img && !link.iu) return null;
    return link;
  } catch (_) { return null; }
}

function b64Mime(b64) {
  try {
    const head = atob(b64.slice(0, 16));
    const b0 = head.charCodeAt(0), b1 = head.charCodeAt(1), b2 = head.charCodeAt(2), b3 = head.charCodeAt(3);
    if (b0 === 0x89 && b1 === 0x50) return 'image/png';
    if (b0 === 0xff && b1 === 0xd8) return 'image/jpeg';
    if (b0 === 0x47 && b1 === 0x49) return 'image/gif';
    if (b0 === 0x52 && b1 === 0x49 && b2 === 0x46 && b3 === 0x46) return 'image/webp';
  } catch (_) {}
  return 'image/png';
}

// A preview card DOM node from a `link` object (works for both mobile- and web-generated links).
export function previewCard(link) {
  const a = document.createElement('a');
  a.className = 'lp';
  a.href = /^https?:\/\//i.test(link.url) ? link.url : 'https://' + link.url;
  a.target = '_blank'; a.rel = 'noopener noreferrer';
  let host = '';
  try { host = new URL(a.href).hostname.replace(/^www\./, ''); } catch (_) {}
  if (link.img) {
    const img = document.createElement('img');
    img.src = 'data:' + b64Mime(link.img) + ';base64,' + link.img;
    img.onerror = () => img.remove();
    a.appendChild(img);
  } else if (link.iu) {
    const img = document.createElement('img');
    img.referrerPolicy = 'no-referrer';
    img.src = link.iu;
    img.onerror = () => img.remove();
    a.appendChild(img);
  }
  const b = document.createElement('div'); b.className = 'lp-b';
  if (link.t) { const t = document.createElement('div'); t.className = 'lp-t'; t.textContent = link.t; b.appendChild(t); }
  if (link.d) { const d = document.createElement('div'); d.className = 'lp-d'; d.textContent = link.d; b.appendChild(d); }
  if (host) { const h = document.createElement('div'); h.className = 'lp-h'; h.textContent = host; b.appendChild(h); }
  a.appendChild(b);
  return a;
}

// Append `text` to `el`, turning any URLs into clickable links (Instagram and the rest).
export function linkify(el, text) {
  const s = text || '';
  URL_RE_G.lastIndex = 0;
  let last = 0, m;
  while ((m = URL_RE_G.exec(s)) !== null) {
    if (m.index > last) el.appendChild(document.createTextNode(s.slice(last, m.index)));
    let raw = m[0]; let tail = '';
    const tm = raw.match(/[)\]}>.,!?;:'"]+$/);
    if (tm) { tail = tm[0]; raw = raw.slice(0, -tail.length); }
    const a = document.createElement('a');
    a.textContent = raw;
    a.href = /^https?:\/\//i.test(raw) ? raw : 'https://' + raw;
    a.target = '_blank'; a.rel = 'noopener noreferrer';
    a.className = 'inlink';
    el.appendChild(a);
    if (tail) el.appendChild(document.createTextNode(tail));
    last = m.index + m[0].length;
  }
  if (last < s.length) el.appendChild(document.createTextNode(s.slice(last)));
}
