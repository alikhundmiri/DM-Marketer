# SlydeBack for X (Chrome extension)

Adds a suggestion panel under X's reply box. You type, pause, and SlydeBack for Mac finishes the
reply with Apple Intelligence on your Mac. Tab uses it, Esc hides it, Option-Space asks now.

## How it talks to the Mac
The Mac app (`SlydeBackMac/LocalBridge.swift`) listens on `http://127.0.0.1:47853`, loopback only.
Requests that carry a web page's Origin are refused. The extension's background worker calls:

- `GET /v1/status` for cards and whether Apple Intelligence is ready
- `POST /v1/reply` with `{post, draft, cardID, level, shorten}`, answered as NDJSON lines:
  `takes` (the user's takes it's using), `partial` while the model writes, then `done` or `error`.
- `POST /v1/takes` with `{text, post}` when the user posts a reply on X. The Mac app keeps it as
  a take if "Save the replies I post on X as takes" is on.

This works for a sandboxed Mac App Store app (entitlement `network.server`), unlike Chrome's
native messaging, which needs a manifest written outside the sandbox.

## Try it
1. Open SlydeBack for Mac (it must be running; it lives in the menu bar).
2. In Chrome: `chrome://extensions` → Developer mode → Load unpacked → pick this folder.
3. Open a post on x.com, click Reply, type a rough reply, pause.

Works in Chrome, Arc, Brave and Edge.
