# Island

A Dynamic Island for the MacBook notch, modelled on Apple's own Mac Dynamic Island (MacBook Pro with M5 Pro/Max, October 2026): the home for search, Siri, music and live activities. Built only with Apple's frameworks (SwiftUI + AppKit + Core Animation). It doesn't repeat what's in the menu bar (NetSpeed, Mac Health).

## How it behaves

| State | When | What you see |
|---|---|---|
| **Idle** | nothing going on | just the black notch; it lifts slightly when the pointer rests on it for 1 s |
| **Compact** | music playing | wings beside the notch: artwork + iPhone-style waveform that moves with the music (bass in the middle bars), tinted with the album colour. Rest the pointer on it (1 s, so passing over it does nothing; change with `defaults write local.island.notch hoverDelay -float 1.2`) to peek: the island widens to show the song title (left) and artist (right); long titles and every artist name scroll right-to-left in a continuous loop |
| **Download** | a file downloading in Brave/Chrome/Safari/Firefox (in ~/Downloads) | closed island: blue progress ring + %; open island: a row with name and progress bar; "Downloaded ✓" when done |
| **Your activity** | `island show "Title" 45` from Terminal or a Shortcut | closed island: ring + %; open island: a row with progress; `island done "…"` shows ✓ and removes it |
| **Notice** | charger in/out · fully charged · low battery 20/10/5% · Low Power Mode on/off · Bluetooth headphones connected (with battery) | shown in the closed island for a few seconds, iPhone-style: icon + label left of the camera, % right of it |
| **Expanded** | **click** the island | 🔍 search · Siri · music: artwork, title and live waveform on top, progress below, then shuffle · ⏮ ⏯ ⏭ · output device (AirPods, speakers… click to switch). Closes when the pointer leaves |
| **Search** | **⌥Space** anywhere, or 🔍 | apps, files/folders (Spotlight), quick maths (Return copies the answer), web. ↑↓ choose, Return opens, Esc closes |

Right-click the island: **Search…**, **Show Music**, **Turn Off Dynamic Island**.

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
- **System Audio Recording Only**: so the bars follow the music. Island taps only Spotify/Music's audio, measures 6 frequency bands ~30×/s and discards the sound — nothing is recorded or saved. Without it the bars loop an idle animation.

Ad-hoc signed builds: every rebuild changes the signature, so macOS silently stops honouring earlier permissions. After a rebuild run `tccutil reset AudioCapture local.island.notch` and allow again when a song plays.

## Notes

- Music: Spotify and Apple Music only (recent macOS blocks reading browser/YouTube playback). Updates come from the players' own announcements, not constant polling.
- CPU: about 1.5% idle, ~3% while music plays with live bars (audio analysed with Accelerate's FFT; bars are Core Animation layers).
- Only on a screen with a notch; hides on displays without one, while the screen saver runs, or when the Mac is locked.
- Drawn at the highest window level because macOS 27 tints anything lower. The window is click-through except where the island is.
- With a very full menu bar, macOS may place status icons right beside the notch; the compact wings (~54 pt) can cover part of one while an activity shows. macOS doesn't reveal status-icon positions without Accessibility permission.

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
./test.sh <state>   # expand, collapse, search, query:<text>, close, status, stall, lowpower,
                    # download, downloadunknown, nodownload,
                    # charging, unplug, low, full, headphones, reset
```

Installed copy: `~/Library/Application Support/Island.noindex/Island.app` (`.noindex` keeps it out of Spotlight, like a system component)
Service: `~/Library/LaunchAgents/local.island.notch.plist`

## Signing

Built with the self-signed **Claude Projects Code Signing** certificate (login keychain), so the app's identity stays the same across rebuilds and macOS keeps its permissions. Without the certificate, `build.sh` falls back to ad-hoc signing.
