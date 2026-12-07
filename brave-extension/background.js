// Passes the YouTube Music tab's song to Island and Island's buttons back to the tab, through
// Island's small helper program (Brave starts it; see the README). Nothing goes over the network.
const HOST = 'local.island.ytmusic';
let port = null;
let tab = null;            // the YouTube Music tab Island follows (the one playing, else the last one)
let retryAt = 0;          // after a failed start (Island not installed), wait before trying again

function connect() {
  port = chrome.runtime.connectNative(HOST);
  port.onMessage.addListener((msg) => {
    if (tab === null) return;
    if (msg.cmd === 'focus') {
      chrome.tabs.update(tab, { active: true });
      chrome.tabs.get(tab, (t) => { if (t) chrome.windows.update(t.windowId, { focused: true }); });
    } else {
      chrome.tabs.sendMessage(tab, msg).catch(() => {});
    }
  });
  port.onDisconnect.addListener(() => {
    // Reading lastError marks it handled; without Island's helper, try again only every 10 s.
    if (chrome.runtime.lastError) retryAt = Date.now() + 10000;
    port = null;
  });
}

function send(msg) {
  if (!port) {
    if (Date.now() < retryAt) return;
    connect();
  }
  try { port.postMessage(msg); } catch (e) { port = null; }
}

chrome.runtime.onMessage.addListener((msg, sender) => {
  // The bars' readings: only from the tab Island follows.
  if (msg.type === 'levels') { if (sender.tab && sender.tab.id === tab) send(msg); return; }
  if (msg.type !== 'state' || !sender.tab) return;
  const id = sender.tab.id;
  // Follow the playing tab; a paused tab only counts if it's the one already followed (or none is).
  if (msg.state !== 'playing' && msg.state !== 'loading' && tab !== null && tab !== id) return;
  tab = id;
  send(msg);
});

function forget(id) {
  if (id === tab) { tab = null; send({ type: 'state', state: 'stopped' }); }
}
chrome.tabs.onRemoved.addListener(forget);
// The followed tab went to another site: its song is gone from the island at once.
chrome.tabs.onUpdated.addListener((id, change) => {
  if (change.url && !change.url.startsWith('https://music.youtube.com/')) forget(id);
});
