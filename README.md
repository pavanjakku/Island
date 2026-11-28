# Island

A Dynamic Island for the MacBook notch, modelled on Apple's own Mac Dynamic Island (MacBook Pro with M5 Pro/Max, October 2026): the home for search, Siri, music and live activities. Built only with Apple's frameworks (SwiftUI + AppKit + Core Animation). It doesn't repeat what's in the menu bar (NetSpeed, Mac Health).

## How it behaves

| State | When | What you see |
|---|---|---|
| **Idle** | nothing going on | just the black notch; it lifts slightly when the pointer is on it |
| **Compact** | a live activity: timer · music playing · event within 10 min | wings beside the notch (`⏱ 4:59`, artwork + iPhone-style waveform tinted with the album colour, `📅 in 8m`) |
| **Two activities** | e.g. timer + music | the second becomes a separate **bubble**, left of the notch |
| **Notice** | charger in/out · fully charged · low battery 20/10/5% · Bluetooth headphones connected (with battery) · timer done (with sound) | drops down for a few seconds |
| **Expanded** | **click** the island (or the bubble) | 🔍 search · Siri · music with artwork, progress, ⏮ ⏯ ⏭ · battery · next event · timers 1/5/15/25 min. Closes when the pointer leaves |
| **Search** | **⌥Space** anywhere, or 🔍 | apps, files/folders (Spotlight), quick maths (Return copies the answer), web. ↑↓ choose, Return opens, Esc closes |
| **AirDrop** | drag files towards the notch | "Drop files here" → drop on it → the AirDrop picker opens |

Right-click the island: **Search…**, **Show Music**, **Show Calendar**, **Turn Off Island**.

## What Apple's version does that this can't

- **Answer phone calls** and **accept incoming AirDrop requests**: macOS keeps these private to Apple's apps.
- **Other apps' Live Activities**: there's no public way for an app like this to receive them.
- **Siri inside the island**: the Siri button opens Siri instead.

## Permissions (asked once)

- **Calendar**: for the next event (optional; turn off with Show Calendar)
- **Automation → Spotify / Music**: to read the song and use the buttons

Ad-hoc signed builds: macOS may ask again after a rebuild.

## Notes

- Music: Spotify and Apple Music only (recent macOS blocks reading browser/YouTube playback). Updates come from the players' own announcements, not constant polling.
- CPU: about 1–1.5% even while music plays (the bars are Core Animation layers; SwiftUI-drawn bars cost ~10%).
- Only on a screen with a notch; hides on displays without one, while the screen saver runs, or when the Mac is locked.
- Drawn at the highest window level because macOS 27 tints anything lower. The window is click-through except where the island is.
- With a very full menu bar, macOS may place status icons right beside the notch; the compact wings (~54 pt) can cover part of one while an activity shows. macOS doesn't reveal status-icon positions without Accessibility permission.

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
./test.sh <state>   # timer, event, expand, collapse, search, query:<text>, close, drop, droptarget, nodrop,
                    # charging, unplug, low, full, headphones, done, reset
```

Installed copy: `~/Library/Application Support/Island/Island.app`
Service: `~/Library/LaunchAgents/local.island.notch.plist`
