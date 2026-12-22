import { supa } from './supa.js';

// Profile pictures. Stored as a small (≤640px) base64 PNG on the user's `profiles`
// row (column avatar_b64), readable by same-tenant contacts via RLS. Own-avatar
// writes go through the `set_avatar` SECURITY DEFINER RPC — identical to mobile.

const _cache = new Map(); // userId -> base64 PNG ('' = none)

export function primeAvatar(userId, b64) { if (userId) _cache.set(userId, b64 || ''); }

export async function avatarFor(userId) {
  if (!userId) return '';
  if (_cache.has(userId)) return _cache.get(userId);
  try {
    const { data } = await supa.from('profiles').select('avatar_b64').eq('id', userId).maybeSingle();
    const b64 = data?.avatar_b64 || '';
    _cache.set(userId, b64);
    return b64;
  } catch (_) { return ''; }
}

export async function myUserId() {
  try { const { data: { user } } = await supa.auth.getUser(); return user?.id || null; } catch (_) { return null; }
}

/** Set (or clear, with b64=null) the signed-in user's avatar. */
export async function setMyAvatar(b64) {
  const { error } = await supa.rpc('set_avatar', { p_b64: b64 });
  if (error) throw error;
  const uid = await myUserId();
  if (uid) _cache.set(uid, b64 || '');
}

/**
 * A circular avatar element. Shows the handle's initial immediately, then swaps
 * in the photo once loaded. `px` is the diameter in CSS pixels.
 */
export function avatarNode(userId, handle, px = 44) {
  const el = document.createElement('div');
  el.className = 'ava';
  el.style.cssText =
    `width:${px}px;height:${px}px;min-width:${px}px;border-radius:50%;overflow:hidden;` +
    `display:grid;place-items:center;background:#5b4b8a;color:#fff;font-size:${Math.round(px * 0.42)}px;font-weight:600`;
  el.textContent = (handle || '?').charAt(0).toUpperCase();
  if (userId) {
    avatarFor(userId).then((b64) => {
      if (!b64) return;
      const img = document.createElement('img');
      img.alt = '';
      img.style.cssText = 'width:100%;height:100%;object-fit:cover';
      img.src = 'data:image/png;base64,' + b64;
      el.textContent = '';
      el.appendChild(img);
    }).catch(() => {});
  }
  return el;
}

/**
 * Downscale a picked image File to a square-ish PNG no wider than maxW and return
 * its base64 (no data: prefix), matching ProfileRepository.encodeAvatar on mobile.
 */
export async function encodeAvatarFile(file, maxW = 640) {
  const bitmap = await createImageBitmap(file);
  const scale = Math.min(1, maxW / bitmap.width);
  const w = Math.round(bitmap.width * scale);
  const h = Math.round(bitmap.height * scale);
  const canvas = document.createElement('canvas');
  canvas.width = w; canvas.height = h;
  canvas.getContext('2d').drawImage(bitmap, 0, 0, w, h);
  try { bitmap.close(); } catch (_) {}
  const dataUrl = canvas.toDataURL('image/png');
  return dataUrl.slice(dataUrl.indexOf(',') + 1); // strip "data:image/png;base64,"
}
