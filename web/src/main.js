import './style.css';
import { renderTodo, isChatOpen } from './app.js';
import { leaveChatToTodo } from './chat.js';

// Boot into the To-Do cover.
renderTodo();

// Privacy: whenever the tab is hidden or the window loses focus, snap back to the To-Do app so
// an onlooker (or a tab preview) never sees the chat.
function hideChat() {
  try { if (isChatOpen()) leaveChatToTodo(); } catch (_) {}
}
document.addEventListener('visibilitychange', () => { if (document.hidden) hideChat(); });
window.addEventListener('pagehide', hideChat);
window.addEventListener('blur', hideChat);
