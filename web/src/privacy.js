// Privacy snap-back: whenever the tab is hidden or the window loses focus, return to the To-Do
// cover so an onlooker (or a tab preview) never sees the chat.
//
// A file picker also takes focus away, so pickers are opened through pickFile(): choosing a photo
// then doesn't throw the user out of the chat they're attaching it to.

const MAX_HOLD_MS = 2 * 60 * 1000;
let held = false;
let timer = null;
let hide = () => {};

const away = () => document.hidden || !document.hasFocus();

function release() {
  held = false;
  clearTimeout(timer);
  if (away()) hide(); // left for somewhere else in the meantime
}

// Back from the picker: the hold has done its job. The short delay covers browsers that bounce
// the focus once more while the dialog closes.
function back() {
  if (!held || document.hidden) return;
  clearTimeout(timer);
  timer = setTimeout(release, 700);
}

/** Open the file picker of [input] without the privacy snap-back closing the chat. */
export function pickFile(input) {
  held = true;
  clearTimeout(timer);
  timer = setTimeout(release, MAX_HOLD_MS);
  input.addEventListener('change', back, { once: true });
  input.addEventListener('cancel', back, { once: true });
  input.click();
}

export function startPrivacyGuard(onHide) {
  hide = onHide;
  const leave = () => { if (!held) hide(); };
  document.addEventListener('visibilitychange', () => { if (document.hidden) leave(); else back(); });
  window.addEventListener('focus', back);
  window.addEventListener('pagehide', leave);
  window.addEventListener('blur', leave);
}
