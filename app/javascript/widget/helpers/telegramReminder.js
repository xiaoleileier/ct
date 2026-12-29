import { IFrameHelper } from './utils';

export const CLOSE_REQUEST = 'chatwoot:request-close';

export function requestWidgetClose() {
  const event = new Event(CLOSE_REQUEST, { cancelable: true });
  if (window.dispatchEvent(event))
    IFrameHelper.sendMessage({ event: 'closeWindow' });
}

export function telegramUrl(value) {
  if (!value) return '';
  try {
    const url = new URL(value);
    if (
      url.protocol !== 'https:' ||
      !['t.me', 'telegram.me'].includes(url.host) ||
      url.username ||
      url.password ||
      !/^\/[a-z0-9_+]/i.test(url.pathname)
    )
      return '';
    return url.href;
  } catch {
    return '';
  }
}

// Keep the cooldown even when an embedded browser denies storage access.
const shown = new Map();
export function wasReminded(key, hours) {
  let last = shown.get(key) || 0;
  try {
    if (window.sessionStorage.getItem(key)) return true;
    last = Math.max(last, Number(window.localStorage.getItem(key)) || 0);
  } catch {
    // Use the current page's in-memory timestamp.
  }
  return last > 0 && Date.now() - last < hours * 3600000;
}

export function rememberReminder(key, joined = false) {
  const now = Date.now();
  shown.set(key, joined ? Infinity : now);
  try {
    if (joined) window.sessionStorage.setItem(key, 'joined');
    window.localStorage.setItem(key, String(now));
  } catch {
    // Third-party storage may be blocked.
  }
}
