import { escapeHtml, isChatOpen } from './app.js';

// Shows photos and videos inside the page. Opening them in a new tab would take focus away and
// trip the privacy snap-back. Uses .scrim so that snap-back also removes the viewer.
export function openViewer({ url, name, video, onSend }) {
  if (!isChatOpen()) return; // left while it was still decrypting: don't cover the To-Do list
  const root = document.createElement('div'); root.className = 'scrim viewer';
  root.innerHTML = `
    <div class="vbar"><button class="back" data-a="close" aria-label="Close">‹</button>
      <div class="title">${escapeHtml(name || '')}</div>
      ${onSend ? '<button class="btn" data-a="send">Send</button>' : ''}
      <button class="btn ghost" data-a="save">Save</button></div>`;
  const media = document.createElement(video ? 'video' : 'img');
  if (video) { media.controls = true; media.autoplay = true; media.playsInline = true; } else media.alt = name || '';
  media.src = url;
  root.appendChild(media);
  root.querySelector('[data-a=close]').onclick = () => root.remove();
  root.querySelector('[data-a=save]').onclick = () => saveFile(url, name);
  if (onSend) root.querySelector('[data-a=send]').onclick = () => { root.remove(); onSend(); };
  root.onclick = (e) => { if (e.target === root) root.remove(); };
  document.body.appendChild(root);
}

export function saveFile(url, name) {
  const a = document.createElement('a');
  a.href = url; a.download = name || 'file';
  document.body.appendChild(a); a.click(); a.remove();
}
