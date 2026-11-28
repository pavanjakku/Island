# Island

An iPhone-style Dynamic Island for the MacBook notch, built only with Apple's own frameworks (SwiftUI + AppKit). It doesn't repeat what's already in the menu bar (network speed, Mac Health).

## What it does

| State | When | Looks like |
|---|---|---|
| **Idle** | nothing going on | just the black notch |
| **Compact** (wings beside the notch) | timer running · music playing · event starting within 10 min | `⏱ … 4:59`, `🎵 … ▮▮▮`, `📅 … in 8m` |
| **Notice** (drops down for a few seconds) | charger plugged/unplugged · fully charged · low battery (20/10/5%) · Bluetooth headphones connected (with battery) · timer done (with sound) | icon, title, value |
| **Expanded** (hover the notch) | any time | music with artwork, progress and ⏮ ⏯ ⏭ · battery · next event today · timer buttons 1/5/15/25 min |

Priority for the compact view: timer › music › upcoming event.

Right-click the island: **Show Music**, **Show Calendar**, **Turn Off Island**.

## Permissions (asked once)

- **Calendar** — for the next event (optional; turn off with Show Calendar)
- **Automation → Spotify / Music** — asked the first time music is playing, to read the song and use the buttons

Ad-hoc signed builds: macOS may ask again after a rebuild.

## Limits

- Music: Spotify and Apple Music only. Recent macOS blocks other apps from reading browser/YouTube playback.
- Only on a screen with a notch; on an external display without one it hides.
- Sits above the menu bar (otherwise macOS tints it); hides while the screen saver runs or the Mac is locked.

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
./test.sh timer|charging|unplug|low|full|headphones|done   # show a state for testing
```

Installed copy: `~/Library/Application Support/Island/Island.app`
Service: `~/Library/LaunchAgents/local.island.notch.plist`
