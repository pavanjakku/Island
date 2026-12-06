// Runs inside the YouTube Music page itself (not the extension's separate copy of the page), so it
// can keep the page's own "last active" time fresh.
(() => {
  // YouTube Music stops after a long time without a click or key ("Continue watching?" / "Are you
  // still there?") and waits for an answer. Music is meant to be left playing: the page's own
  // "last active" time is kept fresh, and if the question shows anyway it is answered Yes.
  const fresh = () => { try { window._lact = Date.now(); } catch (e) {} };
  setInterval(fresh, 60000);
  setInterval(() => {
    for (const d of document.querySelectorAll('ytmusic-you-there-renderer, yt-confirm-dialog-renderer')) {
      if (!(d.offsetWidth || d.offsetHeight)) continue;                        // not showing
      if (d.tagName === 'YT-CONFIRM-DIALOG-RENDERER' &&
          !/continue watching|still (there|watching)/i.test(d.innerText || '')) continue;   // another question
      // Yes first: one combined search would give whichever button comes first (Cancel can).
      const b = ['#confirm-button button', '#confirm-button', '#button button', 'button']
        .map(q => d.querySelector(q)).find(Boolean);
      if (b) { b.click(); fresh(); }
    }
  }, 2000);
})();
