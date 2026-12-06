// SlydeBack for X: background service worker.
// The page script can't reach SlydeBack for Mac itself (x.com's security rules apply to it),
// so every request to the Mac goes through here.

const BASE = 'http://127.0.0.1:47853';

async function status() {
  try {
    const res = await fetch(`${BASE}/v1/status`, { cache: 'no-store' });
    if (!res.ok) return { offline: false, ok: false, problem: `SlydeBack answered ${res.status}` };
    return await res.json();
  } catch {
    return { offline: true, ok: false };
  }
}

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg?.type === 'status') {
    status().then(sendResponse);
    return true; // answer asynchronously
  }
  if (msg?.type === 'saveTake') {
    fetch(`${BASE}/v1/takes`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ text: String(msg.text || ''), post: String(msg.post || '') }),
    }).then((r) => r.json()).then(sendResponse, () => sendResponse({ ok: false }));
    return true;
  }
  return false;
});

// One port per reply, so the page can cancel by disconnecting (the user typed again).
chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'slydeback-reply') return;
  const controller = new AbortController();
  port.onDisconnect.addListener(() => controller.abort());

  port.onMessage.addListener(async (msg) => {
    if (msg?.type !== 'reply') return;
    try {
      const res = await fetch(`${BASE}/v1/reply`, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(msg.payload),
        signal: controller.signal,
      });
      if (!res.ok || !res.body) {
        safePost(port, { type: 'error', message: `SlydeBack answered ${res.status}` });
        return;
      }
      const reader = res.body.getReader();
      const decoder = new TextDecoder();
      let buffer = '';
      for (;;) {
        const { value, done } = await reader.read();
        if (done) break;
        buffer += decoder.decode(value, { stream: true });
        let newline;
        while ((newline = buffer.indexOf('\n')) >= 0) {
          const line = buffer.slice(0, newline).trim();
          buffer = buffer.slice(newline + 1);
          if (!line) continue;
          try { safePost(port, JSON.parse(line)); } catch { /* skip a bad line */ }
        }
      }
    } catch (error) {
      if (error?.name === 'AbortError') return;
      safePost(port, { type: 'error', offline: true, message: "SlydeBack for Mac isn't running." });
    }
  });
});

function safePost(port, message) {
  try { port.postMessage(message); } catch { /* the page went away */ }
}
