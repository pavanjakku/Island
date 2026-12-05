# Island

A Dynamic Island for the MacBook notch, modelled on Apple's own Mac Dynamic Island (MacBook Pro with M5 Pro/Max, October 2026): the home for Siri, music, clipboard history and live activities. Built only with Apple's frameworks (SwiftUI + AppKit + Core Animation). It doesn't repeat what's in the menu bar (NetSpeed, Mac Health).

## How it behaves

| State | When | What you see |
|---|---|---|
| **Idle** | nothing going on | just the black notch; it widens slightly (never hangs lower) when the pointer rests on it for 1 s |
| **Compact** | music playing | wings beside the notch: artwork + a live waveform styled like Apple's own Now Playing bars (5 thin bars in the artwork's colour like iPhone, bass on the left, treble on the right) that moves with the music. Rest the pointer on it (1 s, so passing over it does nothing; change it in the settings window: Peek after) to peek: the island widens to show the song title (left) and artist (right); long titles and every artist name scroll right-to-left in a continuous loop |
| **Download** | a file downloading in Brave/Chrome/Safari/Firefox (in ~/Downloads) | closed island: the browser's icon in a progress ring (the ring shows the %) + the size downloaded so far, both in the browser's colour (Brave and Chrome report their % only to Finder, which the island now reads too; they show "Downloading…" until they name the file at the end, because the real name isn't known before then); open island: a row with name, a progress bar in that colour and the size on the right (e.g. `42 MB / 100 MB`); "Saved ✓ name" when done |
| **Copy / backup** | a Finder copy that takes more than a second (to or from a drive, or into your home folder; copies inside one disk are instant clones and show nothing) · a Time Machine backup | closed island: a blue copy (or green Time Machine) icon in a ring that fills + the %; open island: a row "Copying bigfile.bin" (or "Copying 3 items") / "Backing Up" with a bar; then "Copied · T7" (where it went) when a copy took more than 2 s, and "Backup · Done" when a backup finishes. Time Machine is checked every 10 minutes, every 5 s while it runs; nothing shows if no backup disk is set |
| **Your activity** | `island show "Title" 45` from Terminal or a Shortcut | closed island: ring + %; open island: a row with progress; `island done "…"` shows ✓ and removes it |
| **Notice** | charger in/out ("Charging · 62%", "Battery · 99%") · fully charged ("Charged · 100%", once each time you plug in: left on the charger, macOS lets the battery slip to 99% and tops it up again, which no longer repeats the alert) · low battery 20/10/5% ("Battery · 20%" in red) · Low Power Mode on/off ("Low Power · On" in yellow / "Low Power · Off") · another screen connected, switched or gone ("iPad · Extended", "iPad · Mirroring", "iPad · Disconnected"; Sidecar shows as iPad, AirPlay TVs and monitors by their name; only in the wings, and not while mirroring, when the iPad is the main screen and the island hides) · non-Apple Bluetooth headphones connected (with battery; AirPods/Beats are left to macOS's own popup) · music paused because headphones disconnected · **Claude Code** finished ("Claude · Done") or waiting for you ("Claude · Needs You", orange; click it to go to that terminal or the Claude app; nothing shows while that app is already in front — see *Claude Code alerts* below) · **drives**: "T7 · 412 GB Free" when one is plugged in, "Ejected" after ejecting, "Not Ejected" in orange (with a warning drive icon) if pulled out without ejecting, since a file being saved may be incomplete (disk images and network shares are left out) · **network**: "Offline · No Internet" once it has been down 4 s (not just after waking), "Online · Home Wi-Fi" after that (the network's name; "Online · Wi-Fi" if Location access is off), "Online · Home Wi-Fi" too when the Mac joins a different Wi-Fi network than the last one (not at launch, not for the same network again after sleep or a drop, and not without Location access, since then networks can't be told apart), "Hotspot · Pavan's iPhone" when the Mac joins an iPhone's hotspot · **charging**: "Full In · 1 h 25 min" once macOS knows (within 5 minutes of plugging in), "Charging · Paused 80%" when macOS holds the charge (Optimized Charging, a charge limit) for a minute after you plug in (not when Island starts while the Mac is already plugged in) | shown in the closed island for a few seconds, iPhone-style: icon + label left of the camera, value right of it (every alert is the same size, 104 pt a side; every label starts at the same place and text is never shrunk: the wording is short enough to fit. A long drive, screen or network name only loses junk that's never part of the real name (underscores, a Wi-Fi band like "5GHz", a code tacked on with "-" or "_" like "A1B2" or "8472", anything in brackets after the name): "TP-Link_5GHz_A1B2" → "TP-Link", "ATT-WIFI-8472" → "ATT-WIFI". Real words are never dropped or guessed at, and a name that's only numbers ("2024_12_02", "0001-0002-0003-0004") is kept exactly as it is. A name still too long scrolls instead of ending in "…", the way Apple Music scrolls a long song title: it rests on its start, glides left (35 pt a second) with a copy following a gap behind, and comes to rest on its start again, so it never stops on a cut-off piece; the right edge fades where more text is hidden, the left edge only while it moves, and the alert stays up until it has gone round once, then 1.5 s more (about 6.5 s for "Thunderstormers") ("Thunderstormers", "Starbucks Coffee Guest WiFi"). A drive or screen whose name is too long shows its maker and what it is instead, read from the device itself, never guessed from the name: a drive's vendor and whether it's an SSD or SD card ("Samsung SSD", "LaCie SSD", "Canon SD Card"), a monitor's EDID maker code ("Dell Display", "LG Display"), an AirPlay TV's maker as it announces itself on the network ("TCL TV" for a TV named "Thunderstormers"; needs Local Network access, asked once). It scrolls like any long name when wider than the wing. The maker only stands in for a name the device came with (one that has the maker's name or the model in it, like "Samsung 7 Series (55)" or "[LG] webOS TV OLED55C2"); a drive or TV you renamed ("Thunderstormers", "Pavan's Living Room") always shows your name, scrolling when long. Monitors can't be renamed, so a long monitor name always becomes its maker ("Dell Display"). Names that fit ("T7", "Bedroom") show as you named them; with no known maker, your name scrolls. Other alerts' text is unchanged. Download file names ("Saved · …") are left as they were. A name that fits is never changed); both slide in from the edges and fade in, and when the alert goes they fade as the island closes, together, the same for every alert. A new alert replaces the old one without the two texts overlapping. Warnings (low battery, "Not Ejected", "Claude · Needs You") are never cut short by background news (a copy, download or backup done, `island done`, a drive, the network, a screen): that news waits and shows once the warning has gone. A Claude Code alert that arrives while another alert is up (say "Saved · …") waits for that one to go, then shows. While the island is open the alert shows as a row under Siri and 📋 |
| **Keyboard light** | **⌥ + ☀ brightness keys** (F1 lower, F2 higher) | sets the keyboard backlight (this MacBook Pro has no backlight keys of its own) in 1/32 steps; **⌥⇧** for half steps. The wings show "Keyboard" and a slim level bar; more presses move the bar in place and it stays 1.5 s after the last; in the open island it's a row with the % ("Keyboard · 40%"). Uses macOS's own keyboard-brightness service (the one Control Center's slider uses), so auto-brightness and idle dimming keep working as before. Island takes only those two keys with ⌥ (they'd open Displays settings otherwise) and needs the Accessibility permission it already has. It never covers a warning. In a bright room macOS keeps the light off whatever the level |
| **Expanded** | **click** the island | Siri · 📋 clipboard · music: artwork, title, artist and live bars; `elapsed ━━●── total` progress line (slim bar in the artwork colour with a soft light sweep and breathing playhead — click or drag it to jump in the song); music app icon at the left (click: opens Spotify / Apple Music) · ⏮ ⏯ ⏭ centred · output device at the right (AirPods, speakers… click to switch). Closes when the pointer leaves. With no music app running it's just Siri and 📋, level with the menu bar (plus any downloads or activities) |
| **Clipboard** | 📋 in the open island, or **⌥V** anywhere | the last 8 things you copied (3 show; scroll for the rest) — text, links, files (with their icon) and images (small preview), each with a small badge of the app it came from and how long ago. **Click** a row to paste it into the app you're typing in (with formatting, full text, original image; "Pasted" shows in the wings); **⌥-click** pastes plain text only. Pasting needs Accessibility permission (System Settings → Privacy & Security → Accessibility → Island); without it, a click just copies ("⌘V to paste"). Point at a row and its time turns into buttons: **📌 pin** (up to 5 stay at the top, never pushed out or forgotten), **↗ open** (links open in the browser, files are shown in Finder) and **✕ remove** (if it was on the clipboard, the newest item left takes its place, so ⌘V always pastes the most recent thing in the list; the same when a screenshot, code or old copy runs out of time). Copying anything shows "Copied", a short preview and the icon of the app you copied from in the wings; click it to open the list. **Screenshots** saved as files (Desktop, or wherever the Screenshot app saves them) are added to the list and put on the clipboard ("Copied · Screenshot", so ⌘V pastes it right away; macOS writes the file once its preview thumbnail goes, about 5 s, or straight away if you swipe the thumbnail aside or turn off "Show Floating Thumbnail" in ⇧⌘5 → Options): click pastes the picture, ↗ shows the file in Finder; the file stays where macOS saved it. With a second screen (an iPad with Sidecar, a monitor), ⇧⌘3 saves one picture per screen: the rows say which ("Screenshot · Mac", "Screenshot · iPad"), and the Mac screen's is the one on top and on the clipboard. Screenshots leave the list (and the clipboard, if still on it) within 5 minutes, and only the 4 newest are kept; pin one to keep it. **Drag** a row out into Mail, Finder, Messages… (text, link, file, picture); the wings say where it came from and went (the source app's icon with "Dropped", then "→ Notes") — only when the app really takes it. Text lands only where an app accepts text (a text field, message box, document), as with any Mac drag. A copied picture also goes as a PNG file, so apps that only take dropped files (Claude, Slack, web upload boxes, Finder) take it too; that file sits in Island's private temp folder and is deleted two minutes after the drop. Clicking a row, or pressing ⌘V anywhere, says where it came from and went: the source app's icon with "Pasted", then "→ TextEdit" with its icon, as large as "Pasted" (the arrow is left out when a long name needs the room); Island watches only for ⌘V (needs the same Accessibility permission) and ignores every other key; password fields hide keys from all apps, so those pastes never show. **Colour codes** (`#FF6A00`, `rgb(…)`, `hsl(…)`) show a swatch. **Links** lose their tracking junk (`utm_…`, `fbclid`, YouTube/Spotify `si`, X `s`/`t`…) as soon as you copy them ("Clean Link"), so ⌘V pastes the clean link. **One-time codes, card numbers and IBANs** leave the list and the clipboard within about a minute; cards and IBANs show hidden ("Card •••• 4242"). **iPhone/iPad copies** (Universal Clipboard) show with a phone badge. ⌥V opens the list for 6 s without the pointer on it (⌥V again closes it); it takes ⌥V from other apps, which on a US keyboard types "√". Kept in memory only, never saved to disk (except that brief file while a picture is dragged), so it starts empty after a restart. Copies marked secret or temporary, and anything copied while a password app is in front (Passwords, Keychain Access, 1Password, Bitwarden…), are never kept. "Copied" never covers an alert (Paused, Resume, Low Battery…) and doesn't show during full-screen video. Right-click the list → **Clear History** (greyed out when the list is empty) · **Forget copies after** 15 minutes / 1 hour / 8 hours (default 8 hours; pinned ones stay) is in the settings window |

Right-click the **open** island (click it first; a right-click on the closed island does nothing) for one item: on the main page **Settings…** (the settings window, where every option lives), on the clipboard page **Clear History**. Turning Live Music Bars off there stops listening to the music (bars loop a lively idle animation instead); the video check below still works.

**Settings…** (right-click the open island on its main page) opens Island's own settings window. Every change is used at once: **Music** — Show music, Live music bars, Peek after (0.5 / 1 / 1.5 / 2 s); **Clipboard** — Forget copies after (15 min / 1 h / 8 h), Clear History (asks first); **More** — Keyboard light keys (off: ⌥ + ☀ opens Displays settings again, as macOS does), Hide from screen sharing (the window itself too); **Island** — Turn Off… (asks first). The pause options aren't in it. Close it with its close button (Island never becomes the front app, so Esc and ⌘W go to the app you're in); Island keeps running. (An add-on page in System Settings was tried first and dropped: macOS 27 shows such pages only on the first visit after Settings opens and blank on every return.)

### Turned it off? Turn it back on

**Turn Off…** in the settings window keeps it off, even after restarting the Mac, until you turn it on again in **Terminal**:

```bash
"$HOME/Claude Projects/Island/enable.sh"
```

It appears straight away and starts at every login again. If the project folder is ever gone, these two commands do the same:

```bash
launchctl enable gui/$(id -u)/local.island.notch
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.island.notch.plist
```

To turn it off from Terminal instead: `"$HOME/Claude Projects/Island/disable.sh"` (nothing is deleted).

Shorter: in any Terminal window, `island on` / `island off` / `island status` (see the Terminal shortcuts in `~/Claude Projects/README.md`).

**Full-screen video:** when the app in front is full screen and playing sound (Stremio, a browser video…), the island keeps to the bare notch — no music or download wings, no hover peek. Alerts still show.

**Resume hint:** when the video the island paused your music for closes its sound (it ended, you closed it, or it's paused a while — Stremio turns its sound off then), after 10 quiet seconds the island offers **▶ Resume · Spotify** for 6 s. Click it to play; it never starts the music by itself.

**Auto-pause (always on):** when Bluetooth headphones disconnect while Spotify/Apple Music plays (e.g. AirPods move to the iPhone) and macOS falls back to the speakers, the music pauses, like iPhone. Switching output yourself (Control Centre, Sound settings or the island’s output button) doesn’t pause — it only pauses when the headphones are no longer connected to the Mac.

**Pause for other sound (always on):** when another app starts playing sound (Stremio, a video in Brave/Chrome/Safari, QuickTime, IINA, VLC, a call…) for about 2 s, Spotify/Apple Music pauses, like iPhone, and the island shows **Paused** on the left and the app's name in its own colour with its icon on the right (e.g. purple *Stremio* + icon). It never starts the music again by itself; press play when you want it back — or, if the pause was a mistake, **click the Paused notice** (it shows for 4 s) and the music plays again and stays on over that video until you really pause the video. Pause the video and switch back and forth: the music pauses again when the video resumes, in whichever order you press things, as long as the music is started within about 15 s of the video being paused or resumed. If you start the music over a video that has kept playing longer than that, it's left alone until the video is paused. Notification and alert sounds don't count: while music plays and another app opens its sound, Island briefly measures that app's loudness (same "System Audio Recording Only" permission as the bars; only a loudness number, nothing kept) and pauses only for continuous sound. How long it listens: about 2–3 s when a sound starts, at most 15 s after it pauses the music (to catch a quick pause → resume), and, with **Live Music Bars** off, at most 8 s after you press play — so macOS's recording dot goes away within about 15 s. (With Live Music Bars on, the dot is also on whenever music plays, because the bars listen to it.) If you watch a browser video for a while, then pause it, resume it, and only then press play, the music may not pause; press play before resuming instead. Stremio shuts its sound off when a video stays paused for a few seconds, and then the order doesn't matter.

**One feature can't stop the others.** Slow work runs off the main thread, each feature on its own (music scripts, the music bars, the clipboard from iPhone, Time Machine, downloads, Bluetooth details, the keyboard light), so a hung Spotify, disk or service only holds up its own feature. The helper programs Island asks (`tmutil`, `lsof`, `system_profiler`) are given a deadline (20 s, 5 s, 15 s): past it Island stops waiting and force-stops them, even one stuck on a lost network drive or whose own child keeps its output open, and that check just tries again later. The keyboard-light keys are decided from the key alone and the brightness service is asked in the background, so your media keys are never held up. And if anything still freezes the island for 20 s, a watchdog quits it and macOS starts it again at once (`watchdog.log` in Island.noindex says when); a crash restarts it the same way. Time asleep doesn't count.

**Hidden from screen sharing.** The island never shows in screen shares, recordings or screenshots (Zoom, Meet, Teams, FaceTime, QuickTime, ⇧⌘3/⇧⌘5…): the people you share with see the plain notch area. Its menus (right-click, output device) are hidden too, the moment they open. That includes your own screenshots. One thing still shows: the picture under the pointer while you drag a clipboard row out, which macOS draws where no app can hide it (Island's own window for it accepts the "don't share" flag, but macOS still draws the picture).

## What Apple's version does that this can't

- **Answer phone calls** and **accept incoming AirDrop requests**: macOS keeps these private to Apple's apps.
- **Other apps' Live Activities**: there's no public way for an app like this to receive them.
- **Siri inside the island**: the Siri button opens Siri instead.

**App icons stay current by themselves.** Every app icon on the island (the player's Spotify/Music icon, the app badges on clipboard rows and notices, download rings) comes from one store that Island empties whenever an app is installed, updated or removed in /Applications or ~/Applications, and when the icon style changes (Light / Dark / Tinted). Everything then redraws with the current icon, about 2 s after an install or update finishes; a newly installed app's icon shows without restarting Island.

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

## Permissions (asked once)

- **Automation → Spotify / Music**: to read the song and use the buttons
- **System Audio Recording Only**: so the bars follow the music. Island taps only Spotify/Music's audio (Core Audio process tap, timed from the built-in speakers, nothing played), measures 5 frequency bands ~30×/s and throws the sound away — nothing is recorded or saved. No screen capture. Without it, or with **Live Music Bars** off, the bars loop an idle animation. (macOS shows its purple recording dot while music plays.)
- **Downloads folder**: to show download progress
- **Location**: only so macOS reveals the Wi-Fi network's name for "Online · Home Wi-Fi" (and to tell when you join a different network) (macOS hides it from apps without Location access); Island never looks up where you are. Without it the notice says "Online · Wi-Fi"

Thanks to the fixed signing certificate, permissions survive rebuilds. If a permission ever gets stuck (e.g. after moving the app), run `tccutil reset AudioCapture local.island.notch` and allow again when a song plays.

## Notes

- Music: Spotify and Apple Music only (recent macOS blocks reading browser/YouTube playback). Updates come from the players' own announcements, not constant polling.
- CPU (measured 2026-11-30): ~0.3% idle, ~0.4% with the island open, ~2.4% with music and Live Music Bars on, ~2.8% with the player open while music plays, ~1% during a download. ~30–40 MB memory. The elapsed time ticks in its own Core Animation text layer and the player is polled every 4 s while open, so SwiftUI doesn't re-lay out the island every second. Everything that moves (bars, progress bar sweep and playhead, download rings, spinners) is Core Animation, so the GPU animates it without redrawing the island.
- **AirPods automatic switching:** while the live bars listen, macOS treats the AirPods as busy, so they won't switch to the iPhone automatically during Mac music — tap **Move to iPhone** on the iPhone (or turn **Live music bars** off in the settings window). ScreenCaptureKit avoided this but was removed because it keeps a screen capture running.
- Bars: decibel scale in a moving 24 dB window per band plus a beat kick; every set of bars on screen is driven, so quick hovers/open-close can't freeze them. The audio listener reconnects itself after 6 s of silence while music plays (Spotify restart, sleep/wake).
- Downloads idle for 30 s (paused Safari downloads, a crashed browser's leftovers) are hidden.
- Only on a screen with a notch; hides on displays without one, while the screen saver runs, when the Mac is locked or the display sleeps — and then stops all listening too, so the recording dot goes off (it checks every second that you're still away, in case macOS misses telling it).
- Drawn at the highest window level because macOS 27 tints anything lower. The window is click-through except where the island is.
- With a very full menu bar, macOS may place status icons right beside the notch; the compact wings (~54 pt) can cover part of one while an activity shows. macOS doesn't reveal status-icon positions without Accessibility permission.
- **What Island keeps on disk:** only settings (Live Music Bars, Show Music, how long copies are kept, the keyboard light level, your own activity from `island show` for up to 10 minutes) and, in Island.noindex, `status.txt` (a one-line test status, no clip content) and `watchdog.log` (a line per watchdog restart). The clipboard history lives in memory only (a dragged picture sits in a private temp folder for 2 minutes). Spotify artwork is downloaded without any disk cache or cookies (since 2026-12-03; the old 14 MB cache in ~/Library/Caches/local.island.notch was cleared), so nothing records what you've played.

## Commands

```bash
./build.sh      # rebuild + restart after editing main.swift
./enable.sh     # turn on (now and at login)
./disable.sh    # turn off (now and at login); nothing deleted
./uninstall.sh  # remove completely
./test.sh <state>   # expand, collapse, clipboard, tap:clip<N>, close, status, audioapps, stall, lowpower, headphonesgone, play, liveoff, liveon,
                    # download, downloadunknown, nodownload,
                    # charging, unplug, low, full, headphones, reset,
                    # claudedone, claudeneeds, drivemount, driveeject, driveyank, nowoke, net:<0|1>:<hotspot 0|1>,
                    # backup:<0-100>|backup:done, power:<%>:<onAC>:<charging>:<min to full>, pluggedlongago,
                    # iconof:<app path>, refreshicons
```

Installed copy: `~/Library/Application Support/Island.noindex/Island.app` (`.noindex` keeps it out of Spotlight, like a system component)
Service: `~/Library/LaunchAgents/local.island.notch.plist`

## Final test (2026-12-03, v3.0 — final)

Rechecked 2026-12-03 on the same Mac: all 22 alert kinds played and checked one by one (Charging, Full In, Battery, low Battery, Charged, Low Power, Claude Done / Needs You, drive Free / Ejected / Not Ejected, Offline, Online, Hotspot, backup ring and Done, download ring, iPad Extended / Mirroring / Disconnected, headphones), the open player and clipboard, long names scrolling and ending on their start (start and end frames pixel-identical), factory vs renamed names, number-only names, warnings not cut short, no text overlap between alerts. ~0.3% CPU idle; 34 MB memory (physical footprint, what Activity Monitor shows; peak 35 MB), unchanged after 18 alerts with scrolling names, the open player and clipboard (`ps` RSS reads ~90 MB because it also counts macOS's shared system libraries). The AirPlay maker lookup listens to the network only while a TV connects (stops 3 s after).

First passed 2026-11-30 on a 14" MacBook Pro (M4), macOS 27.2, with Live Music Bars on and off:

- **Closed island:** artwork + music bars in the song's colour (idle bounce when Live Music Bars is off); hover peek after 1 s with scrolling title and artist; corners follow the notch's 10 pt curve
- **Closing:** a click anywhere outside the open island closes it at once; just moving the pointer away closes it after 0.5 s (so a slip doesn't)
- **Closed-island text:** the menu bar's own font (13 pt), white at 246 (a touch brighter than menu bar text, softer than pure white so it doesn't glow on the black); numbers on the right in medium weight, same colour as their symbol; long titles shrink slightly to fit
- **Open island (312 pt):** Siri · 📋 clipboard · activity rows · player: artwork, title, bars, `elapsed · 4 pt bar · total` (click or drag to seek; the elapsed time follows the pointer while dragging), music-app button · ⏮⏸⏭ (30% song colour, soft glow) · output device; every row on the same edges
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
- **Keyboard light (2026-12-03):** ⌥ + brightness up/down moved the backlight one 1/32 step per press, ⌥⇧ a 1/64 step; the bar updated in place without sliding in again; Displays settings never opened; "Keyboard · 40%" row in the open island

- **Hidden from sharing (2026-12-03):** with a notice showing, a ScreenCaptureKit capture (what Zoom/Meet/Teams use) and `screencapture` both show only the plain notch area; the right-click menu on the open island is hidden too; in a real Chrome screen share (getDisplayMedia, the way Google Meet shares) the shared picture showed an empty notch area with a notice, the open island and its right-click menu; with `./test.sh capture:on` the same notice and menu show (test hook; `capture:off` or a restart hides it again)

- **Independent features (2026-12-03, deadline fixed the same day):** helpers that run too long, ignore the stop request, or leave a child holding their output all gave up after 1.0 s with a 1 s limit while `tmutil`, `lsof` and `system_profiler` returned as before; the keyboard light stepped up and down from its own thread; `./test.sh freeze` held the island 25 s and the watchdog quit it at once after 20 s (running again 23 s after the freeze), music, clipboard button and notices back as before; 32 MB, 0.4% CPU

- **Settings window (2026-12-03):** right-click → Settings… opened it as the active window; clicking Keyboard light keys turned it off and on (saved each time); Peek after set to 1.5 s and back to 1 s from its list; the close button closed it with Island still running. Each option also checked to take effect at once: Hide from screen sharing off showed the notice in a capture and on hid it; Show music off removed the player; Keyboard light keys off let ⌥ + ☀ reach macOS (Displays opened). A delay of 1.2 s set the old way showed as "1.2 seconds" (not "1 second"), and picking 1.5 s from the list replaced it. Forget copies after does the same: 12 hours set by hand showed as "12 hours", and picking 8 hours replaced it. The window also opens over full-screen apps, like the island: with Preview in full screen it appeared on Preview's Space. Window checked in dark mode; its groups use the same light/dark colours as the earlier page, which was checked in both

## Signing

Built with the self-signed **Claude Projects Code Signing** certificate (login keychain), so the app's identity stays the same across rebuilds and macOS keeps its permissions. Without the certificate, `build.sh` falls back to ad-hoc signing.
