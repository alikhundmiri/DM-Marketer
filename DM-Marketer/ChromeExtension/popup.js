chrome.runtime.sendMessage({ type: 'status' }, (s) => {
  const dot = document.getElementById('dot');
  const state = document.getElementById('state');
  const cards = document.getElementById('cards');
  const action = document.getElementById('action');
  if (!s || s.offline) {
    dot.className = 'dot bad';
    state.textContent = "SlydeBack for Mac isn't running.";
    const open = document.createElement('a');
    open.className = 'button';
    open.href = '#';
    open.textContent = 'Open SlydeBack';
    open.addEventListener('click', (e) => { e.preventDefault(); chrome.tabs.create({ url: 'slydeback://open' }); });
    action.appendChild(open);
    return;
  }
  if (!s.available) {
    dot.className = 'dot bad';
    state.textContent = 'Apple Intelligence is off on this Mac.';
    return;
  }
  dot.className = 'dot ok';
  state.textContent = 'Connected to SlydeBack on this Mac';
  const names = (s.cards || []).map((c) => c.name);
  cards.textContent = names.length ? `Cards: ${names.join(', ')}` : 'No cards yet. Add one in SlydeBack for Mac.';
});
