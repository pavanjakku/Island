// Runs in YouTube Music tabs. Reads the song from the page's own Now Playing information
// (navigator.mediaSession, what YouTube also gives Control Center) and the <video> element,
// and carries out Island's buttons with YouTube Music's own buttons. Reads nothing else.
(() => {
  const report = () => {
    const v = document.querySelector('video');
    const m = navigator.mediaSession && navigator.mediaSession.metadata;
    const art = m && m.artwork && m.artwork.length ? m.artwork[m.artwork.length - 1].src : '';
    // Not paused but still waiting for the song's data (a slow connection, a seek): "loading", so
    // Island holds the progress and rests the bars instead of running them over silence.
    const loading = v && !v.paused && (v.readyState < 3 || v.seeking);
    const state = (!v || !m || !m.title) ? 'stopped' : (v.paused ? 'paused' : loading ? 'loading' : 'playing');
    try {
      chrome.runtime.sendMessage({
        type: 'state', state,
        title: m ? (m.title || '') : '', artist: m ? (m.artist || '') : '', album: m ? (m.album || '') : '',
        artwork: art, position: v ? v.currentTime : 0,
        duration: v && isFinite(v.duration) ? v.duration : 0
      });
    } catch (e) { /* extension reloaded: this old copy stops */ clearInterval(timer); }
  };
  for (const e of ['play', 'pause', 'playing', 'ended', 'seeked', 'loadedmetadata', 'waiting', 'stalled', 'canplay'])
    document.addEventListener(e, report, true);
  const timer = setInterval(report, 1000);

  // Island's music bars from this tab alone, so another Brave tab's sound doesn't move them. The bars
  // read a COPY of the player's sound (captureStream): the music itself plays exactly as YouTube
  // Music plays it and never passes through anything of Island's. (1.2 routed the music through
  // Brave's audio engine to measure it; when Brave blocked that route the song played in silence.)
  // An analyser reads each band's loudness: the six ranges macOS's Now Playing bars use, as Island
  // measures them (2048 samples, each range's magnitudes added up). If the copy stays
  // silent while the song plays (the browser can withhold it), the readings stop and Island listens
  // to all of Brave instead. Started only once you've clicked in the page (Brave needs that first).
  const EDGES = [16, 63, 170, 530, 1600, 4800, 10000];
  let ctx = null, analyser = null, meter = null, batch = [];
  let stream = null, streamOf = null, source = null;
  let quiet = 0, gaveUp = false;           // readings of silence in a row while the song is audible
  const freq = new Float32Array(1024), wave = new Float32Array(2048);

  const connect = () => {
    const tracks = stream ? stream.getAudioTracks() : [];
    if (!tracks.length) return false;
    try {
      if (source) source.disconnect();
      source = ctx.createMediaStreamSource(new MediaStream(tracks));
      source.connect(analyser);            // the analyser only: nothing goes to the speakers from here
      return true;
    } catch (e) { return false; }
  };

  const join = (v, fresh = false) => {
    if (gaveUp) return false;
    if (!navigator.userActivation || !navigator.userActivation.hasBeenActive) return false;
    try {
      if (!ctx) {
        ctx = new AudioContext();
        analyser = ctx.createAnalyser();
        analyser.fftSize = 2048;
        analyser.smoothingTimeConstant = 0;
      }
      if (ctx.state !== 'running') ctx.resume().catch(() => {});
      // A copy; the video plays on unchanged. Taken again when its sound has ended: after a song
      // change the old copy can stay silent while the new song plays.
      const live = stream && stream.getAudioTracks().some(t => t.readyState === 'live');
      if (streamOf !== v || !live || fresh) {
        const old = stream;
        stream = v.captureStream();
        streamOf = v;
        if (old && old !== stream) {        // the old copy stops (the song itself plays on), but never
          old.removeEventListener('addtrack', connect);   // a track the new copy still uses
          const keep = new Set(stream.getTracks());
          old.getTracks().forEach(t => { if (!keep.has(t)) t.stop(); });
        }
        stream.addEventListener('addtrack', connect);   // a new song brings a new track
      }
      return connect();
    } catch (e) { return false; }            // no copy for this video: Island listens to Brave
  };

  const measure = () => {
    const v = streamOf;
    analyser.getFloatFrequencyData(freq);
    analyser.getFloatTimeDomainData(wave);
    let sq = 0;
    for (let i = 0; i < wave.length; i++) sq += wave[i] * wave[i];
    const rms = Math.sqrt(sq / wave.length);
    // A copy that stays at exact silence for 4 s while the song really plays (not paused, not
    // loading, not muted) isn't the song's sound: stop, so Island listens to Brave itself.
    const audible = v && !v.paused && v.readyState >= 3 && !v.muted && v.volume > 0;
    quiet = audible && rms < 1e-6 ? quiet + 1 : 0;
    // Silent copy while the song plays: take a fresh copy after ~0.5 s and again after ~2 s, so the
    // bars start with the song instead of resting until Island gives up on the tab.
    if (quiet === 45 || quiet === 180) join(v, true);
    if (quiet > 360) { gaveUp = true; stopMeter(); return; }
    const row = [rms < 0.003 ? 1 : 0];
    const binHz = ctx.sampleRate / 2048;
    for (let b = 0; b < 6; b++) {
      const lo = Math.max(1, Math.round(EDGES[b] / binHz));
      const hi = Math.min(1024, Math.max(lo + 1, Math.round(EDGES[b + 1] / binHz)));
      let sum = 0;
      for (let i = lo; i < hi; i++) if (isFinite(freq[i])) sum += Math.pow(10, freq[i] / 20);   // magnitudes
      row.push(Math.round(20 * Math.log10(sum + 1e-12) * 10) / 10);
    }
    batch.push(row);
    if (batch.length >= 3) {          // ~30 messages a second, ~90 readings (like Island's own)
      try { chrome.runtime.sendMessage({ type: 'levels', r: batch }); } catch (e) { stopMeter(); }
      batch = [];
    }
  };
  const stopMeter = () => { if (meter) { clearInterval(meter); meter = null; } batch = []; quiet = 0; };
  // Only the player being measured stops it (an old player pausing after a new one started doesn't).
  const stopIfMeasured = (e) => { if (!streamOf || e.target === streamOf) stopMeter(); };
  document.addEventListener('pause', stopIfMeasured, true);
  document.addEventListener('ended', stopIfMeasured, true);
  document.addEventListener('loadedmetadata', () => { gaveUp = false; }, true);   // a new song: try the copy again
  document.addEventListener('playing', (e) => {
    const v = e.target;
    if (!(v instanceof HTMLMediaElement)) return;
    if (!meter) { if (join(v)) meter = setInterval(measure, 11); }
    // Already measuring: follow another player that started, or take a new copy if this one's ended.
    else if (v !== streamOf || !(stream && stream.getAudioTracks().some(t => t.readyState === 'live'))) join(v);
  }, true);

  // YouTube Music's buttons: its newer player first, then the older one's names.
  const BUTTONS = {
    playpause: ['.ytmusicPlayerControlsPlayPauseButton button', '#play-pause-button'],
    next: ['.ytmusicPlayerControlsNextButton button', '.next-button'],
    previous: ['.ytmusicPlayerControlsPreviousButton button', '.previous-button'],
  };
  const click = (name) => {
    for (const sel of BUTTONS[name]) { const b = document.querySelector(sel); if (b) { b.click(); return true; } }
    return false;
  };
  chrome.runtime.onMessage.addListener((msg) => {
    const v = document.querySelector('video');
    switch (msg.cmd) {
      case 'playpause': if (!click('playpause') && v) { v.paused ? v.play() : v.pause(); } break;
      case 'play': if (v && v.paused && !click('playpause')) v.play(); break;
      case 'pause': if (v && !v.paused && !click('playpause')) v.pause(); break;
      case 'next': click('next'); break;
      case 'previous': click('previous'); break;
      case 'seek': if (v && isFinite(msg.value)) v.currentTime = Math.max(0, msg.value); break;
    }
    setTimeout(report, 150);
  });
})();
