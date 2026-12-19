# Island

A Dynamic Island for the MacBook notch, modelled on Apple's own Mac Dynamic Island (MacBook Pro with M5 Pro/Max, October 2026): the home for Siri, music, clipboard history and live activities. Built only with Apple's frameworks (SwiftUI + AppKit + Core Animation). It doesn't repeat what's in the menu bar (NetSpeed, Mac Health).

<p align="center">
  <img src="docs/closed-music.png" width="312" alt="Closed island in the notch: song artwork with its progress ring and the live music bars"><br>
  <em>Music in the notch: artwork with the song's progress ring, live bars on the right</em>
</p>
<p align="center">
  <img src="docs/open.png" width="320" alt="Open island: Siri, Settings, AirPods battery, clipboard, and the music player with seek bar and controls"><br>
  <em>Open: Siri, Settings, device battery, clipboard, and the player</em>
</p>
<p align="center">
  <img src="docs/alert.png" width="412" alt="Alert in the notch: T7 drive plugged in, 412 GB free"><br>
  <em>An alert: a drive plugged in</em>
</p>
<p align="center">
  <img src="docs/drawn-notch.png" width="520" alt="On a Mac without a notch, Island draws its own black notch in the menu bar"><br>
  <em>On a Mac without a notch, Island draws its own</em>
</p>

## At a glance

