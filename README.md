# Island

A Dynamic Island for the MacBook notch, modelled on Apple's own Mac Dynamic Island (MacBook Pro with M5 Pro/Max, October 2026): the home for search, Siri, music and live activities. Built only with Apple's frameworks (SwiftUI + AppKit + Core Animation). It doesn't repeat what's in the menu bar (NetSpeed, Mac Health).

## How it behaves

| State | When | What you see |
|---|---|---|
| **Idle** | nothing going on | just the black notch; it lifts slightly when the pointer rests on it for 1 s |
| **Compact** | music playing | wings beside the notch: artwork + a live waveform styled like Apple's own Now Playing bars (5 thin light-grey bars, bass on the left, treble on the right) that moves with the music. Rest the pointer on it (1 s, so passing over it does nothing; change with `defaults write local.island.notch hoverDelay -float 1.2`) to peek: the island widens to show the song title (left) and artist (right); long titles and every artist name scroll right-to-left in a continuous loop |
| **Download** | a file downloading in Brave/Chrome/Safari/Firefox (in ~/Downloads) | closed island: blue progress ring + %; open island: a row with name and progress bar; "Downloaded ✓" when done |
| **Your activity** | `island show "Title" 45` from Terminal or a Shortcut | closed island: ring + %; open island: a row with progress; `island done "…"` shows ✓ and removes it |
| **Notice** | charger in/out · fully charged · low battery 20/10/5% · Low Power Mode on/off · Bluetooth headphones connected (with battery) · music paused because headphones disconnected | shown in the closed island for a few seconds, iPhone-style: icon + label left of the camera, % right of it |
| **Expanded** | **click** the island | 🔍 search · Siri · music: artwork, title and live waveform on top, progress below, then shuffle · ⏮ ⏯ ⏭ · output device (AirPods, speakers… click to switch). Closes when the pointer leaves |
| **Search** | **⌥Space** anywhere, or 🔍 | apps, files/folders (Spotlight), quick maths (Return copies the answer), web. ↑↓ choose, Return opens, Esc closes |

Right-click the island: **Search…**, **Show Music**, **Live Music Bars (listens to audio)**, **Pause When Headphones Disconnect**, **Turn Off Dynamic Island**. Turning Live Music Bars off stops all audio listening (bars loop an idle animation instead).

**Auto-pause (on by default):** when Bluetooth headphones disconnect while Spotify/Apple Music plays (e.g. AirPods move to the iPhone) and macOS falls back to the speakers, the music pauses, like iPhone. Switching output yourself (Control Centre, Sound settings or the island’s output button) doesn’t pause — it only pauses when the headphones are no longer connected to the Mac.

## What Apple's version does that this can't

- **Answer phone calls** and **accept incoming AirDrop requests**: macOS keeps these private to Apple's apps.
- **Other apps' Live Activities**: there's no public way for an app like this to receive them.
- **Siri inside the island**: the Siri button opens Siri instead.

## Your own Live Activities

Any script or Shortcut can put an activity on the island with the `island` command
(installed at `~/Library/Application Support/Island.noindex/island`):

```bash
island show "Exporting video" 45                     # title + progress 0-100
island show "Backup running" "" externaldrive "Disk 2"  # no %, SF Symbol, short detail
island done "Export finished"                        # ✓ alert, then removed
island clear                                         # remove it
```

In Shortcuts: add **Run Shell Script** with `"$HOME/Library/Application Support/Island.noindex/island" show "My task" 50`.
Activities not updated for 10 minutes disappear on their own. Priority beside the notch: your activity › download › music.

## Permissions (asked once)

- **Automation → Spotify / Music**: to read the song and use the buttons
- **System Audio Recording Only**: so the bars follow the music. Island taps only Spotify/Music's audio (Core Audio process tap, timed from the built-in speakers, nothing played), measures 5 frequency bands ~45×/s and throws the sound away — nothing is recorded or saved. No screen capture. Without it, or with **Live Music Bars** off, the bars loop an idle animation. (macOS shows its purple recording dot while music plays.)
- **Downloads folder**: to show download progress

Thanks to the fixed signing certificate, permissions survive rebuilds. If a permission ever gets stuck (e.g. after moving the app), run `tccutil reset AudioCapture local.island.notch` and allow again when a song plays.

## Notes

- Music: Spotify and Apple Music only (recent macOS blocks reading browser/YouTube playback). Updates come from the players' own announcements, not constant polling.
- CPU: about 1.5% idle, ~3.5% while music plays with live bars (audio analysed with Accelerate's FFT; bars are Core Animation layers). ~100 MB memory.
- **AirPods automatic switching:** while the live bars listen, macOS treats the AirPods as busy, so they won't switch to the iPhone automatically during Mac music — tap **Move to iPhone** on the iPhone (or turn **Live Music Bars** off in the right-click menu). ScreenCaptureKit avoided this but was removed because it keeps a screen capture running.
- Bars: decibel scale in a moving 24 dB window per band plus a beat kick; every set of bars on screen is driven, so quick hovers/open-close can't freeze them. The audio listener reconnects itself after 6 s of silence while music plays (Spotify restart, sleep/wake).
- Downloads idle for 30 s (paused Safari downloads, a crashed browser's leftovers) are hidden.
- Only on a screen with a notch; hides on displays without one, while the screen saver runs, or when the Mac is locked.
- Drawn at the highest window level because macOS 27 tints anything lower. The window is click-through except where the island is.
- With a very full menu bar, macOS may place status icons right beside the notch; the compact wings (~54 pt) can cover part of one while an activity shows. macOS doesn't reveal status-icon positions without Accessibility permission.

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
./test.sh <state>   # expand, collapse, search, query:<text>, close, status, stall, lowpower, headphonesgone, play, liveoff, liveon,
                    # download, downloadunknown, nodownload,
                    # charging, unplug, low, full, headphones, reset
```

Installed copy: `~/Library/Application Support/Island.noindex/Island.app` (`.noindex` keeps it out of Spotlight, like a system component)
Service: `~/Library/LaunchAgents/local.island.notch.plist`

## Final test (2026-11-28)

All passed on a 14" MacBook Pro (M4), macOS 27.2: live bars follow Spotify; 1 s hover delay then title/artist peek with right-to-left scrolling; bars keep moving after rapid open/close and hover (stress test); listener self-repairs within ~14 s when pointed at a silent source; downloads (%, size-only, finished, stalled file ignored); `island` show/done/clear and priority over downloads and music; open island with activity rows, search, Siri, player; all alerts; search (apps, web); reopening no longer snaps shut; permissions kept across rebuilds.

## Signing

Built with the self-signed **Claude Projects Code Signing** certificate (login keychain), so the app's identity stays the same across rebuilds and macOS keeps its permissions. Without the certificate, `build.sh` falls back to ad-hoc signing.
