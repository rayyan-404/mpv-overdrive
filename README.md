# mpv OVERDRIVE!

High-speed, minimal design, pure-vector HUD and control suite for `mpv`.

---

## Showcase

### Playback HUD
![Main HUD](screenshots/hud.png)

### Overdrive Drawer & Live Matugen Theme

| Overdrive Drawer | Live Matugen Wallpaper Sync |
| :---: | :---: |
| ![Overdrive Drawer](screenshots/menu.png) | ![Matugen Theme](screenshots/matugen.png) |

### Interactive Cheatsheet & About (`V1.0.0-Plumcake`)

| Keybinding Cheatsheet (`k`) | About Overdrive |
| :---: | :---: |
| ![Keybinds Cheatsheet](screenshots/keybinds%20cheatsheet.png) | ![About Overdrive](screenshots/about.png) |

---

## Features

### Interface & Feedback
- **144Hz Pure-Vector UI (`\p1`):** Crisp resolution-independent icons, floating rounded drawers, interactive seekbar with chapter markers, and dynamic status pills — zero external icon fonts required.
- **Dynamic OSD Pills (`osd_pills.lua`):** Top-center feedback pills with progressive volume waves, pure-red boost alert above `100%`, and diagonal slash indicators for muted/off states.
- **Playback & Clock Card (`osd_info.lua`):** Flash (`t`) or pin (`T`) a floating card showing elapsed/remaining time, system clock, and exact finish timestamp.
- **Interactive Cheatsheet (`cheatsheet_ui.lua`):** Press `k` for a scrollable, categorized keybinding guide with mouse-wheel and arrow-key navigation.

### Video, Audio & Navigation
- **GLSL Shader & Hardware Acceleration Suite:** One-click switching between **Anime4K**, **ArtCNN**, and **Cinema Clean** shaders alongside **Vulkan / VAAPI / NVDEC** hardware decoding.
- **Complete Subtitle & Audio Controls:** Live system font picker, bold/size/position/color/edge styling, delay steppers, stereo downmix, loudness normalization, and dynamic range compression.
- **Screenshot Studio & Scene Bookmarks:** Built-in scrub bar, frame-by-frame stepping, customizable jump intervals, and persistent named scene bookmarks.
- **Directory Playlist Browser & DMenu:** Navigate local folders directly inside the playlist drawer, autoload sibling media (`autoload.lua`), and safely move watched files to Trash.

### Theming & Easter Egg
- **Live Matugen Sync:** Toggleable Material You theming inside **Tools** (`~/.config/matugen/generated/mpv.json`) that updates the entire UI automatically when your wallpaper changes.
- **V1.0.0-Plumcake Easter Egg:** Click and hold `[ mpv ] OVERDRIVE!` for 3 seconds to charge up the 14-slice solar gradient bar, trigger an Overdrive warcry, and unlock the About screen.

---

## Keybindings

| Key | Action |
| :--- | :--- |
| `Right Click` / `M` | Toggle Overdrive Drawer |
| `k` | Open Interactive Cheatsheet |
| `Shift + p` / `Shift + c` | Open Playlist / Chapters Menu |
| `w` / `s` | Volume `+10%` / `-10%` (red boost alert above `100%`) |
| `a` / `d` | Seek `-10s` / `+10s` |
| `Left` / `Right` | Fine Seek `-5s` / `+5s` |
| `t` / `T` | Flash / Pin Playback & Clock Card |
| `c` / `n` | Toggle Subtitles / Cycle Audio Track |
| `Ctrl + s` | Capture PNG Screenshot |

## keybinds Cheatsheet

![Hotkey Cheatsheet](screenshots/keybinds-cheatsheet.png)

---

## Installation

1. Back up your existing configuration:
   `mv ~/.config/mpv ~/.config/mpv.bak`
2. Clone **mpv-overdrive**:
   `git clone https://github.com/rayyan-404/mpv-overdrive.git ~/.config/mpv`

> **Optional:** To use live wallpaper theming, enable `[templates.mpv]` in `~/.config/matugen/config.toml` outputting to `~/.config/matugen/generated/mpv.json`, then toggle **Matugen Theme** in **Tools**.

