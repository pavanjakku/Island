// Runs in YouTube Music tabs. Reads the song from the page's own Now Playing information
// (navigator.mediaSession, what YouTube also gives Control Center) and the <video> element,
// and carries out Island's buttons with YouTube Music's own buttons. Reads nothing else.
(() => {
  const report = () => {
    const v = document.querySelector('video');
    const m = navigator.mediaSession && navigator.mediaSession.metadata;
    const art = m && m.artwork && m.artwork.length ? m.artwork[m.artwork.length - 1].src : '';
    const state = (!v || !m || !m.title) ? 'stopped' : (v.paused ? 'paused' : 'playing');
    try {
      chrome.runtime.sendMessage({
        type: 'state', state,
        title: m ? (m.title || '') : '', artist: m ? (m.artist || '') : '', album: m ? (m.album || '') : '',
        artwork: art, position: v ? v.currentTime : 0,
        duration: v && isFinite(v.duration) ? v.duration : 0
      });
    } catch (e) { /* extension reloaded: this old copy stops */ clearInterval(timer); }
  };
  for (const e of ['play', 'pause', 'playing', 'ended', 'seeked', 'loadedmetadata'])
    document.addEventListener(e, report, true);
  const timer = setInterval(report, 1000);

  const click = (sel) => { const b = document.querySelector(sel); if (b) b.click(); return !!b; };
  chrome.runtime.onMessage.addListener((msg) => {
    const v = document.querySelector('video');
    switch (msg.cmd) {
      case 'playpause': if (!click('#play-pause-button') && v) { v.paused ? v.play() : v.pause(); } break;
      case 'play': if (v && v.paused && !click('#play-pause-button')) v.play(); break;
      case 'pause': if (v && !v.paused && !click('#play-pause-button')) v.pause(); break;
      case 'next': click('.next-button'); break;
      case 'previous': click('.previous-button'); break;
      case 'seek': if (v && isFinite(msg.value)) v.currentTime = Math.max(0, msg.value); break;
      case 'shuffle': click('.shuffle'); break;
    }
    setTimeout(report, 150);
  });
})();
