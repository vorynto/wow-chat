import './style.css';
import { renderTodo, isChatOpen } from './app.js';
import { leaveChatToTodo } from './chat.js';
import { startPrivacyGuard } from './privacy.js';

// Boot into the To-Do cover.
renderTodo();

startPrivacyGuard(() => {
  try { if (isChatOpen()) leaveChatToTodo(); } catch (_) {}
});
