// SlydeBack for X: runs on x.com.
//
// When you type in a reply box and pause, it reads the post you're replying to and your draft,
// asks SlydeBack for Mac (Apple Intelligence, on this Mac) to finish the reply, and shows the
// suggestion in a small panel under the reply box. Tab puts it in the box, Esc hides it,
// Option-Space asks without waiting.
//
// The panel is a fixed overlay in its own shadow root, positioned under X's reply box. Nothing
// is inserted into X's own DOM, so X re-rendering can't break or duplicate it.

(() => {
  if (window.__slydeback) return;
  window.__slydeback = true;

  const PAUSE_MS = 1500;   // how long a typing pause before asking
  const MIN_CHARS = 8;     // don't ask about "ok"
  const POST_LIMIT = 3000;

  /** The reply box we're helping with, and everything about the current suggestion. */
  const s = {
    editor: null,
    timer: null,
    port: null,
    view: 'hidden',   // hidden | ready | writing | done | offline | unavailable | nocards | error
    text: '',
    error: '',
    askedFor: '',     // the draft the current suggestion is for
    takes: [],        // the user's takes SlydeBack for Mac is building this reply from
    lastSaved: '',    // the last posted reply sent to the Mac as a take
    dismissedFor: null,
    ignoreInputUntil: 0,
  };
  const prefs = { cardID: null, level: null };
  let status = null;
  let statusAt = 0;

  chrome.storage?.local.get(['cardID', 'level'], (v) => Object.assign(prefs, v || {}));

  // ---------- Finding the reply box ----------

  function editorFrom(node) {
    if (!(node instanceof Element)) return null;
    const ed = node.closest('[contenteditable="true"]');
    if (!ed) return null;
    if (ed.matches('[data-testid^="tweetTextarea_"]') || ed.closest('[data-testid^="tweetTextarea_"]')) return ed;
    return null;
  }

  document.addEventListener('focusin', (e) => {
    const editor = editorFrom(e.target);
    if (editor && editor !== s.editor) attach(editor);
  }, true);

  document.addEventListener('input', (e) => {
    if (s.editor && s.editor.contains(e.target)) onDraftChanged();
  }, true);

  document.addEventListener('keydown', (e) => {
    if (!s.editor || !s.editor.contains(e.target)) return;
    if (e.key === 'Tab' && !e.shiftKey && s.view === 'done') {
      e.preventDefault(); e.stopPropagation();
      accept();
    } else if (e.key === 'Escape' && s.view !== 'hidden') {
      e.preventDefault(); e.stopPropagation();
      dismiss();
    } else if (e.code === 'Space' && e.altKey) {
      e.preventDefault(); e.stopPropagation();
      ask(true);
    }
  }, true);

  function attach(editor) {
    cancel();
    s.editor = editor;
    s.view = 'ready';
    s.dismissedFor = null;
    render();
    getStatus(true).then((st) => {
      if (s.editor !== editor || s.view !== 'ready') return;
      if (st.offline) s.view = 'offline';
      else if (st.ok && !st.available) s.view = 'unavailable';
      else if (st.ok && !st.cards?.length) s.view = 'nocards';
      render();
    });
  }

  // ---------- Posted replies become takes ----------
  // When you post a reply, its text is sent to SlydeBack for Mac (on this Mac only), which keeps
  // it as one of your takes if "Save the replies I post on X" is on there.

  function savePosted() {
    if (!s.editor) return;
    const text = draftText();
    if (text.length < 15 || text === s.lastSaved) return;
    s.lastSaved = text;
    try { chrome.runtime.sendMessage({ type: 'saveTake', text, post: targetPost(s.editor) }); } catch { /* extension reloaded */ }
  }

  document.addEventListener('click', (e) => {
    if (e.target instanceof Element && e.target.closest('[data-testid="tweetButtonInline"], [data-testid="tweetButton"]')) savePosted();
  }, true);

  document.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && (e.metaKey || e.ctrlKey) && s.editor && s.editor.contains(e.target)) savePosted();
  }, true);

  // Clicking somewhere else on the page puts the "ready" strip away.
  document.addEventListener('focusout', (e) => {
    if (!s.editor || !s.editor.contains(e.target)) return;
    setTimeout(() => {
      if (s.view === 'ready' && !s.editor.contains(document.activeElement)) { s.view = 'hidden'; render(); }
    }, 150);
  }, true);

  function draftText() {
    return (s.editor?.innerText || '').replace(/ /g, ' ').trim();
  }

  // ---------- Reading the post being replied to ----------

  function targetPost(editor) {
    const scope = editor.closest('[role="dialog"]') || document;
    const before = (el) => el.compareDocumentPosition(editor) & Node.DOCUMENT_POSITION_FOLLOWING;
    const texts = [...scope.querySelectorAll('[data-testid="tweetText"]')].filter(before);
    const last = texts[texts.length - 1];
    if (!last) return '';
    const article = last.closest('article');
    // A quoted post sits inside the same article: keep both, in order.
    const parts = article ? [...article.querySelectorAll('[data-testid="tweetText"]')] : [last];
    const body = parts.map((n) => n.innerText.trim()).filter(Boolean).join('\n\nQuoting: ');
    const names = [...scope.querySelectorAll('[data-testid="User-Name"]')].filter(before);
    const nameLines = (names[names.length - 1]?.innerText || '').split('\n').map((x) => x.trim()).filter(Boolean);
    const handle = nameLines.find((x) => x.startsWith('@')) || '';
    const who = nameLines[0] && handle ? `${handle} (${nameLines[0]})` : (handle || nameLines[0] || 'Them');
    return `${who}: ${body}`.slice(0, POST_LIMIT);
  }

  // ---------- Asking SlydeBack for Mac ----------

  function onDraftChanged() {
    if (Date.now() < s.ignoreInputUntil) return;
    cancelRequest();
    clearTimeout(s.timer);
    const draft = draftText();
    if (s.view !== 'offline' && s.view !== 'unavailable' && s.view !== 'nocards') { s.view = 'ready'; render(); }
    if (draft.length < MIN_CHARS || draft === s.dismissedFor) return;
    s.timer = setTimeout(() => ask(false), PAUSE_MS);
  }

  function getStatus(force) {
    if (!force && status && Date.now() - statusAt < 30000) return Promise.resolve(status);
    return new Promise((resolve) => {
      chrome.runtime.sendMessage({ type: 'status' }, (res) => {
        status = res || { offline: true };
        statusAt = Date.now();
        resolve(status);
      });
    });
  }

  async function ask(now, shortenText) {
    if (!s.editor) return;
    clearTimeout(s.timer);
    const draft = draftText();
    if (!now && draft.length < MIN_CHARS) return;

    const st = await getStatus(s.view === 'offline');
    if (st.offline) { s.view = 'offline'; render(); return; }
    if (!st.ok) { s.view = 'error'; s.error = st.problem || 'SlydeBack for Mac did not answer.'; render(); return; }
    if (!st.available) { s.view = 'unavailable'; s.error = st.problem ? `Apple Intelligence isn't ready on this Mac (${st.problem}).` : ''; render(); return; }
    if (!st.cards?.length) { s.view = 'nocards'; render(); return; }

    cancelRequest();
    s.view = 'writing';
    s.text = '';
    s.takes = [];
    s.askedFor = draft;
    s.dismissedFor = null;
    render();

    const port = chrome.runtime.connect({ name: 'slydeback-reply' });
    s.port = port;
    port.onMessage.addListener((m) => {
      if (s.port !== port) return;
      if (m.type === 'takes') { s.takes = m.takes || []; render(); }
      else if (m.type === 'partial') { s.text = m.text; render(); }
      else if (m.type === 'done') { s.text = m.text; s.view = 'done'; s.port = null; port.disconnect(); render(); }
      else if (m.type === 'error') {
        s.port = null;
        s.view = m.offline ? 'offline' : 'error';
        s.error = m.message || 'Something went wrong.';
        if (m.offline) status = null;
        render();
      }
    });
    port.postMessage({
      type: 'reply',
      payload: {
        post: targetPost(s.editor),
        draft,
        cardID: currentCardID(),
        level: currentLevel(),
        shorten: shortenText || '',
      },
    });
  }

  function cancelRequest() {
    if (s.port) { try { s.port.disconnect(); } catch { /* gone */ } s.port = null; }
  }

  function cancel() {
    clearTimeout(s.timer);
    cancelRequest();
  }

  function dismiss() {
    cancel();
    s.dismissedFor = draftText();
    s.view = 'hidden';
    render();
  }

  function currentCardID() {
    const ids = (status?.cards || []).map((c) => c.id);
    return ids.includes(prefs.cardID) ? prefs.cardID : (status?.cardID || ids[0] || '');
  }
  function currentLevel() { return prefs.level || 'mention'; }

  function setPref(key, value) {
    prefs[key] = value;
    chrome.storage?.local.set({ [key]: value });
    if (s.view === 'done' || s.view === 'writing') ask(true);
    else render();
  }

  // ---------- Putting the reply in X's box ----------

  function accept() {
    const text = s.text;
    if (!s.editor || !text) return;
    s.ignoreInputUntil = Date.now() + 800;
    replaceEditorText(s.editor, text);
    s.dismissedFor = text;
    s.view = 'hidden';
    render();
  }

  function replaceEditorText(editor, text) {
    editor.focus();
    const selection = window.getSelection();
    const range = document.createRange();
    range.selectNodeContents(editor);
    selection.removeAllRanges();
    selection.addRange(range);
    // X's editor follows the browser's own editing commands, the same way it handles typing.
    const inserted = document.execCommand('insertText', false, text);
    if (!inserted || editor.innerText.replace(/\s+/g, ' ').trim() !== text.replace(/\s+/g, ' ').trim()) {
      // Fallback: hand it over as a paste, which X's editor also understands.
      selection.removeAllRanges();
      const again = document.createRange();
      again.selectNodeContents(editor);
      selection.addRange(again);
      const data = new DataTransfer();
      data.setData('text/plain', text);
      editor.dispatchEvent(new ClipboardEvent('paste', { clipboardData: data, bubbles: true, cancelable: true }));
    }
  }

  function openMacApp() {
    const a = document.createElement('a');
    a.href = 'slydeback://open';
    a.style.display = 'none';
    document.body.appendChild(a);
    a.click();
    a.remove();
    // Ask again once the app is up.
    let tries = 0;
    const poll = setInterval(async () => {
      tries += 1;
      const st = await getStatus(true);
      if (!st.offline || tries > 15) {
        clearInterval(poll);
        if (!st.offline) ask(true);
      }
    }, 2000);
  }

  // ---------- The panel ----------

  let host = null;
  let root = null;
  let raf = 0;

  function ensureHost() {
    if (host) return;
    host = document.createElement('div');
    host.id = 'slydeback-root';
    host.style.cssText = 'position:fixed;z-index:2147483000;top:0;left:0;width:0;height:0;';
    root = host.attachShadow({ mode: 'open' });
    root.addEventListener('mousedown', (e) => e.preventDefault()); // keep focus in X's reply box
    root.addEventListener('click', onPanelClick);
    document.documentElement.appendChild(host);
  }

  function onPanelClick(e) {
    const el = e.target.closest('[data-action]');
    if (!el) return;
    const action = el.dataset.action;
    if (action === 'accept') accept();
    else if (action === 'dismiss') dismiss();
    else if (action === 'shorter') ask(true, s.text);
    else if (action === 'retry') ask(true);
    else if (action === 'open') openMacApp();
    else if (action === 'card') setPref('cardID', el.dataset.id);
    else if (action === 'level') setPref('level', el.dataset.id);
  }

  const esc = (t) => String(t).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

  function isDark() {
    const bg = getComputedStyle(document.body).backgroundColor.match(/\d+/g) || [255, 255, 255];
    const [r, g, b] = bg.map(Number);
    return 0.299 * r + 0.587 * g + 0.114 * b < 128;
  }

  const LEVELS = [['connect', 'Just connect'], ['mention', 'Mention it'], ['pitch', 'Pitch it']];

  function render() {
    ensureHost();
    if (s.view === 'hidden' || !s.editor || !s.editor.isConnected) {
      root.innerHTML = '';
      cancelAnimationFrame(raf);
      return;
    }
    const dark = isDark();
    const c = dark
      ? { bg: '#16181c', border: '#2f3336', text: '#e7e9ea', muted: '#8b98a5', chip: '#2f3336', seg: '#22262b', segOn: '#3a3f45' }
      : { bg: '#ffffff', border: '#cfd9de', text: '#0f1419', muted: '#536471', chip: '#eff3f4', seg: '#eff3f4', segOn: '#ffffff' };

    let body = '';
    if (s.view === 'offline') {
      body = `<div class="row"><span class="dot warn"></span><span class="grow">SlydeBack for Mac isn't running. It does the writing.</span>
        <button class="primary" data-action="open">Open it</button><button class="ghost" data-action="dismiss">Esc</button></div>`;
    } else if (s.view === 'unavailable') {
      body = `<div class="row"><span class="dot warn"></span><span class="grow">${s.error ? esc(s.error) : 'Apple Intelligence is off on this Mac. Turn it on in System Settings.'}</span><button class="ghost" data-action="dismiss">Esc</button></div>`;
    } else if (s.view === 'ready') {
      const typed = draftText().length;
      const hint = typed >= MIN_CHARS
        ? 'Pause for a moment and SlydeBack suggests a reply. Or press ⌥ Space.'
        : 'SlydeBack is ready. Type what you want to say, then pause. Or press ⌥ Space.';
      body = `<div class="row"><span class="dot ok"></span><span class="grow muted small">${hint}</span><button class="ghost" data-action="dismiss">Esc</button></div>`;
    } else if (s.view === 'nocards') {
      body = `<div class="row"><span class="dot warn"></span><span class="grow">Add a card in SlydeBack for Mac first, so it knows about you.</span><button class="primary" data-action="open">Open it</button></div>`;
    } else if (s.view === 'error') {
      body = `<div class="row"><span class="dot warn"></span><span class="grow">${esc(s.error)}</span><button class="primary" data-action="retry">Try again</button><button class="ghost" data-action="dismiss">Esc</button></div>`;
    } else {
      const writing = s.view === 'writing';
      const shown = s.text ? esc(s.text) : '<span class="muted">Finishing your reply on your Mac…</span>';
      const cards = (status?.cards || []).map((k) =>
        `<button class="chip ${k.id === currentCardID() ? 'on' : ''}" data-action="card" data-id="${esc(k.id)}">${esc(k.name)}</button>`).join('');
      const levels = LEVELS.map(([id, name]) =>
        `<button class="seg ${id === currentLevel() ? 'on' : ''}" data-action="level" data-id="${id}">${name}</button>`).join('');
      const count = s.text.length;
      const norm = (t) => t.toLowerCase().replace(/<[^>]*>/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
      const keptMine = !writing && s.text && norm(s.text) === norm(s.askedFor);
      const using = keptMine
        ? `<div class="takes">SlydeBack kept your words: it had nothing of yours to add without copying the post. Add a take on this in SlydeBack for Mac and it'll use it next time.</div>`
        : s.takes.length
        ? `<div class="takes">Using your take: “${esc(s.takes[0].length > 110 ? s.takes[0].slice(0, 110) + '…' : s.takes[0])}”${s.takes.length > 1 ? ` and ${s.takes.length - 1} more` : ''}</div>`
        : '';
      body = `
        <div class="suggestion">${shown}${writing ? '<span class="caret">▍</span>' : ''}</div>${using}
        <div class="row wrap">
          <span class="brand">SlydeBack${writing ? ' is writing' : ` · <span class="${count > 280 ? 'over' : ''}">${count}/280</span>`}</span>
          <span class="grow"></span>${cards}
        </div>
        <div class="row">
          <div class="segs">${levels}</div><span class="grow"></span>
          ${writing ? '' : `<button class="ghost-b" data-action="shorter">Shorter</button>
            <button class="primary" data-action="accept"><b>Tab</b> Use it</button>`}
          <button class="ghost" data-action="dismiss">Esc</button>
        </div>`;
    }

    root.innerHTML = `
      <style>
        :host { all: initial; }
        .panel { position: fixed; box-sizing: border-box; background: ${c.bg}; color: ${c.text}; border: 1px solid ${c.border};
          border-radius: 14px; padding: 12px 14px; display: flex; flex-direction: column; gap: 10px;
          font: 14px/1.4 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; box-shadow: 0 8px 28px rgba(0,0,0,${dark ? 0.6 : 0.18}); }
        .suggestion { font-size: 16px; line-height: 1.45; color: ${c.muted}; font-style: italic; white-space: pre-wrap; }
        .muted { color: ${c.muted}; }
        .takes { font-size: 12px; color: ${c.muted}; border-left: 2px solid #FF2D4B; padding-left: 8px; }
        .caret { color: #FF2D4B; font-style: normal; }
        .row { display: flex; align-items: center; gap: 8px; }
        .wrap { flex-wrap: wrap; }
        .grow { flex-grow: 1; }
        .brand { color: #FF2D4B; font-weight: 700; font-size: 12px; }
        .over { color: #f4212e; }
        .dot { width: 8px; height: 8px; border-radius: 4px; flex-shrink: 0; }
        .dot.warn { background: #f5a623; }
        .dot.ok { background: #1f9d55; }
        .small { font-size: 13px; }
        button { font: inherit; cursor: pointer; }
        .chip { border-radius: 12px; padding: 3px 10px; font-size: 12px; font-weight: 600; border: 1px solid ${c.border}; background: transparent; color: ${c.muted}; }
        .chip.on { background: #FF2D4B; border-color: #FF2D4B; color: #fff; }
        .segs { display: flex; background: ${c.seg}; border-radius: 9px; padding: 3px; }
        .seg { border: 0; border-radius: 7px; padding: 4px 10px; font-size: 12px; font-weight: 600; background: transparent; color: ${c.muted}; }
        .seg.on { background: ${c.segOn}; color: ${c.text}; }
        .primary { background: #FF2D4B; color: #fff; border: 0; border-radius: 12px; padding: 5px 12px; font-size: 12px; font-weight: 700; }
        .ghost-b { background: transparent; color: ${c.text}; border: 1px solid ${c.border}; border-radius: 12px; padding: 4px 10px; font-size: 12px; }
        .ghost { background: transparent; color: ${c.muted}; border: 0; font-size: 12px; }
      </style>
      <div class="panel" role="region" aria-label="SlydeBack suggestion">${body}</div>`;
    place();
  }

  /** Under X's reply toolbar (or the box itself), following it as the page scrolls. */
  function place() {
    cancelAnimationFrame(raf);
    const panel = root?.querySelector('.panel');
    if (!panel || !s.editor) return;
    if (!s.editor.isConnected) { s.view = 'hidden'; render(); return; }
    let anchor = s.editor;
    let node = s.editor;
    for (let i = 0; i < 14 && node; i += 1) {
      node = node.parentElement;
      const bar = node?.querySelector?.('[data-testid="toolBar"]');
      if (bar) { anchor = bar; break; }
    }
    const box = s.editor.getBoundingClientRect();
    const below = anchor.getBoundingClientRect();
    const width = Math.max(340, Math.min(600, below.right - box.left));
    panel.style.left = `${Math.max(8, box.left)}px`;
    panel.style.top = `${below.bottom + 8}px`;
    panel.style.width = `${width}px`;
    raf = requestAnimationFrame(place);
  }
})();