- **What it is:** a Dynamic Island for the Mac, like the iPhone's: a black island at the top centre of the screen that shows what's going on and opens into controls.
- **Works on every Mac:** sits in the notch on MacBooks that have one (sized to that model's notch); on Macs without one it draws its own notch at the top centre of the screen with the menu bar, steps aside over full-screen apps, and still shows alerts.
- **Music:** Spotify, Apple Music, YouTube Music in Brave, and any other music app found through macOS's Now Playing (Cog, VLC, Podcasts…; never videos): artwork with the song's progress ring, glowing with the bass, and live music bars beside the notch that follow the song; open it for play/pause, skip, a seek bar and the output device.
- **Pauses your music for you:** when Bluetooth headphones disconnect (AirPods moving to your iPhone), and when a video or call starts playing sound, with **Resume** offered after.
- **Clipboard history:** ⌥V anywhere (or 📋 in the open island): your last copies, click to paste again, drag out, pin; passwords from password managers are skipped; kept in memory only.
- **Live activities:** downloads, file copies and backups, device batteries (AirPods and case, keyboards, controllers), your own activities from the `island` command, and Claude Code's "Done / Needs You".
- **Alerts:** charging, low battery, headphones, screens and iPads, drives and SD cards (and "Not Ejected"), low storage, Wi-Fi/offline, the Mac running hot, new apps installed.
- **Keyboard light keys:** ⌥ + ☀ set the keyboard backlight on MacBooks without backlight keys.
- **Settings window:** seven pages (Music, Activities, Alerts, Clipboard, General, Privacy, Permissions), none of which scrolls. **Permissions** shows what macOS lets Island do, with a Fix button for anything that's off. Alerts are sorted into tabs (Power, Connections, System, Apps), each with a preview button. With **Measure costs** on, the window shows what Island and each feature costs your Mac while it's open (see [Settings](#settings)).
- **Private by design:** hidden from screen sharing and screenshots, the clipboard kept in memory only, nothing recorded, stores nothing on disk except your settings (see [Security and privacy](#security-and-privacy)); follows Reduce Motion, light/dark and icon style.
- **Looks after itself:** restarts itself if it ever freezes, says so once after a crash, and **Report a problem** opens a filled-in GitHub issue for you to read and send.
- **Light:** about 0.4% CPU idle and ~2.5% while music plays (of one core, as Activity Monitor shows it), about 30 MB of memory (about 55 MB once the Settings window has been opened). Built only with Apple's frameworks (SwiftUI, AppKit, Core Animation, Core Audio), one source file.

## Every feature in pictures

### Music

<p align="center">
  <img src="docs/closed-music.png" width="312" alt="Closed island: artwork with its progress ring and the live music bars"><br>
  <em>Closed: the artwork with the song's progress ring (it glows with the bass), six live bars matched to macOS's Now Playing, coloured from the artwork</em>
</p>
<p align="center">
  <img src="docs/open.png" width="320" alt="Open island with the music player"><br>
  <em>Open: Siri, Settings, device batteries, the clipboard button, and the player: seek bar, controls, the player app and where the sound plays</em>
</p>

### Alerts

Each alert drops down for a few seconds and goes back to your music. Every one has its own switch and a ▶ preview in Settings → Alerts.

<p align="center">
  <img src="docs/alerts-power.png" width="392" alt="Charging 59%, Charging 59% · 96 W, Battery 20%"><br>
  <em>Power: charging (with the charger's watts, if you like) and low battery at the levels you pick</em>
</p>
<p align="center">
  <img src="docs/alerts-connections.png" width="392" alt="Headphones connected 80%, iPad Extended, T7 drive 412 GB free"><br>
  <em>Connections: headphones with their battery, iPads and screens, drives and SD cards. Wi-Fi and going offline too</em>
</p>
<p align="center">
  <img src="docs/alerts-system.png" width="392" alt="Storage 8.4 GB free, Throttling Overheating, Accessibility Off, Island Update"><br>
  <em>System: low storage, the Mac slowing down from heat (with the busy app), a missing permission, and a new version of Island</em>
</p>
<p align="center">
  <img src="docs/alerts-apps.png" width="392" alt="Installed Safari, Claude Done"><br>
  <em>Apps: a new app installed, and Claude Code saying it's done or needs you</em>
</p>

### Live activities

<p align="center">
  <img src="docs/activities.png" width="292" alt="A download ring at 42 MB and a Time Machine backup ring at 37%"><br>
  <em>A ring beside the notch while something runs: browser downloads, Finder copies, Time Machine backups. Then Saved or Done</em>
</p>

### Settings

Seven pages, none of which scrolls. With **Measure costs** on (as here), every switch shows what it costs on your Mac.

<table>
  <tr>
    <td align="center"><img src="docs/settings-music.png" width="270" alt="Settings: Music page"><br><em>Music</em></td>
    <td align="center"><img src="docs/settings-alerts.png" width="270" alt="Settings: Alerts page"><br><em>Alerts, in four tabs</em></td>
    <td align="center"><img src="docs/settings-clipboard.png" width="270" alt="Settings: Clipboard page"><br><em>Clipboard history</em></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/settings-general.png" width="270" alt="Settings: General page"><br><em>General: behaviour, upkeep, tests, updates, help</em></td>
    <td align="center"><img src="docs/settings-privacy.png" width="270" alt="Settings: Privacy page"><br><em>Privacy: screen sharing, mirroring, lock screen</em></td>
    <td align="center"><img src="docs/settings-permissions.png" width="270" alt="Settings: Permissions page"><br><em>Permissions, each with a Fix button</em></td>
  </tr>
</table>

## Requirements

- A Mac with **macOS 26 Tahoe or later**: Apple chip (M1 and newer) or Intel. One universal app runs on both.
- Apple's free **Command Line Tools**, to build it (no full Xcode needed). Check with `xcode-select -p`; if that prints an error, install them with `xcode-select --install` and click Install.
- Nothing else: no Homebrew, no third-party code. Everything is built from the source in this repository on your own Mac.

**Why you build it instead of downloading an app:** macOS checks every app downloaded from the internet (this check is called Gatekeeper). An app passes only if it's signed with a certificate from Apple and Apple has scanned it for malware (notarized), which needs a paid Apple Developer account (US$99 a year). Island has neither, so a downloaded `Island.app` would get *"Island" can't be opened because Apple cannot check it for malicious software*. An app you build on your own Mac was never downloaded, so macOS doesn't check it and there's no warning. That's also true if you get this project with **Download ZIP**: only the source files are marked as downloaded, never the app `build.sh` makes from them.

## Install in one line

Open **Terminal** (Applications → Utilities → Terminal) and paste:

```bash
curl -fsSL https://raw.githubusercontent.com/pavanjakku/Island/main/install.sh | zsh
```

It downloads this project into `~/Island` and builds Island on your Mac (about a minute; nothing ready-made is downloaded, so macOS shows no warning). If Apple's Command Line Tools are missing, it opens their installer: install them, then paste the line again. Then carry on from step 5 below. To keep it current, turn on Settings → General → Updates → **Auto update**. Another folder: put `ISLAND_DIR=~/somewhere/Island` before `zsh`.

## Install, step by step

1. Open **Terminal** (Applications → Utilities → Terminal).
2. Make sure the Command Line Tools are there (see Requirements):
   ```bash
   xcode-select -p || xcode-select --install
   ```
3. Download this project:
   ```bash
   git clone https://github.com/pavanjakku/Island.git
   cd Island
   ```
   (No git? On this repository's GitHub page click **Code → Download ZIP**, double-click the zip, then `cd` into the unzipped folder, for example `cd ~/Downloads/Island-main`.)
4. Build and install it:
   ```bash
   ./build.sh
   ```
   **The first time** you build any of Island, NetSpeed or MacHealth on a Mac, it makes a signing certificate for your Mac ("Claude Projects Code Signing", in your login keychain; the three share it). macOS then shows a box saying *codesign wants to sign using key "Claude Projects Code Signing"*: **type your Mac's login password and click Always Allow.** You won't be asked again, and with it macOS keeps the permissions you give the app across updates. (Clicking Deny is fine too: the app is then signed without it and works the same, but macOS may ask for its permissions again after each update.)

   This compiles the Swift files in `Sources` for Apple chips and Intel, copies the app to `~/Library/Application Support/Island.noindex/`, and installs a background service (`~/Library/LaunchAgents/local.island.notch.plist`) that starts it now and at every login, and restarts it if it ever quits. It ends with `Installed and started local.island.notch`.
5. Look at the top centre of your screen. On a MacBook with a notch, the island lives in the notch; on any other Mac (or a MacBook with its lid closed) it draws its own black notch there.
6. Play a song in **Spotify** or **Music**. macOS asks, once each:
   - **Automation** (to read the song and use the buttons) → **Allow**
   - **System Audio Recording Only** (so the bars move with the music; nothing is recorded or saved) → **Allow**
   - Later, when relevant: **Downloads folder** (download progress) and **Location** (only so macOS shows your Wi-Fi network's name).
   Saying no is fine: those parts simply do less (for example, the bars loop an idle animation).
7. Optional: the `island` command. Add it to your shell so `island show "Title" 45`, `island settings` and friends work in any Terminal window:
   ```bash
   echo 'alias island="$HOME/Library/Application Support/Island.noindex/island"' >> ~/.zshrc && source ~/.zshrc
   ```

That's it. There is no Dock icon and nothing in Applications or Launchpad: it runs like a built-in part of macOS.

### Turn it off or on (nothing deleted)

```bash
./disable.sh   # off now and at login (or: Settings → General → Turn Off…)
./enable.sh    # back on
```

### Update to a newer version

```bash
cd Island
git pull
./build.sh
```

### Remove it

```bash
./uninstall.sh
```

## YouTube Music in Brave

Island shows YouTube Music playing in **Brave** like Spotify: artwork, progress ring, live bars, play/pause, skip, seeking, and the Brave button that brings you to the tab. Brave's Shields keep blocking YouTube Music's ads, and the music plays exactly as it does in Brave. It works through a small extension in this folder (`brave-extension/`) and a helper program `build.sh` installs, which Brave starts for that extension only. They pass only the song shown on the island between Brave and Island, on your Mac; nothing is saved or sent anywhere. The extension also keeps YouTube Music from stopping to ask "Continue watching?" after a long time without a click (and answers Yes if it asks anyway).

**Set it up once** (after `./build.sh`):

1. In Brave, go to **brave://extensions**.
2. Turn on **Developer mode** (top right).
3. Click **Load unpacked** and choose the **`brave-extension`** folder inside the Island folder you downloaded.
4. "Island for YouTube Music" appears in the list. Leave the folder where it is: Brave loads the extension from there.
5. Open **music.youtube.com** in Brave and play a song (reload the tab if it was already open). It shows on the island within a second.

While a song is still loading (a slow connection, a seek), the island holds its time and rests the bars until the sound starts. After updating Island, click the reload arrow on "Island for YouTube Music" in brave://extensions, then reload the YouTube Music tab.

If several YouTube Music tabs are open, the island follows the one playing. To stop it, turn the extension off or remove it in brave://extensions.

If nothing shows and brave://extensions lists an error "Specified native messaging host not found", run `./build.sh` again (it puts the helper's file where your Brave version looks for it), then reload the YouTube Music tab.

## Limitations

Know these before you install.

**Music apps**
- **Spotify, Apple Music, and YouTube Music in Brave** show on the island (artwork, progress ring, live bars, controls). Since macOS 15.4, Apple no longer lets apps like Island read the Mac's shared "Now Playing" information, so Island asks each player directly: Spotify and Apple Music answer by themselves, and YouTube Music in Brave answers through Island's small Brave extension (see *YouTube Music in Brave* below).
- **Browsers and videos aren't shown as music:** YouTube Music in Safari or Chrome, YouTube and other videos, Apollo Stream, IINA. One browser plays videos and songs alike, so Island never takes its sound for music. While your music plays, Island treats them as "other sound" and pauses your music ("Paused · IINA"). If you don't want that, turn off **Pause for other sound** in Settings → Music.
- **Any other music app, found by itself** (Settings → Music → **Other music apps**, on unless turned off): Cog, VLC playing a song, Podcasts, Vox… — no list to keep. It's an extra layer only: everything Island did before works the same with it on, off or broken. macOS's Now Playing (what Control Center shows) names the player and says whether it plays **audio or video**, and only audio counts: a video in Safari, QuickTime or a streaming app never becomes the music; it stays "other sound", which pauses the music as before. The app found shows in the player like Spotify (its icon, the song, a running clock, ⏮ ⏯ ⏭, seeking, live bars from its own sound; its picture from Now Playing, or Apple's iTunes search when it gives none), starting it while another player plays pauses that one, and quitting it takes it off the island. Spotify, Apple Music, Tunes and YouTube Music in Brave keep their own readers. **Browsers are never taken** (Safari, Brave, Chrome, Firefox, Arc, Edge…): one browser process plays videos and songs alike, so counting its sound as music would stop a YouTube video from pausing the music. Since macOS 15.4 only Apple's own programs may read Now Playing, so a small library inside Island (`nowplaying-helper.swift`) runs in Apple's `/usr/bin/perl` and talks to Island over a pipe (~0.03% CPU, ~25 MB; it ends when Island does). **If it breaks, Island just carries on with its own players:** a helper that quits is started again after 2 s and rests after 5 failures in a minute (the switch off and on starts it again), one that hangs while a song plays is stopped after 20 s, commands to it never wait (a helper that stopped reading just misses them) and a dead helper can't take Island down with it; whatever it reported leaves the island the moment it stops. Turning the switch off stops it at once. macOS reports one player at a time: while a video holds Now Playing, the music app stays on the island as it was, but its buttons wait until it's back there (so they can never pause the video instead). If a macOS update blocks this, only this part stops. `./test.sh status` shows it as `auto=`.
- **YouTube Music in Brave:** the live bars come from the YouTube Music tab alone: the extension measures that tab's sound inside Brave (the music passes through Brave's own audio engine, unchanged, its volume still applies). It starts measuring when a song starts after you've clicked in the page. When a song starts and the tab measured in the last 10 minutes, the bars wait up to 2 s for its readings instead of listening to Brave (so macOS's recording dot doesn't flash at every song change). If no readings come, or they stop mid-song (about 1 s), the bars listen to all of Brave's sound instead, with the recording dot (macOS can't tell Brave's tabs apart, so another tab's video can move them), and go back to the tab as soon as its readings return (`./test.sh tabreadings:off` / `tapstop` test this). Extension 1.7 takes a fresh copy of the tab's sound if it goes silent while a song plays. While YouTube Music plays, a video in another Brave tab doesn't pause it. If YouTube changes its page, skipping and pausing from the island could stop working until the extension is updated; the song, artwork and progress come from the standard information YouTube also gives Control Center, which rarely changes.
- **The live bars need "System Audio Recording Only" permission.** While they listen, macOS shows its purple recording dot. Nothing is recorded or saved. Turn **Live music bars** off in Settings → Music to avoid it; the bars then loop an idle animation.

**Things macOS keeps to Apple's own apps**
- No answering phone calls or accepting AirDrop in the island, no other apps' Live Activities, and Siri opens as usual instead of inside the island.
- No "pause alerts during Focus / Do Not Disturb": macOS doesn't let apps without an Apple-granted permission see whether a Focus is on.

**Macs without a notch**
- The drawn notch covers the middle of the menu bar, like a real notch: an app with many menus can have some of them underneath it.
- Over full-screen apps it steps aside; only alerts and the island you open yourself show there.
- Built and tested on a 14" MacBook Pro (Apple chip) with a notch. Macs without a notch and Intel Macs were checked by simulating them on that Mac, not on real hardware yet.

**Everyday quirks**
- With a very full menu bar, the wings beside the notch can cover part of a status icon while an activity shows.
- ⌥V (the clipboard shortcut) takes over that key from other apps; on a US keyboard it normally types "√". Change or turn it off in Settings → Clipboard.
- Island is hidden from screen sharing and screenshots, your own included. Turn that off in Settings → General if you want it in your pictures.
- The clipboard history lives in memory only, so it's empty after a restart or an update.

**Installing**
- Needs **macOS 26 Tahoe or later**.
- There's no ready-made app to download: you build it from source (step by step above). Downloaded apps need Apple's paid notarisation to open without warnings, and building it yourself avoids that.
- The first build asks once for your Mac's login password, to make the signing certificate (see step 4).

---

**Everything below is the full detail: how each part behaves, why, and how it was tested.**

## How it behaves

| State | When | What you see |
|---|---|---|
| **Idle** | nothing going on | just the black notch; it widens slightly (never hangs lower) when the pointer rests on it for 1 s |
| **Compact** | music playing | wings beside the notch: artwork with the song's progress running round it (a thin ring from 6 o'clock (the bottom), clockwise, moving like the open island's bar: the artwork's colour flowing into white by the song's end, a glow that beats with the bass bar (with a white or other light colour, which can't flash any whiter, the ring rests a little dimmer and its glow swings deeper and wider, so the beat shows as clearly as on a coloured ring), and the sweep while playing (no dot at the leading end: tried, removed by choice) (the beat glow changes only the glow's opacity: changing the shadow each reading cost ~0.5% CPU; with it Island measured 2.25–2.5% against 2.1–2.35% without); it moves only a few frames a second, as its end creeps under a point a second) + a live waveform styled like Apple's own Now Playing bars (5 thin bars in the artwork's colour like iPhone, bass on the left, treble on the right) that moves with the music. Rest the pointer on it (1 s, so passing over it does nothing; change it in the settings window: Peek after) to peek: the island widens to show the song title (left) and artist (right); long titles and every artist name scroll right-to-left in a continuous loop |
| **Download** | a file downloading in Brave/Chrome/Safari/Firefox (in ~/Downloads) | closed island: the browser's icon in a progress ring (the ring shows the %) + the size downloaded so far, both in the browser's colour (Brave and Chrome report their % only to Finder, which the island now reads too; they show "Downloading…" until they name the file at the end, because the real name isn't known before then); open island: a row with name, a progress bar in that colour and the size on the right (e.g. `42 MB / 100 MB`); "Saved ✓ name" when done |
| **Copy / backup** | a Finder copy that takes more than a second (to or from a drive, or into your home folder; copies inside one disk are instant clones and show nothing) · a Time Machine backup | closed island: a blue copy (or green Time Machine) icon in a ring that fills + the %; open island: a row "Copying bigfile.bin" (or "Copying 3 items") / "Backing Up" with a bar; then "Copied · T7" (where it went) when a copy took more than 2 s, and "Backup · Done" when a backup finishes. Time Machine is checked every 10 minutes, every 5 s while it runs; nothing shows if no backup disk is set |
| **Your activity** | `island show "Title" 45` from Terminal or a Shortcut | closed island: ring + %; open island: a row with progress; `island done "…"` shows ✓ and removes it |
| **Notice** | charger in/out ("Charging · 62%", "On Battery · 99%") · fully charged ("Charged · 100%", once each time you plug in: left on the charger, macOS lets the battery slip to 99% and tops it up again, which no longer repeats the alert) · low battery 20/10/5% ("Battery · 20%" in red) · Low Power Mode on/off ("Low Power · On" in yellow / "Low Power · Off") · another screen connected, switched or gone ("iPad · Extended", "iPad · Mirroring", "iPad · Disconnected"; Sidecar shows as iPad, AirPlay TVs and monitors by their name; only in the wings, and not while mirroring, when the iPad is the main screen and the island hides) · non-Apple Bluetooth headphones connected (with battery; AirPods/Beats are left to macOS's own popup) · music paused because headphones disconnected ("Paused · Spotify", naming the player it paused) · **Claude Code** finished ("Claude · Done") or waiting for you ("Claude · Waiting", orange; click it to go to that terminal or the Claude app; nothing shows while that app is already in front — see *Claude Code alerts* below) · **drives**: "T7 · 412 GB Free" when one is plugged in, "Ejected" after ejecting, "Not Ejected" in orange (with a warning drive icon) if pulled out without ejecting, since a file being saved may be incomplete (disk images and network shares are left out) · **network**: "Offline · No Internet" once it has been down 4 s (not just after waking), "Online · Home Wi-Fi" after that (the network's name; "Online · Wi-Fi" if Location access is off), "Online · Home Wi-Fi" too when the Mac joins a different Wi-Fi network than the last one (not at launch, not for the same network again after sleep or a drop, and not without Location access, since then networks can't be told apart), "Hotspot · Pavan's iPhone" when the Mac joins an iPhone's hotspot, "Hotspot · iPhone USB" when it uses the iPhone's hotspot over its cable · **Mac running hot**: "Throttling · Brave" in orange when macOS starts slowing the Mac down to cool it (which macOS never tells you), with the app working it hardest right then, its name in the app's colour and its icon, like Paused and Resume (an app's helper processes count as that app; macOS's own background processes and tools without an icon of their own are left out; only if no app is using the CPU at all does it say "Throttling · Overheating"); "Hot · Brave" in red, a warning nothing cuts short, if it gets critical; click it to open Activity Monitor; at most once every 10 minutes unless it gets worse · **new apps**: "Installed · Name" with the app's icon and its name in its colour when an app arrives in /Applications or ~/Applications (or one folder down, like "Adobe Photoshop/" or "Chrome Apps"); only once it's all there (not while Finder is still copying it or a download is half done; checked again every 10 s while it arrives), click opens it. Updates (the same app replaced, or removed and put back within 2 minutes), removals and the apps already there when Island starts say nothing; a long name scrolls · **storage**: "Storage · 8.4 GB Free" in orange when the Mac's own disk drops under 10 GB free, red under 3 GB (a warning nothing cuts short), and the same for a plugged-in drive or SD card under its own name and icon ("T7 · 8.4 GB Free"); a drive smaller than 100 GB warns under 10% / 3% instead, so a small stick isn't always "full". Free is what Finder calls Available. Each shows once when the space drops past it, and again only after the space came back (1.5× the limit) and dropped again; checked every minute and 10 s after login, cheaply: the plain free space comes straight from the kernel (about a microsecond, never wakes a sleeping drive), and only near a limit is macOS asked for Finder's Available figure (about 6 ms, it asks a system service); Finder's figure is never lower than the plain one, so the decision is the same. Every number shown, in the warning and in a drive's plug-in alert, is Finder's (checked: 287.14 GB both), rounded so it fits the wing ("287 GB", "45.2 GB", "8.4 GB", "1.8 TB"; Finder's "287.19 GB Free" scrolled). Volumes of one APFS drive share its space, so only one of them warns; whether a just-plugged-in drive is Time Machine's is asked right then (not up to 10 minutes later). A drive that's already almost full when plugged in says so in its plug-in alert (the free space in orange/red) instead of a second alert. Time Machine's backup disk (it fills it on purpose) and read-only disks are left out; click opens Storage in System Settings · **charging**: "Full In · 1 h 25 min" once macOS knows (within 5 minutes of plugging in) — even if Island restarts in between (an update or rebuild): the plug-in time is kept while the Mac stays on its charger (removed when you unplug), "Charging · Paused 80%" when macOS holds the charge (Optimized Charging, a charge limit) for a minute after you plug in (not when Island starts while the Mac is already plugged in) | shown in the closed island for a few seconds, iPhone-style: icon + label left of the camera, value right of it (every alert is the same size, 104 pt a side; every label starts at the same place and text is never shrunk: the wording is short enough to fit. A long drive, screen or network name only loses junk that's never part of the real name (underscores, a Wi-Fi band like "5GHz", a code tacked on with "-" or "_" like "A1B2" or "8472", anything in brackets after the name): "TP-Link_5GHz_A1B2" → "TP-Link", "ATT-WIFI-8472" → "ATT-WIFI". Real words are never dropped or guessed at, and a name that's only numbers ("2024_12_02", "0001-0002-0003-0004") is kept exactly as it is. A name still too long scrolls instead of ending in "…", the way Apple Music scrolls a long song title: it rests on its start, glides left (35 pt a second) with a copy following a gap behind, and comes to rest on its start again, so it never stops on a cut-off piece; the right edge fades where more text is hidden, the left edge only while it moves, and the alert stays up until it has gone round once, then 1.5 s more (about 6.5 s for "Thunderstormers") ("Thunderstormers", "Starbucks Coffee Guest WiFi"). A drive or screen whose name is too long shows its maker and what it is instead, read from the device itself, never guessed from the name: a drive's vendor and whether it's an SSD or SD card ("Samsung SSD", "LaCie SSD", "Canon SD Card"), a monitor's EDID maker code ("Dell Display", "LG Display"), an AirPlay TV's maker as it announces itself on the network ("TCL TV" for a TV named "Thunderstormers"; needs Local Network access, asked once). It scrolls like any long name when wider than the wing. The maker only stands in for a name the device came with (one that has the maker's name or the model in it, like "Samsung 7 Series (55)" or "[LG] webOS TV OLED55C2"); a drive or TV you renamed ("Thunderstormers", "Pavan's Living Room") always shows your name, scrolling when long. Monitors can't be renamed, so a long monitor name always becomes its maker ("Dell Display"). Names that fit ("T7", "Bedroom") show as you named them; with no known maker, your name scrolls. Other alerts' text is unchanged. Download file names ("Saved · …") are left as they were. A name that fits is never changed); both slide in from the edges and fade in, and when the alert goes they fade as the island closes, together, the same for every alert. A new alert replaces the old one without the two texts overlapping. Warnings (low battery, "Not Ejected", "Claude · Waiting") are never cut short by background news (a copy, download or backup done, `island done`, a drive, the network, a screen): that news waits and shows once the warning has gone. A Claude Code alert that arrives while another alert is up (say "Saved · …") waits for that one to go, then shows. While the island is open the alert shows as a row under Siri and 📋 |
| **Keyboard light** | **⌥ + ☀ brightness keys** (F1 lower, F2 higher) | sets the keyboard backlight (this MacBook Pro has no backlight keys of its own) in 1/32 steps (**⌥⇧** + ☀ stays macOS's fine screen-brightness step). The wings show "Keyboard" and a slim level bar; more presses move the bar in place and it stays 1.5 s after the last; in the open island it's a row with the % ("Keyboard · 40%"). Uses macOS's own keyboard-brightness service (the one Control Center's slider uses), so auto-brightness and idle dimming keep working as before. Island takes only those two keys with ⌥ (they'd open Displays settings otherwise) and needs the Accessibility permission it already has. It never covers a warning. In a bright room macOS keeps the light off whatever the level |
| **Expanded** | **click** the island (a click inside it that closes it — Settings, Siri, the music app's icon, a clipboard row — doesn't widen it again while the pointer still rests there: resting counts again once the pointer has left) | Siri · ⚙︎ settings (beside Siri, on both pages: opens the settings window; the System Settings app's own icon) on the left · a connected Bluetooth device's icon inside a battery ring, like iPhone's Batteries widget (AirPods, Magic Mouse, keyboard, controller…; when several, the AirPods (or other headphones) first, but a mouse, keyboard or trackpad at 20% or under takes their place; a Magic Mouse/Keyboard/Trackpad's level comes from IOKit, since macOS 27 leaves it out of system_profiler; the ring green, red at 20% and under; no number; hover for every device's exact numbers, e.g. "L 40% · R 41% · case 26%"; only shown, not a button; read on opening, every 15 s while open, at once when a mouse, keyboard or trackpad turns on or off (and 2 and 5 s later, as its level arrives), at once when an AirPod goes into its case or comes out while it is open, and a few times in the 10 s after headphones or a speaker connect or disconnect (macOS knows a new device's battery only a few seconds after it connects); each time the island opens the ring shows the AirPods for 3 s, then their charging case (its own icon and level) for 3 s, then — if any device or case is under 50% — every other connected device (and its case) 3 s each, then the AirPods again; each switch fades the icon and slides the ring to the new level and colour (0.35 s); one timer runs the steps, and it stops the moment the island closes, so nothing runs while closed; putting the case on its charger while the island is open turns the ring to the case at once (its level and the bolt) for 3 s, then back; plugged in while the island is closed, the first opening in the next minute starts on the charging case instead (nothing in the closed island itself; each plug-in is noted in Island.noindex/case.log only while testing (debugLogs); checked once a second (macOS sends no signal for it: recorded, none came when the case was plugged or unplugged; four times a second was tried and looked no quicker, since macOS itself is late to know), under 1 ms a check, only when the case goes from not charging to charging); a small green bolt on the ring's lower right while the part shown is charging (the case on its charger, both AirPods in the case); with one AirPod in your ear and the other in the case, the ring shows that one AirPod (left or right) and its own level, read from macOS's accessory battery list, which knows which one is charging in the case (hover: "L 99% · R 100% in case · case 6%"); headphones and speakers show only while the Mac can play through them, so AirPods put back in the case leave the ring at once, though their Bluetooth link lasts a while longer; nothing there when none is connected) · 📋 clipboard on the right · music: artwork, title, artist and live bars; `elapsed ━━●── total` progress line (slim bar in the artwork colour with a soft light sweep and breathing playhead — click or drag it to jump in the song); music app icon at the left (click: opens Spotify / Apple Music) · ⏮ ⏯ ⏭ centred · output device at the right (AirPods, speakers… click to switch). Closes when the pointer leaves. With no music app running it's just Siri, ⚙︎, the device ring and 📋, level with the menu bar (plus any downloads or activities) |
| **Clipboard** | 📋 in the open island, or **⌥V** anywhere | the last 8 things you copied (3 show; scroll for the rest) — text, links, files (with their icon) and images (small preview), each with a small badge of the app it came from and how long ago. **Click** a row to paste it into the app you're typing in (with formatting, full text, original image; "Pasted" shows in the wings); **⌥-click** pastes plain text only. Pasting needs Accessibility permission (System Settings → Privacy & Security → Accessibility → Island); without it, a click just copies ("⌘V to paste"). Point at a row and its time turns into buttons: **📌 pin** (up to 5 stay at the top, never pushed out or forgotten), **↗ open** (links open in the browser, files are shown in Finder) and **✕ remove** (if it was on the clipboard, the newest item left takes its place, so ⌘V always pastes the most recent thing in the list; the same when a screenshot, code or old copy runs out of time). Copying anything shows "Copied", a short preview and the icon of the app you copied from in the wings; click it to open the list. **Screenshots** saved as files (Desktop, or wherever the Screenshot app saves them) are added to the list and put on the clipboard ("Copied · Screenshot", so ⌘V pastes it right away; macOS writes the file once its preview thumbnail goes, about 5 s, or straight away if you swipe the thumbnail aside or turn off "Show Floating Thumbnail" in ⇧⌘5 → Options): click pastes the picture, ↗ shows the file in Finder; the file stays where macOS saved it. With a second screen (an iPad with Sidecar, a monitor), ⇧⌘3 saves one picture per screen: the rows say which ("Screenshot · Mac", "Screenshot · iPad"), and the Mac screen's is the one on top and on the clipboard. Screenshots leave the list (and the clipboard, if still on it) within 5 minutes, and only the 4 newest are kept; pin one to keep it. **Drag** a row out into Mail, Finder, Messages… (text, link, file, picture); the wings say where it came from and went (the source app's icon with "Dropped", then "→ Notes") — only when the app really takes it. Text lands only where an app accepts text (a text field, message box, document), as with any Mac drag. A copied picture also goes as a PNG file, so apps that only take dropped files (Claude, Slack, web upload boxes, Finder) take it too; that file sits in Island's private temp folder and is deleted two minutes after the drop. Clicking a row, or pressing ⌘V anywhere, says where it came from and went: the source app's icon with "Pasted", then "→ TextEdit" with its icon, as large as "Pasted" (the arrow is left out when a long name needs the room); Island watches only for ⌘V (needs the same Accessibility permission) and ignores every other key; password fields hide keys from all apps, so those pastes never show. **Colour codes** (`#FF6A00`, `rgb(…)`, `hsl(…)`) show a swatch. **Links** lose their tracking junk (`utm_…`, `fbclid`, YouTube/Spotify `si`, X `s`/`t`…) as soon as you copy them ("Clean Link"), so ⌘V pastes the clean link. **One-time codes, card numbers and IBANs** leave the list and the clipboard within about a minute; cards and IBANs show hidden ("Card •••• 4242"). **iPhone/iPad copies** (Universal Clipboard) show with a phone badge. ⌥V opens the list for 6 s without the pointer on it (⌥V again closes it); it takes ⌥V from other apps, which on a US keyboard types "√". **Type to filter** (only in the list ⌥V opened): typing shows only the rows whose text contains it (case and accents ignored; a hidden card matches only what it shows, "Card •••• 4242"), with what you typed above the list ("No match" when nothing does); in each row the matches show bright and semibold and the rest grey, as in Spotlight (a copy whose match is on a later line shows that line; a match far along a line shows from a word just before it, after "…"); **↑↓** pick a row (the first is lit), **Return** pastes it (the row under the pointer, if it's on one), **Delete** removes a letter, **Esc** clears what you typed and a second Esc closes the list. Each key keeps the list open another 6 s. Keys with ⌘, ⌃ or ⌥ and keys the list doesn't use (Tab, ←→, F-keys) go to the app in front as usual; while the list isn't open from ⌥V Island sees no typing at all (its key tap is off), and password fields hide their keys from it. Opened by a click (📋 or "Copied"), the list takes no keys, as before. Test hooks: `key:clipboard` (as ⌥V), `cliptype:<text>`, `clipkey:down|up|delete|esc` (typed into the list only, never into an app). Kept in memory only, never saved to disk (except that brief file while a picture is dragged), so it starts empty after a restart. Copies marked secret or temporary, and anything copied while a password app is in front (Passwords, Keychain Access, 1Password, Bitwarden…), are never kept. "Copied" never covers an alert (Paused, Resume, Low Battery…) and doesn't show during full-screen video. **🗑 beside 📋** on the clipboard page clears the list (pinned ones too): the first click turns it red, a second click within 3 s clears; it isn't shown when the list is empty. On the clipboard page it takes the battery ring's place (beside the notch there's room for only two icons; the ring stays on the music page, and comes back on an empty list). (Clear History in Settings → Clipboard does the same) · **Forget copies after** 15 minutes / 1 hour / 8 hours (default 8 hours; pinned ones stay) is in the settings window |

A right-click on the island does nothing: Clear History is 🗑 beside 📋 on the clipboard page; settings are the ⚙︎ button beside Siri. (A right-click Clear History menu was dropped for the 🗑 button.) Turning Live Music Bars off in the settings window stops listening to the music (bars loop a lively idle animation instead); the video check below still works.

**Settings** (the ⚙︎ button beside Siri in the open island, or `island settings` in Terminal) opens Island's own settings window, in seven pages chosen from its toolbar; each page fits the screen without scrolling. Every change is used at once. **Music** — Show music, Live music bars, Song ring (the progress ring round the closed island's artwork; off: the plain artwork, in the same place), Peek after (0.5 / 1 / 1.5 / 2 s), Pause when headphones go, Pause for other sound. **Activities** — Downloads, Copies and backups, Device batteries (the ring beside Siri; off also stops reading the batteries). **Alerts** — All alerts (off: none of them show; the single switches fade and keep their own choice), Alert time (Normal / 2 s / 4 s longer, for alerts of 3 s or more), then one switch each, with a ▶ that shows that alert on the island now (sample values, your own where Island knows them; it works even when that alert is off): Charging (charger in/out, Charged, Full In, Charging Paused, Low Power Mode), Low battery (warns at 20, 10, 5% / 30, 15, 5% / 15, 5% / 10, 5%), Headphones, Screens, Drives, Storage (warns under 10 / 20 / 50 / 5 GB, red under 3 / 5 / 10 / 1 GB; a drive under 100 GB still by share, 10% / 3%), Network, Mac running hot, New apps, Claude Code (and `island alert`). **Clipboard** — Keep (4 / 6 / 8 / 10 copies; 8 unless changed; pinned ones are extra), Shortcut (⌥V / ⌃⌥V / ⌥⇧V / ⌃⌘V / Off), Forget copies after (15 min / 1 h / 8 h), Clear History (asks first); then four switches, all on unless turned off: Type to filter (off: the list ⌥V opens takes no keys, it just shows), Screenshots (off: saved screenshots stay where macOS put them and don't join the list or the clipboard), Clean links (off: links are kept exactly as copied), Pasted alert (off: ⌘V in other apps isn't watched at all, so no "Pasted"; clicking a row still pastes and says so). **General** — Close the open island (after the pointer leaves it: 0.5 / 1 / 2 / 3 s, Only on a click outside, or Custom… — type any time from 0.2 to 3 s; 0.5 s unless changed; a click outside always closes it), Keyboard light keys (off: ⌥ + ☀ opens Displays settings again, as macOS does), Measure costs, Self-check, Report…, Reset… (asks first; every setting back to how Island started, copies kept), Run tests (opens Terminal and runs `tests/check.sh` from the folder Island was built in; see [Testing](#testing)), Turn Off… (asks first). **Privacy** — who else can see the island: Hide from screen sharing (the window itself too), Hide while mirrored (gone while the screen is mirrored to an iPad, TV or monitor, on the Mac too), Alerts on the lock screen (only network and battery alerts, and the island can't be opened while locked). **Permissions** — Accessibility, Location, System audio, and Automation for Spotify and Music: what each is for, whether it's on, and a Fix button that opens the right place in System Settings when one is off. In each menu the choice Island starts with is marked (Default). Every switch is on unless you turn it off, so Island behaves as before until you do; an alert turned off is simply not shown (what it keeps track of, like a drive's free space, carries on, so turning it back on doesn't bring a burst of old alerts). The open window follows a change made another way (Terminal, Reset) at once. **Follow Focus** (holding alerts back during Do Not Disturb) was looked at and left out: macOS lets only apps with an Apple-granted permission see whether a Focus is on (the Focus service refused Island's question, its files are locked, and the menu bar's Focus icon isn't readable). Close it with its close button (Island never becomes the front app, so Esc and ⌘W go to the app you're in); Island keeps running. (An add-on page in System Settings was tried first and dropped: macOS 27 shows such pages only on the first visit after Settings opens and blank on every return.)

### Turned it off? Turn it back on

**Turn Off…** in the settings window keeps it off, even after restarting the Mac, until you turn it on again. In **Terminal**:

```bash
~/Library/Application\ Support/Island.noindex/island on
```

(or `./enable.sh` in the Island folder, or `island on` with the alias from Install). It appears straight away and starts at every login again.

To turn it off from Terminal instead: `./disable.sh` in the same folder (nothing is deleted).


**Full-screen video:** when the app in front is full screen and playing sound (Stremio, a browser video…), the island keeps to the bare notch — no music or download wings, no hover peek. Alerts still show.

**Resume hint:** when the video the island paused your music for closes its sound (it ended, you closed it, or it's paused a while — Stremio turns its sound off then), after 10 quiet seconds the island offers **▶ Resume · Spotify** for 6 s. Click it to play; it never starts the music by itself.

**Auto-pause (on unless turned off in settings):** when Bluetooth headphones disconnect while Spotify/Apple Music plays (e.g. AirPods move to the iPhone) and macOS falls back to the speakers, the music pauses, like iPhone. Switching output yourself (Control Centre, Sound settings or the island’s output button) doesn’t pause — it only pauses when the headphones are no longer connected to the Mac.

**Pause for other sound (on unless turned off in settings):** when another app starts playing sound (Stremio, a video in Brave/Chrome/Safari, QuickTime, IINA, VLC, a call…) for about 2 s, the music pauses, like iPhone, and the island shows **Paused** on the left and the player it paused on the right, in its own colour with its icon (e.g. green *Spotify* + icon; YouTube Music in Brave shows as *YT Music* with Brave's icon). Every pause Island makes shows this way: other sound, headphones disconnected, or another player started. It never starts the music again by itself; press play when you want it back — or, if the pause was a mistake, **click the Paused notice** (it shows for 4 s) and the music plays again and stays on over that video until you really pause the video. **Starting the music yourself wins:** every app that has its sound open when you press play (a browser with a video paused or playing, Stremio…) is left alone from then on — Island never pauses the music for it, even when its video starts or resumes later. That lasts until the app has had no sound open for 5 minutes (tab or app closed); apps that open their sound after you started the music pause it as usual. Notification and alert sounds don't count: while music plays and another app opens its sound, Island briefly measures that app's loudness (same "System Audio Recording Only" permission as the bars; only a loudness number, nothing kept) and pauses only for continuous sound. How long it listens: about 2–3 s when a sound starts, at most 15 s after it pauses the music (to catch a quick pause → resume), and, with **Live Music Bars** off, at most 8 s after you press play — so macOS's recording dot goes away within about 15 s. (With Live Music Bars on, the dot is also on whenever music plays, because the bars listen to it.)

**One player at a time (same setting):** start Spotify, Apple Music, Tunes or YouTube Music in Brave while another of them plays, and the other one pauses, like iPhone; the island shows **Paused** with the player it paused. (Players already playing together when Island starts are left alone.)

**One feature can't stop the others.** Slow work runs off the main thread, each feature on its own (music scripts, the music bars, the clipboard from iPhone, Time Machine, downloads, Bluetooth details, the keyboard light), so a hung Spotify, disk or service only holds up its own feature. The helper programs Island asks (`tmutil`, `lsof`, `system_profiler`) are given a deadline (20 s, 5 s, 15 s): past it Island stops waiting and force-stops them, even one stuck on a lost network drive or whose own child keeps its output open, and that check just tries again later. The keyboard-light keys are decided from the key alone and the brightness service is asked in the background, so your media keys are never held up. And if anything still freezes the island for 20 s, a watchdog quits it and macOS starts it again at once (noted in Island.noindex/watchdog.log only while testing, with debugLogs); a crash restarts it the same way. Time asleep doesn't count.

**Hidden from screen sharing.** The island never shows in screen shares, recordings or screenshots (Zoom, Meet, Teams, FaceTime, QuickTime, ⇧⌘3/⇧⌘5…): the people you share with see the plain notch area. Its menus (right-click, output device) are hidden too, the moment they open. That includes your own screenshots. One thing still shows: the picture under the pointer while you drag a clipboard row out, which macOS draws where no app can hide it (Island's own window for it accepts the "don't share" flag, but macOS still draws the picture).

## What Apple's version does that this can't

- **Answer phone calls** and **accept incoming AirDrop requests**: macOS keeps these private to Apple's apps.
- **Other apps' Live Activities**: there's no public way for an app like this to receive them.
- **Siri inside the island**: the Siri button opens Siri instead.

**Follows macOS changes by itself.** Reduce Motion (System Settings → Accessibility → Display) is followed the moment you change it: the decorative loops stop (the progress bar's sweep and breathing handle, the song ring's sweep and bass glow) and alerts fade in place instead of sliding in; progress, the live bars, spinners and long names scrolling so they can be read keep moving. The Light / Dark / Tinted icon style, app installs and updates (below), screens and the notch (a new or changed display), and waking from sleep are followed too. The settings window follows Light/Dark mode and your accent colour like any Mac window. Island's own colours (green for charging, orange and red for warnings, the artwork's colour for music) stay as they are, as on iPhone. **App icons stay current by themselves.** Every app icon on the island (the player's Spotify/Music icon, the app badges on clipboard rows and notices, download rings) comes from one store that Island empties whenever an app is installed, updated or removed in /Applications or ~/Applications, and when the icon style changes (Light / Dark / Tinted). Everything then redraws with the current icon, about 2 s after an install or update finishes; a newly installed app's icon shows without restarting Island.

## Settings

Open it from ⚙ in the open island, or type `island settings` in Terminal. Every switch is on until you turn it off, and takes effect at once. With **Measure costs** on, a grey line under each feature says what it costs on your Mac.

**Music**
| Setting | What it does |
|---|---|
| Show music | Your music in the island: artwork, bars and the player. Off turns off the switches under it too. |
| Other music apps | Finds any app playing music (never video) through Now Playing. Off: Spotify, Music, Tunes and YouTube Music only. |
| Live music bars | The bars follow the song. Off: they bounce on their own. |
| Song ring | The song's progress round the artwork, glowing with the bass. |
| Peek after | How long the pointer rests before the song's name shows. |
| Pause when headphones go | Pauses when Bluetooth headphones disconnect, e.g. AirPods moving to your iPhone. |
| Pause for other sound | Pauses when a video or call starts playing sound; Resume is offered after. |

**Activities**
| Setting | What it does |
|---|---|
| Downloads | Browser downloads as a ring beside the notch, then Saved. |
| Copies and backups | Finder copies and Time Machine backups as a ring, then Done. |
| Device batteries | The battery ring beside Siri: AirPods, their case, mouse, keyboard. |

**Alerts:** **All alerts** (off: no alert shows) and **Alert time** stay at the top; below, one tab at a time. Each alert has its own switch and a ▶ button that shows it once.
| Tab | Alerts |
|---|---|
| Power | Charging (charger in or out, Charged, Full In, Paused, Low Power Mode), Low battery (at levels you pick) |
| Connections | Headphones, Screens and iPads, Drives (free space, Ejected, Not Ejected), Network (Offline, Online, a different Wi-Fi, your iPhone's hotspot over Wi-Fi or cable) |
| System | Storage (under a limit you pick), Mac running hot (with the app working it hardest) |
| Apps | New apps installed, Claude Code (Done or Waiting, and alerts from the `island` command) |

**Clipboard**
| Setting | What it does |
|---|---|
| Keep | How many copies the list holds. Pinned ones are extra. |
| Shortcut | Opens the list from any app (⌥V unless you change it). |
| Forget copies after | Pinned copies are always kept. Never saved to disk. |
| Type to filter | In the list the shortcut opens, typing finds copies; Return pastes. |
| Screenshots | Saved screenshots join the list and go on the clipboard. |
| Clean links | Trackers (utm_…, fbclid, si…) come off links as you copy them. |
| Pasted alert | ⌘V in any app shows Pasted and where it went. |
| Clipboard history | Clear: removes every copy, pinned ones too. |

**General** (in tabs, like Alerts)
| Tab | Setting | What it does |
|---|---|---|
| Behaviour | Close the open island | How long after the pointer leaves. A click outside always closes it. |
| Behaviour | Keyboard light keys | ⌥ + ☀ keys set the keyboard backlight. Off: they open Displays settings. |
| Upkeep | Measure costs | While Settings is open: Island's CPU and memory in the window's title (e.g. "3.0% of one core · 57 MB"), and what each feature costs; Measure costs shows its own cost too (about 0.3%). CPU is a share of one core, as in Activity Monitor. Off: nothing is measured. |
| Upkeep | Self-check | Every 6 hours and after waking, Island restarts its shortcut, key watchers and background work if any stopped. |
| Testing | Run tests | Opens Terminal and runs `tests/check.sh` from the folder Island was built in (see Testing). |
| Testing | Quick tests | Run tests does the quick run (no screen recording check, about 1 minute). Off unless turned on. |
| Updates | Check for update | Asks GitHub now whether a newer Island is out; the island says Up to Date, Update (click for its page) or Can't Check. |
| Updates | Auto update | Off unless turned on. When a newer Island is out (checked once a day), it runs `update.sh` in the background, then `./build.sh`, which restarts Island. A git clone gets GitHub's `main` (only on `main`, with no changes of your own and nothing to merge). A ZIP download gets GitHub's new ZIP in place of its folder, only if the folder is exactly the ZIP it was built from; if the build fails, the old folder is put back. Otherwise the island says Update Failed and nothing is touched. Progress in `~/Library/Application Support/Island.noindex/update.log`. |
| Help | Report a problem | Opens a filled-in report on Island's GitHub page. You read it and send it. |
| Help | Reset settings | Every setting back to how Island started. Copies are kept. |
| Help | Turn off Island | Stops it now and at every login. To turn it on again: `~/Library/Application\ Support/Island.noindex/island on` in Terminal (or `island on` with the alias from Install). |

**Privacy**
| Setting | What it does |
|---|---|
| Hide from screen sharing | Others in a call, and your screenshots, see the plain notch. |
| Hide while mirrored | Gone while your screen is mirrored to an iPad, TV or monitor, on the Mac too. |
| Alerts on the lock screen | Network and battery alerts show over the lock screen; nothing there can be clicked. Off unless turned on. |

The window is built for being left open: its switches and page buttons are drawn by Island itself (cheaper than macOS's own, which animate on every page change), all pages stay loaded so changing page costs only a few milliseconds, and measuring stops the moment you close it. Full Keyboard Access works too: Tab reaches every switch, page button and alert tab, and Space flips it.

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
Activities not updated for 10 minutes disappear on their own. Priority beside the notch: your activity › copy/backup › download › music.

Any script can also show a one-off alert in the wings (icon, title, detail; click opens the app given by bundle id):

```bash
island alert "Render" "Done" checkmark.circle com.apple.FinalCut
island alert "Claude" "Done" asterisk com.apple.Terminal com.anthropic.claudefordesktop   # opens Terminal, shows Claude's icon
```

## Claude Code alerts

Claude Code runs two hooks from `~/.claude/settings.json` (user settings, so every project):

```json
"hooks": {
  "Stop": [{ "hooks": [{ "type": "command", "command": "\"$HOME/Library/Application Support/Island.noindex/claude-hook\" done", "timeout": 10 }] }],
  "Notification": [{ "matcher": "permission_prompt", "hooks": [{ "type": "command", "command": "\"$HOME/Library/Application Support/Island.noindex/claude-hook\" needs", "timeout": 10 }] }]
}
```

`claude-hook` (installed by `build.sh`) works out which app Claude runs in (Terminal, iTerm, VS Code, Warp, Ghostty, else the Claude app) and calls `island alert` with the Claude app's icon (an asterisk symbol if the Claude app isn't installed), so the alert always shows Claude's icon while a click opens the app the session runs in. Remove those two entries to stop the alerts.

## Security and privacy

Island is built to be safe to leave running all day. Every point below was checked in the code.

- **Open source, nothing hidden.** The whole app is in `Sources` (one Swift file per part: the island's views, music, bars, alerts, clipboard, settings…) for you to read, and you build it yourself on your own Mac. It uses only Apple's own frameworks: no third-party code, no analytics, no tracking, no ads, no account.
- **Signed on your own Mac.** The first build makes a code-signing certificate on your Mac ("Claude Projects Code Signing", self-signed, made with the Mac's own `openssl`). Its private key lives only in your login keychain, can be used only by `codesign`, and never leaves the Mac. Nobody else holds it, so nobody else can sign an app as yours. It isn't Apple-issued, which is why Island has no ready-made download: you build it from this source yourself. It's what lets macOS keep Island's permissions across updates. Remove it any time in Keychain Access (see [Signing](#signing)).
- **No admin password, no installer.** It runs as your own user, never as root; nothing it does uses `sudo`. Turning it off, or removing it, is one command (see Install).
- **Almost nothing goes online.** Only two things ever do:
  - **Song artwork:** the picture from Spotify's own artwork address, or, for a player that gives no picture, Apple's iTunes Search asked with the song's artist, title and album. It's a private session: no cookies, nothing kept.
  - **Report a problem:** opens a filled-in GitHub page in your browser. You read it, and nothing is sent unless you send it.
- **Your clipboard never touches the disk.** The history lives in memory only and is gone when Island quits. Copies that password managers and apps mark as secret or temporary are skipped, and anything copied in a password app (Passwords, Keychain Access, 1Password, Bitwarden…) is never kept or shown.
- **Nothing is recorded.** For the live bars Island measures how loud the music app is, a few numbers a second, then throws the sound away. It never uses the microphone, camera or screen recording, and never asks for contacts or Full Disk Access.
- **Only your settings are saved:** the choices in Settings, and numbers like each feature's average CPU cost. No logs, no history of what you played or copied.
- **Location is used for one thing:** macOS only reveals your Wi-Fi network's name to apps with Location access. Island never looks up where you are.
- **The Brave extension is limited** to `music.youtube.com` and talks only to Island on your own Mac (`nativeMessaging`); it makes no web requests of its own.
- **Hidden from screen sharing:** with **Hide from screen sharing** on (Settings → General), people in a call and your screenshots see the plain notch, never your songs or clipboard.
- **It can't take your Mac down:** if Island ever freezes it restarts itself, and a feature that fails just stops while the rest keeps working.

## Permissions (asked once)

macOS asks for each one the first time a feature needs it. Saying no is fine: only that part does less, and the rest of Island works the same. You can change any of them later in **System Settings → Privacy & Security**.

| Permission | Asked when | What it's for | Without it |
|---|---|---|---|
| **Automation → Spotify / Music** | a song first plays | reading the song and using ⏮ ⏯ ⏭ | those players don't show |
| **System Audio Recording Only** | a song first plays (Live music bars on) | the bars follow the music: only the music app's sound is measured, nothing is recorded or saved; macOS shows its purple dot while it listens | the bars loop an idle animation |
| **Accessibility** | you first paste from the clipboard list | pasting into the app in front (⌥V), and the ⌥ + ☀ keyboard light keys | ⌥V copies, and you press ⌘V yourself; ⌥ + ☀ act as plain brightness keys |
| **Downloads folder** | a download first starts | showing download progress | no download rings |
| **Location** | you first get back online | only so macOS reveals your Wi-Fi network's name ("Online · Home Wi-Fi"); Island never looks up where you are | the notice says "Online · Wi-Fi" |
| **Local Network** | an AirPlay TV first appears | showing an AirPlay TV by its maker ("TCL TV") | the TV shows by its own name |

No screen recording, camera, microphone, contacts or Full Disk Access. Other music apps (Settings → Music) are found through Apple's own `/usr/bin/perl` reading Now Playing, which needs no permission. YouTube Music in Brave needs the Island extension (see Install).

Details on the bars: Island taps only Spotify/Music's audio (Core Audio process tap, timed from the built-in speakers, nothing played), measures 5 frequency bands and sends the bars an even ~30 readings a second (measured 29.8; it was ~23 until 2026-12-05, when a plain 33 ms gap let only every other ~21 ms sound chunk through), the bars resting while the Mac is muted or at volume 0 (macOS tells Island when mute or volume changes, instead of Island asking ~4 times a second: that asking was a sixth of its work on AirPods; a safety look every 5 s remains), every bar rising and falling quicker since 2026-12-06 ("make it lively": settings tried first on one 12 s recording of the raw sound, then checked live; the bars now move 5.1–5.5 a second instead of 3.9–4.8, treble 4.9; a tighter loudness range was tried too but left the bass resting at the bottom 42% of the time), the treble bar still rising and falling more gently than the others (it flickered: cymbals and hi-hats are short and frequent), the bass bar falling fastest between beats (it moved least: 2.76 a second against 3.85–4.40 for the others in the same song), and throws the sound away; each reading waits for the output's own delay (as the device reports it: ~170 ms for AirPods, a few ms for the speakers) minus 140 ms the meter already lags by itself, tuned by ear (AirPods: waits ~30 ms; speakers: none), read again each second while the bars are live, so AirPods switching to call mode (an app using their microphone: same output, different delay) are followed too; so the bars move with what you hear, not ahead of it — nothing is recorded or saved. No screen capture. Without it, or with **Live Music Bars** off, the bars loop an idle animation. (macOS shows its purple recording dot while music plays.)

Thanks to the fixed signing certificate, permissions survive rebuilds. If a permission ever gets stuck (e.g. after moving the app), run `tccutil reset AudioCapture local.island.notch` and allow again when a song plays.

## Notes

- Music: Spotify, Apple Music, YouTube Music in Brave through the extension, and other music apps through Now Playing (Settings → Music → Other music apps). Browsers are never taken as music. Updates come from the players' own announcements (the extension reports once a second and at every play, pause and seek), not constant polling.
- CPU (measured 2026-11-30): ~0.3% idle, ~0.4% with the island open, ~2.4% with music and Live Music Bars on, ~2.8% with the player open while music plays, ~1% during a download. ~30–40 MB memory. The elapsed time ticks in its own Core Animation text layer and the player is polled every 4 s while open, so SwiftUI doesn't re-lay out the island every second. Everything that moves (bars, progress bar sweep and playhead, download rings, spinners) is Core Animation, so the GPU animates it without redrawing the island.
- **AirPods automatic switching works:** Island's listener keeps time from the built-in speakers (nothing is played there), so it doesn't hold the AirPods, and they move to the iPhone by themselves while Mac music plays with the live bars on (seen 2026-12-06 on macOS 27.2). On 2026-11-28 they didn't, and an earlier version of this note said so.
- Bars: decibel scale in a moving 24 dB window per band plus a beat kick; every set of bars on screen is driven, so quick hovers/open-close can't freeze them. The audio listener reconnects itself after 6 s of silence while music plays (Spotify restart, sleep/wake).
- Downloads idle for 30 s (paused Safari downloads, a crashed browser's leftovers) are hidden.
- **Works on every Mac** (Apple chip or Intel, macOS 26 Tahoe or later; one universal app). On a MacBook with a notch it sits in the notch, sized to that model's notch. On a Mac without one (an older MacBook, an iMac, a Mac mini, or a MacBook with its lid closed on an external display) it draws its own black notch at the top centre of the screen with the menu bar: as wide as a MacBook notch (185 pt) and as tall as that menu bar, with the song artwork a little smaller to fit a 24 pt menu bar. Over a full-screen app (a video, a game, Safari full screen) the drawn notch and its music wings step aside, and clicks there go to the app, since there's no black strip to hide in; alerts still show, and ⌥V still opens the clipboard. It can cover the middle of the menu bar, like a real notch. Test hook: `./test.sh drawnnotch:on` (drawn 300 pt left of your real notch, 24 pt tall) and `drawnnotch:off`.
- Hides while the screen saver runs, when the Mac is locked or the display sleeps — and then stops all listening too, so the recording dot goes off (it checks every second that you're still away, in case macOS misses telling it).
- Drawn at the highest window level because macOS 27 tints anything lower. The window is click-through except where the island is.
- With a very full menu bar, macOS may place status icons right beside the notch; the compact wings (~54 pt) can cover part of one while an activity shows. macOS doesn't reveal status-icon positions without Accessibility permission.
- **What Island keeps on disk (checked 2026-12-06):** only your settings (the settings window's choices, each feature's average CPU cost while it was on (for Settings' "saves about…", numbers only), and the keyboard light level so it can come back after macOS dims it), your own activity from `island show` for up to 10 minutes, and, while the Mac is on its charger, when you plugged it in and which charging alerts were already shown (so a restart doesn't repeat them; all removed the moment you unplug). Island.noindex holds only the app and its two commands (`island`, `claude-hook`). No logs: the AirPods case log and the watchdog's restart note are written only when testing (`defaults write local.island.notch debugLogs -bool true`), and the test hooks' files (`status.txt`, `glide.txt`, `levels.txt`, `raw.txt`) are removed each time Island starts. The clipboard history lives in memory only and is gone when Island quits (a dragged picture sits in a private temp folder for 2 minutes, and any left over is removed at the next start). Spotify artwork is downloaded without any disk cache or cookies, so nothing records what you've played. Island's launcher writes no output files.

## Report a problem

Settings → General → **Report…** opens a new issue on this page, already filled in with Island's
build, your macOS version, your Mac's model, and (after a crash or freeze) what went wrong. You
read it, say what happened, and send it; nothing is sent without you. If Island crashed or froze,
it says **Restarted · Report** once when it starts again; click it for the same report.
You need a GitHub account to send it.

## Commands

```bash
./build.sh      # rebuild + restart after editing anything in Sources
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
tests/check.sh  # the automatic test run (see Testing)
./test.sh <state>   # expand, collapse, clipboard, tap:clip<N>, close, status, audioapps, stall, lowpower, headphonesgone, play, liveoff, liveon,
                    # download, downloadunknown, nodownload,
                    # charging, unplug, low, full, headphones, reset,
                    # claudedone, claudeneeds, drivemount, driveeject, driveyank, nowoke, net:<0|1>:<hotspot 0|1>[:usb],
                    # backup:<0-100>|backup:done, power:<%>:<onAC>:<charging>:<min to full>, pluggedlongago,
                    # iconof:<app path>, refreshicons
```

Installed copy: `~/Library/Application Support/Island.noindex/Island.app` (`.noindex` keeps it out of Spotlight, like a system component)
Service: `~/Library/LaunchAgents/local.island.notch.plist`

## Testing

After changing the code, `./build.sh`, then **Settings → General → Run tests**, which opens Terminal and runs it, or in Terminal:

```bash
tests/check.sh         # the automatic test run, about 2 minutes
tests/check.sh quick   # the same without the screen recording, about 1 minute
```

It checks the installed Island through its test hooks (`./test.sh`) and prints PASS, FAIL or SKIP for each check, then a total. It never clicks or types into other apps and never touches the clipboard, and it puts back every setting it changes, even if stopped part way. What it checks:

1. The code compiles with no warnings.
2. 47 fixed rules (`tests/rules.sh`, examples in `tests/rules/main.swift`): time and size text, battery symbols, storage limits, short names, link cleaning, which copies count as secrets.
3. Island is running, with Accessibility and the ⌥V shortcut.
4. Every alert preview shows its alert.
5. Locked: hidden, and back after unlocking; Alerts on the lock screen shows only battery and network alerts, only when switched on.
6. Hide while mirrored, only when switched on.
7. A switched-off feature stops its background work, and the overheating alert follows its switch.
8. The pause features still read the song with Show music off.
9. Every Settings page opens.
10. An alert closing over music leaves no empty island (a short screen recording, measured frame by frame).
11. Nothing crashed or restarted, and every setting is back as it was.

It can't make real-world events happen (plugging in a charger, a real crash, an iPhone cable): those still need a person.

`tests/health.sh` is a long run that only reads: it notes Island's memory, CPU, threads and open files once a minute for 24 hours, then says whether anything grew. `tests/health.sh report` shows the summary so far.

## Signing

`build.sh` signs the app with **Claude Projects Code Signing**, a self-signed certificate in the login keychain shared by Island, NetSpeed and MacHealth, so the app's identity stays the same across rebuilds and macOS keeps its permissions. If the Mac doesn't have it yet, `signing.sh` makes it on the first build: a 10-year code-signing certificate created with the Mac's own `openssl`, imported into the login keychain for `codesign` only; the temporary files are deleted at once, so the private key exists only in the keychain and never leaves the Mac. macOS then asks once for the login password to let `codesign` use it. If that's refused or anything fails, `build.sh` falls back to ad-hoc signing. To remove the certificate: Keychain Access → login → My Certificates → Claude Projects Code Signing → Delete.

## Development test log

How each part was checked while it was built, on a 14" MacBook Pro (M4). Not needed to install or use Island.

### What each feature costs, in Settings (2026-12-12)

**Measured only while the Settings window is open** (General → **Measure costs**, on unless turned off): opening it starts counting from fresh, closing it stops; with the window closed, or the switch off, nothing is counted or read (each feature's hook is one check of a flag) and the lines are gone. While it's open the window's title shows Island overall ("Island Settings — 1.8% CPU · 33 MB": CPU as a share of one core, memory as Activity Monitor shows it; the open window itself adds a little), and each measured switch has a quiet line under it with what it costs **on the Mac it runs on**: "On this Mac: 0.9% CPU" while on (memory too where a feature holds its own: the clipboard's copies, the Now Playing helper), and "Off · saves about 0.9% CPU (measured while it was on)" while off; How: the processor time Island's own threads spend in each feature's work (the thread's CPU clock around that work, no sampling), plus the helper programs a feature runs (system_profiler, tmutil, lsof) and the perl helper's own CPU and memory, read every 2 s into "% of one core"; the average while on (from the times Settings was open) is kept with the settings. The title's CPU is over the last 10 s, counted from half a second after the window opens (or Measure costs goes on), so it shows at about 2 s without the click itself: it first read only the last 2 s including that click, which showed as "13% CPU" while `ps` said 2–3% (fixed 2026-12-12; now 2.0% shown vs 2.3% by `ps` straight after turning it on). The window is one size for every page, the Music page's (with its cost lines; fitting the screen); Alerts and Clipboard scroll: a page change no longer resizes the window, which made it 10–35 ms of CPU instead of 12–60 ms. **Settings' switches are Island's own (LightSwitch), not macOS's:** macOS 26's switch has SwiftUI inside (Liquid Glass) and in Island each ran its effects every frame for about a second when its page first showed (and as the pointer passed over), 0.3–0.6 s of CPU per page; found by building Settings without the switches (first visits then 70–100 ms). Island's switch is two Core Animation layers (accent track, white capsule knob, the system switch's size, faded when disabled, a checkbox/switch to VoiceOver); its slide is done by the window server. Now every page change, first visit included, is 60–90 ms of CPU over the 1.5 s after (idle is ~40), and the first open 290 ms. **Pages stay in the window (2026-12-12):** macOS's tab view took the old page out and put the new one in on every click (every view detached and attached, its layout rebuilt, the Tab-key order worked out again: 100–150 ms of CPU a real click, recorded while clicking). Island now has its own toolbar (the same page buttons, `.preference` style) and all five pages in the window, a click only showing one and hiding the rest. Recorded with real clicks: median 111 → 70 ms a click; the page change itself 12–35 → 3–5 ms. The rest was macOS's toolbar laying out and redrawing its buttons (a layer per page to keep pages drawn was tried: no change; a trace showed neither the page nor the island redrawing per click, the island only rendering while it opened and closed). **Own page bar (2026-12-12):** the toolbar is replaced by Island's PageBar, icons and names drawn with Core Animation layers and a rounded highlight on the page showing; a click only recolours two buttons. The title now sits in an ordinary title bar (left). Recorded with real clicks, 44 each time: median 111 ms (tab view) → 70 ms (pages kept) → **27 ms**; the busiest second 25–29% → **12%**. "Off · saves about under 0.01%" now reads "saves under 0.01%". Bug pass the same day: Reset now starts measuring again while Settings is open (it turned Measure costs back on without starting it; not run as a test, it wipes settings); every page can scroll (a page built with Measure costs off grew past the window when it was turned on, with no scroller; checked); the switches and page buttons work on the first click while the window isn't active; the switches take Tab and Space with Full Keyboard Access, with a focus ring; both follow an accent colour change at once. Known: two helper programs running at the same moment can each be counted for the other's CPU. **Scrolling (2026-12-12):** recorded while scrolling Alerts for 45 s: ~20% CPU. On every scroll frame macOS walked every row's views to update cursor rects and tracking areas, told each view it moved, and redrew labels moving into view. Settings has no text cursor anywhere, so its window now has cursor rects off (again each time it becomes key): that walk is gone from the profile. Test hook `settings:scrolltest` scrolls the page down and up for 4 s, one step a frame at 120 Hz (harder than a trackpad), and writes its CPU; the three versions were switched live and interleaved, 4 rounds: original 33.9%, cursor rects off **30.0%**, plus drawing each page into one layer 34.5% (dropped). The rest is macOS drawing the moving rows. **No page scrolls any more; alerts by kind:** Alerts was the only page taller than the window (by 129 pt). Now All alerts and Alert time stay at its top, with tabs below for the kinds: **Power** (Charging, Low battery), **Connections** (Headphones, Screens, Drives, Network), **System** (Storage, Mac running hot), **Apps** (New apps, Claude Code); one group shows at a time. The tabs (SegmentBar) are drawn with layers like the page bar: a tab change is ~7 ms of CPU. All alerts' text says it covers every tab; the single alerts fade with it in each tab (checked). Test hooks `settings:alerts:<0-3>`; `settings:scrolltest` on every tab says it doesn't scroll. The title's "measuring…" is "Measuring…". The page buttons and alert tabs take Tab and Space with Full Keyboard Access, with a focus ring. **CPU is per core:** the title reads "X% of one core · N MB", and Measure costs says CPU is a share of one core, as in Activity Monitor, with the Mac's core count (read at run time; 10 here). The window is the tallest page's height (General, a line taller than Music since this line), so no page scrolls. **What measuring itself costs:** Measure costs has its own line ("On this Mac: 0.3% CPU" here): its 2 s sampling, the cost lines and title it updates (redrawn and committed inside the timed part, so their drawing counts), and every feature's begin/end clock reads (counted, times a per-pair cost timed once). Checked against Island with measuring on vs off, 3 rounds of 30 s: 2.98/3.03% vs 2.72/2.71/2.80%, ~0.25–0.3% apart, and the line read 0.11–0.26%. **"It was 1.7% this morning, now 3%" (2026-12-12):** this morning's build (b4d4683) and the current one were put in place in turn, 45 s each with Settings closed and Spotify playing, twice: 2.55/2.49% vs 2.55/2.47%: the same. The Mac was on battery (48%) and busier (load 4.3, WindowServer 43%), where the same work takes more CPU time; nothing in Island grew. With Settings open the title adds ~0.5% (the open window and its measuring). Test hook `settings:press:<key>` presses a switch as a click does (checked: Clean links off, saved "0", drawn off; pressed again, on). Test hook `settings:tab:<n>` picks a page and writes that cost to status.txt. Checked: with the window closed or the switch off the counts stayed frozen; open with the switch on they moved; Island with Settings closed 1.8% CPU with Spotify playing, as before. Only Island's side is counted (macOS's sound service and screen drawing do some work for the bars and ring too). Checked against `ps` over 60 s with Spotify playing: Island 1.08 s → "1.8% CPU" shown; helper's raw CPU ticks = `ps` time. Typical here with music playing: Live music bars 1.0%, Song ring 0.2%, Show music 0.3% (1.3% with the switches under it; turning it off says "saves about 1.2%"), Pause for other sound 0.07%, Device batteries 0.03%, Other music apps 0.03% + 6 MB, the rest under 0.01% (they only work when something happens). Test hook `usage` writes every line to status.txt.

Settings fixes the same day: Show music off now also stops the Now Playing helper (nothing to find music for), and its switches (Other music apps, Live music bars, Song ring) fade like the single alerts do under All alerts; Show music's text says "Your music" (it's no longer only Spotify or Music).

### Video started over the music, paused and played again (2026-12-12)

"A YouTube video doesn't pause the music", still after the browser change. `./test.sh audioapps` (now also showing why an app isn't measured: kept, handled, probe failed/done) and the pause log showed Brave **kept**: music had started while Brave already made sound (here: Island starting with Spotify playing), and a kept app was never measured again; its entry was refreshed every second while its sound channel stayed open, and Brave keeps the channel open while a video is paused, so it stayed kept for good. Now a kept app is still listened to (only while Live Music Bars listen anyway) and is let go after 3 s of real quiet. Checked with your YouTube tab in Brave: kept at start → quiet 3 s → "no longer kept · armed" → played → Spotify paused (log: `sounding · PAUSE music`). With Live Music Bars off a kept app is still left alone until its sound channel closes, as before.

### Music apps found by Now Playing (2026-12-12)

Second pass, after "a YouTube video doesn't pause the music": Brave was on Island's existing "you started the music over it" list (no loudness probe for it). That came from the test before, which started Spotify by command while the video played, and Island also adds every app already making sound when it starts with music playing (each rebuild). Not the new reader: it had ignored the video (Brave sends Now Playing no media type). Still, browsers are now never taken as the music. Checked: switch off → helper gone, `auto=off`; on → back; helper killed → back in 2 s; killed 6 times in 14 s → rests (`auto=stopped`), Island at its usual 1.7% CPU; off and on again → back; helper frozen (SIGSTOP) → Island answers; Reset… in Settings → back on. Spotify kept playing on its own reader throughout.

A normally signed program gets nothing from Now Playing on macOS 27.2.1 (tested); Apple's perl loading Island's library does. Spotify reported `audio`, a silent clip in QuickTime `video`. In Island: a silent song in QuickTime showed by itself (QuickTime's icon, "Island Test Song.m4a", 0:05 / 0:40, bars tapped to QuickTime and resting on the silence) and Spotify was paused as for any second player; Island's pause and play reached QuickTime. A video opened over it: the song stayed, Island's play/pause didn't touch the video. QuickTime quitting cleared it; Spotify resumed on its own reader. Not tried: real music apps other than QuickTime, and web players in a browser (whether a site reports audio or video is up to the site).

### Bass glow on light colours (2026-12-12)

With a white artwork colour the ring's beat barely showed: a coloured ring flashes whiter with each bass hit, but a white ring can't, which left only a thin halo. Checked with the new test hooks `artcolor:<r>,<g>,<b>` and `ringbeat:<0-1>` (with `liveoff`, so live readings don't replace it), no bass against full bass: before, red turned visibly pink with a halo while white looked almost the same; after, white rests soft and flashes bright with a wider halo, and red is unchanged (the change scales from 0 at the glow's brightness target to full at white). Halo width is set once per song, never per beat; CPU with Spotify playing unchanged (~2.2%).

### Final test (2026-12-07, v3.0)

Rechecked 2026-12-07 on the same Mac, after the day's fixes: 23 alert kinds played one by one (Charging, On Battery, Charged, low Battery, Low Power, Claude Done / Waiting, drive Free / Ejected / Not Ejected, Offline, Online, Hotspot, Backup Done, Saved, iPad Extended / Mirroring / Disconnected, headphones, Throttling, Hot, Storage, Installed), each 373 pt wide; the keyboard bar; every transition recorded frame by frame (open/close, player ↔ clipboard, hover peek, an alert during the peek, alerts in and out with and without music, a warning coming back after plain news, ⌥V over an alert, a long name cut off by another alert, repeated keyboard presses, Reduce Motion, locked and back). An alert's words now fade as the island closes (they vanished in one frame). A long alert name (a hotspot or drive) scrolls with Core Animation: ~0.3% CPU while it scrolls (was ~10%, with dropped frames). YouTube Music in Brave (extension 1.4): on a slow hotspot a song that was loading showed as playing and the music came out silent, because the extension routed it through Brave's audio engine; now the extension only reads a copy of the sound and reports "loading", the island holds the time and rests the bars while a song loads (`samplemusic:loading`), and after reloading the extension the song played with sound and live bars. CPU: ~0.3% idle, ~0.4% with music, ~3% while alerts come and go, ~5% while the island opens and closes (the same as before the day's changes, within a few tenths); 24 MB memory.

### Earlier final test (2026-12-03)

Rechecked 2026-12-03 on the same Mac: all 22 alert kinds played and checked one by one (Charging, Full In, Battery, low Battery, Charged, Low Power, Claude Done / Waiting, drive Free / Ejected / Not Ejected, Offline, Online, Hotspot, backup ring and Done, download ring, iPad Extended / Mirroring / Disconnected, headphones), the open player and clipboard, long names scrolling and ending on their start (start and end frames pixel-identical), factory vs renamed names, number-only names, warnings not cut short, no text overlap between alerts. ~0.3% CPU idle; 34 MB memory (physical footprint, what Activity Monitor shows; peak 35 MB), unchanged after 18 alerts with scrolling names, the open player and clipboard (`ps` RSS reads ~90 MB because it also counts macOS's shared system libraries). The AirPlay maker lookup listens to the network only while a TV connects (stops 3 s after).

First passed 2026-11-30 on a 14" MacBook Pro (M4), macOS 27.2, with Live Music Bars on and off:

- **Closed island:** artwork + music bars in the song's colour (idle bounce when Live Music Bars is off); hover peek after 1 s with scrolling title and artist; corners follow the notch's 10 pt curve
- **Closing:** a click anywhere outside the open island closes it at once; just moving the pointer away closes it after 0.5 s (so a slip doesn't)
- **Closed-island text:** the menu bar's own font (13 pt), white at 246 (a touch brighter than menu bar text, softer than pure white so it doesn't glow on the black); numbers on the right in medium weight, same colour as their symbol; long titles shrink slightly to fit
- **Open island (312 pt):** Siri · ⚙︎ settings · device battery ring · 📋 clipboard · activity rows · player: artwork, title, bars, `elapsed · 4 pt bar · total` (click or drag to seek; the elapsed time follows the pointer while dragging), music-app button · ⏮⏸⏭ (30% song colour, soft glow) · output device; every row on the same edges
- **Alerts** (also a row in the open island) slide in from the edges: charging, low battery, Low Power Mode, non-Apple headphones (AirPods/Beats left to macOS's own popup)
- **Pause for other sound:** videos/calls pause the music (switching back in either order), notification sounds ignored, recording dot gone ~15 s after a pause; **Paused** notice shows the app's icon and its name in its colour (checked on 49 apps; long names shortened); click it to undo
- **Resume hint:** "▶ Resume · Spotify" 10 s after that video's sound closes; click to play
- **Full-screen video:** bare notch, alerts only
- **Downloads:** the browser's icon in a ring that fills (real % for Chrome/Brave/Edge too), size beside it, "42 MB / 100 MB" in the open row, ring closes at the full size, then "Saved ✓ name" — real downloads in Brave, Chrome and Safari
- **Your activities:** `island show/done/clear`, kept across restarts
- **Clipboard history (2026-12-01, replaced search; rechecked 2026-12-02):** text, link, file and image copies listed; clicking a row pastes it ("Pasted → TextEdit"), and ⌘V shows the same; dragging a row into TextEdit drops it ("Dropped → TextEdit"), twice in one opening; a refused drop or one put back on the island does nothing; ⇧⌘3 screenshot on the clipboard as soon as macOS saves it (~6 s); an expired code leaves the list and the clipboard goes back to the newest item; a copy never covers Low Battery; password-manager (concealed) copies skipped; ~0.7% CPU idle, ~100 MB
- **Never stays off by accident; restarts are invisible**
- **Resources (2026-11-30):** ~0.3% CPU idle, ~0.4% open, ~2.4% with music, ~2.8% open with music playing, ~1% downloading; ~30–40 MB memory (never above 43 MB while every feature was exercised)

- **Staying on the notch (2026-12-03):** besides macOS's screen-change notice, the island is placed again once screens have settled (1 s after the last change: closing the lid, docks) and 1 s after waking from sleep, so it can't stay where an old screen was. Tested by moving the island off the notch on purpose: just after a screen change (120 → 60 Hz, which moves nothing else) it was back on the notch within 0.7 s, while the version before this fix stayed off it until the next change; off the notch before sleep, it was back within 1 s of waking. With an iPad as a Sidecar screen (macOS also switched the Mac's own screen from 1352 to 1512 pt wide while it was connected): connecting, switching to Use As Separate Display, and disconnecting each moved the island to the notch's new place, and knocked off 0.35 s after each change it was back within 0.5 s; while mirroring with the iPad as main it hid, as intended. Closing the lid and docks weren't tried
- **Keyboard light (2026-12-03):** ⌥ + brightness up/down moved the backlight one 1/32 step per press, ⌥⇧ a 1/64 step (since 2026-12-07 ⌥⇧ + ☀ is left to macOS: fine screen brightness); the bar updated in place without sliding in again; Displays settings never opened; "Keyboard · 40%" row in the open island

- **Hidden from sharing (2026-12-03):** with a notice showing, a ScreenCaptureKit capture (what Zoom/Meet/Teams use) and `screencapture` both show only the plain notch area; the right-click menu on the open island is hidden too; in a real Chrome screen share (getDisplayMedia, the way Google Meet shares) the shared picture showed an empty notch area with a notice, the open island and its right-click menu; with `./test.sh capture:on` the same notice and menu show (test hook; `capture:off` or a restart hides it again)

- **Independent features (2026-12-03, deadline fixed the same day):** helpers that run too long, ignore the stop request, or leave a child holding their output all gave up after 1.0 s with a 1 s limit while `tmutil`, `lsof` and `system_profiler` returned as before; the keyboard light stepped up and down from its own thread; `./test.sh freeze` held the island 25 s and the watchdog quit it at once after 20 s (running again 23 s after the freeze), music, clipboard button and notices back as before; 32 MB, 0.4% CPU

- **Settings window (2026-12-03):** right-click → Settings… opened it as the active window; clicking Keyboard light keys turned it off and on (saved each time); Peek after set to 1.5 s and back to 1 s from its list; the close button closed it with Island still running. Each option also checked to take effect at once: Hide from screen sharing off showed the notice in a capture and on hid it; Show music off removed the player; Keyboard light keys off let ⌥ + ☀ reach macOS (Displays opened). A delay of 1.2 s set the old way showed as "1.2 seconds" (not "1 second"), and picking 1.5 s from the list replaced it. Forget copies after does the same: 12 hours set by hand showed as "12 hours", and picking 8 hours replaced it. The window also opens over full-screen apps, like the island: with Preview in full screen it appeared on Preview's Space. Window checked in dark mode; its groups use the same light/dark colours as the earlier page, which was checked in both
- **Settings button (2026-12-05):** the gear beside Siri shows on the music page and the clipboard page, same size and line as Siri and 📋; a real click on it closed the island and opened Island Settings.
- **Device battery in the open island (2026-12-05):** tried a small ring (too small to tell the device), then icon + number; now the icon inside a 22 pt ring, no number. The icon is fitted to a 13.5 × 11 pt box so wide ones (AirPods Pro, keyboard) and tall ones (Magic Mouse) all keep clear of the ring. Only the ring is larger: 📋 (15 pt, 18.5 pt tall on screen) and the Siri and Settings tiles (18 pt) stay smaller on purpose. Spacing is even: 14 pt from each edge, 8 pt between Siri and Settings and between the ring and 📋. Played real AirPods Pro, AirPods Max, Magic Mouse 12 (red), keyboard, controller, trackpad, speaker and none; the ring starts at 253 pt, clear of the notch (238.5 pt), and nothing overlaps. The test hook and the real reader share deviceSymbol(kind:name:).
- **Bars and output delay (2026-12-05):** AirPods Pro report 171 ms; by ear, no wait was early and 171 ms / 104 ms late, ~50 ms nearly in sync but then felt late; now ~30 ms. Call mode faked with `./test.sh latency:<ms>`: 300 ms → the bars waited 180 ms within a second, 20 ms → no wait, `latency:real` → back to the usual wait, all without restarting the listener (readings kept flowing). Readings are shown in order even when the wait shrinks, and ones still waiting from before a restart (Live Music Bars off and on, another output) are dropped; checked with `liveoff`/`liveon`. Real call mode not tried (it needs the AirPods microphone).
- **Cheaper while music plays (2026-12-06):** before, three 30 s runs with Spotify playing: 3.07 / 2.50 / 2.53% CPU; after: 2.07 / 2.17 / 2.17%, and 2.13 / 2.27 / 2.27% with the glide fix (about a fifth less). In 15 s samples: bars 126 → 78 (no longer asking Core Animation where each bar is on screen: Island works it out from the glide it gave the bar. A first try that left the start height to Core Animation made the bars jump instead of glide — you noticed them moving faster; `./test.sh glidecheck` showed 0 of 5 bars ever mid-glide, against 4–5 now, worked-out heights within ~0.01 of what's drawn), pointer check 13 → 2 (skipped while the pointer is far below the closed island; reads plain copies of open/lifted), once-a-second jobs 22 → 15 (the headphone delay is re-read when macOS signals a change, plus a safety look every 5 s; the AirPods check runs every second only while Bluetooth headphones are the output, a case was seen, or the island is open, otherwise every 10 s). The check for other apps' sound is unchanged (24 → 25): tested, macOS signals when an app's sound connection appears but not when it starts or stops playing, so it must still ask (8 apps, ~2 ms a second).

- **Throttling alert (2026-12-04):** with a fake thermal signal (`./test.sh hot`, `hot:none`, `hot:critical`; the real state can't be raised safely), orange "Throttling · Claude" named the busiest real app with its icon and its name in the app's colour; a test app looping at 99% CPU was named instead while it ran; "Throttling · Overheating" with no app; red "Hot · Claude" when critical; clicking it opened Activity Monitor. Measured the same as every other alert: 373 pt wide, value ending at 370 pt, full-size text. Tools without an icon of their own (Claude Code's "claude") are skipped
- **Storage alert (2026-12-04):** with fake free-space values (`./test.sh disk:<GB free>[:<GB total>[:<drive name>]]`, then `disk:reset`): the Mac's disk — orange "Storage · 8.4 GB Free" once, nothing more at 7.9 GB, red at 2.1 GB once, nothing more at 1.5 GB; a 2 TB "T7" — orange at 8.4 GB once, nothing at 8 GB, red at 2.5 GB; a 32 GB "SanDisk Ultra" — nothing at 5 GB, orange at 2.9 GB (under 10%), its long name scrolling; same size and text placement as every alert; clicking opened System Settings on Storage. Not tested with a real drive plugged in (none here), so the plug-in alert's orange/red free space and Time Machine being left out are untested. The real disk (287 GB free) never triggers it.
- **Installed alert (2026-12-04):** with a small test app copied into ~/Applications: "Installed · Island Test" with its icon and its name in the icon's blue about 3 s after the copy; after a failed try at the same place (an empty bundle, removed) the real install still showed; putting the same app back at once (an update) and removing it showed nothing. Not tried with the App Store (no install made for a test).
- **Download that arrives finished (2026-12-04):** the Claude app's browser saves a download somewhere else and moves it into Downloads only when done, so there was no in-progress file and no alert at all. Now a new file in Downloads whose download mark (quarantine) is under 2 minutes old says "Saved · name" (no ring: that browser shows its progress nowhere Island can read). Tested: ChatGPT.dmg (521 MB) from chatgpt.com → "Saved · ChatGPT.dmg"; installing it → "Installed · ChatGPT". A file copied into Downloads keeps its old mark, so it says nothing; a file still downloading under its in-progress name (Safari's .download) is left to the ring's own "Saved", never twice.
- **New Wi-Fi network (2026-12-04):** "Online · name" when the Mac joins a different Wi-Fi network, nothing for the same one again; checked with `./test.sh joinwifi:<name>` (a real switch wasn't tried, since it drops the connection)

## Licence

MIT: free to use, change and share, keeping the copyright notice. See [LICENSE](LICENSE).
