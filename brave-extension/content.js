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

  // Island's music bars from this tab alone, so another Brave tab's sound doesn't move them. The
  // player's sound passes through Brave's own audio engine on its way out (unchanged: no effects,
  // its volume still applies), where an analyser reads each band's loudness, the same five bands
  // Island measures. Island falls back to listening to all of Brave if these readings stop.
  // Joined only when a song starts (never midway through one) and only once you've clicked in the
  // page: Brave's audio engine stays silent until then, and the music would be too.
  const EDGES = [40, 160, 500, 1500, 4500, 12000];
  let ctx = null, analyser = null, meter = null, batch = [];
  const hooked = new WeakSet();
  const freq = new Float32Array(512), wave = new Float32Array(1024);

  const join = (v) => {
    if (hooked.has(v)) return true;
    if (!navigator.userActivation || !navigator.userActivation.hasBeenActive) return false;
    try {
      if (!ctx) {
        ctx = new AudioContext();
        // If Brave ever pauses the engine (it shouldn't), start it again at once: the music goes through it.
        ctx.onstatechange = () => { if (ctx.state !== 'running' && ctx.state !== 'closed') ctx.resume().catch(() => {}); };
        analyser = ctx.createAnalyser();
        analyser.fftSize = 1024;
        analyser.smoothingTimeConstant = 0;
      }
      if (ctx.state !== 'running') { ctx.resume().catch(() => {}); return false; }
      const src = ctx.createMediaElementSource(v);
      hooked.add(v);
      src.connect(ctx.destination);
      src.connect(analyser);
      return true;
    } catch (e) { return false; }      // e.g. already joined by an older copy of this script: Island listens to Brave
  };

  const measure = () => {
    analyser.getFloatFrequencyData(freq);
    analyser.getFloatTimeDomainData(wave);
    let sq = 0;
    for (let i = 0; i < wave.length; i++) sq += wave[i] * wave[i];
    const row = [Math.sqrt(sq / wave.length) < 0.003 ? 1 : 0];
    const binHz = ctx.sampleRate / 1024;
    for (let b = 0; b < 5; b++) {
      const lo = Math.max(1, Math.floor(EDGES[b] / binHz));
      const hi = Math.min(511, Math.max(lo + 1, Math.floor(EDGES[b + 1] / binHz)));
      let sum = 0;
      for (let i = lo; i < hi; i++) if (isFinite(freq[i])) sum += Math.pow(10, freq[i] / 10);
      row.push(Math.round(20 * Math.log10(Math.sqrt(sum / (hi - lo)) + 1e-9) * 10) / 10);
    }
    batch.push(row);
    if (batch.length >= 3) {          // ~30 messages a second, ~90 readings (like Island's own)
      try { chrome.runtime.sendMessage({ type: 'levels', r: batch }); } catch (e) { stopMeter(); }
      batch = [];
    }
  };
  const stopMeter = () => { if (meter) { clearInterval(meter); meter = null; } batch = []; };
  document.addEventListener('play', (e) => {
    if (e.target instanceof HTMLMediaElement) join(e.target);
  }, true);
  document.addEventListener('pause', stopMeter, true);
  document.addEventListener('ended', stopMeter, true);
  document.addEventListener('playing', (e) => {
    const v = e.target;
    if (v instanceof HTMLMediaElement && hooked.has(v) && !meter) meter = setInterval(measure, 11);
  }, true);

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
