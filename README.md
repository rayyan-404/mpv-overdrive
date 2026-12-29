# mpv OVERDRIVE!

Custom mpv Lua UI overhaul: frosted pill bars, live settings drawer, Anime4K/ArtCNN shader presets, Matugen theming, bookmarks, and OSD pills.

---

## Showcase

### Playback HUD
![Main HUD](screenshots/hud.png)

### Overdrive Drawer
![Overdrive Drawer](screenshots/menu.png)

### Live Matugen Wallpaper Sync
![Matugen Theme](screenshots/matugen.png)

### Keybinding Cheatsheet (`k`)
![Keybinds Cheatsheet](screenshots/keybinds-cheatsheet.png)

### About Overdrive (`V1.1.0-HotSnow`)
![About Overdrive](screenshots/about.png)

---

## Features

### Interface & Feedback
- **Pure-Vector UI (`\p1`):** Crisp resolution-independent icons, floating rounded drawers, interactive seekbar with chapter markers, and dynamic status pills — zero external icon fonts required.
- **Frosted Pill Bars (`top_bar_ui.lua`, `bottom_bar_ui.lua`):** Translucent top and bottom bars with hover scaling, soft border rings, per-preset speed hover highlights, and hover/drag scaling on the volume knob.
- **Overdrive Drawer (`menus_ui.lua`):** Smooth pill hover glow, capsule-accurate submenu hitboxes, and unified settings navigation.
- **Dynamic OSD Pills (`osd_pills.lua`):** Top-center feedback pills with Play/Pause vector icons, progressive volume waves, pure-red boost alert above `100%`, diagonal slash indicators for muted/off states, and smooth fade/nudge track-list transitions with unified seek/status hold timing.
- **Playback & Clock Card (`osd_info.lua`):** Flash (`t`) or pin (`T`) a floating card showing elapsed/remaining time, system clock, and exact finish timestamp.
- **Live Clock (`Live-clock.lua`):** Toggleable on-screen clock overlaid above other HUD elements (`z = 20`), starting at size `32` with cycleable font sizes.
- **Interactive Cheatsheet (`cheatsheet_ui.lua`):** Press `k` for a scrollable, categorized keybinding guide with mouse-wheel and arrow-key navigation.

### Video, Audio & Navigation
- **GLSL Shader & Hardware Acceleration Suite:** One-click switching between **Anime4K**, **ArtCNN**, and **Cinema Clean** shaders alongside **Vulkan / VAAPI / NVDEC** hardware decoding.
- **Complete Subtitle & Audio Controls:** Live system font picker, bold/size/position/color/edge styling, delay steppers, stereo downmix, loudness normalization, and dynamic range compression.
- **Screenshot Studio & Scene Bookmarks:** Built-in scrub bar, frame-by-frame stepping, customizable jump intervals, and persistent named scene bookmarks.
- **Directory Playlist Browser & DMenu:** Navigate local folders directly inside the playlist drawer, autoload sibling media (`autoload.lua`), and safely move watched files to Trash.

### Theming & About Screen
- **Live Matugen Sync:** Toggleable Material You theming inside **Tools** (`~/.config/matugen/generated/mpv.json`) that updates the entire UI automatically when your wallpaper changes.
- **V1.1.0-HotSnow Easter Egg & Update Check:** Click and hold `[ mpv ] OVERDRIVE!` for 3 seconds to charge up the 14-slice solar gradient bar, trigger an Overdrive warcry, and unlock the About screen — wired directly to [`rayyan-404/mpv-overdrive`](https://github.com/rayyan-404/mpv-overdrive), [`github.com/rayyan-404`](https://github.com/rayyan-404), and an async `curl` check against GitHub Releases.

---

## Keybindings

| Key | Action |
| :--- | :--- |
| `Right Click` / `Ctrl + m` | Toggle Overdrive Drawer |
| `k` | Open Interactive Cheatsheet |
| `Shift + p` / `Ctrl + c` | Open Playlist / Chapters Menu |
| `Ctrl + b` | Open Bookmarks Drawer |
| `w` / `s` | Volume `+10%` / `-10%` (red boost alert above `100%`) |
| `a` / `d` | Seek `-10s` / `+10s` |
| `Left` / `Right` | Fine Seek `-3s` / `+3s` |
| `t` / `T` | Flash / Pin Playback & Clock Card |
| `Ctrl + t` / `Ctrl + Shift + t` | Toggle Live Clock / Cycle Font Size |
| `c` | Toggle Subtitles |
| `v` / `Shift + v` | Cycle Subtitles Forward / Backward (OSD Pill) |
| `n` / `Shift + n` | Cycle Audio Track Forward / Backward (OSD Pill) |
| `Shift + c` / `Shift + m` | Open Subtitle / Audio Tracks Drawer |
| `Ctrl + s` | Capture PNG Screenshot |

---

## Installation

1. Back up your existing configuration:
   `mv ~/.config/mpv ~/.config/mpv.bak`
2. Clone **mpv-overdrive**:
   `git clone https://github.com/rayyan-404/mpv-overdrive.git ~/.config/mpv`

> **Optional Tools:**
> - **Update checks & links (Linux):** `curl` (async GitHub Releases check) and `xdg-open` (opening repo/profile links and local folders).
> - **Live wallpaper theming:** Enable `[templates.mpv]` in `~/.config/matugen/config.toml` outputting to `~/.config/matugen/generated/mpv.json`, then toggle **Matugen Theme** in **Tools**.
