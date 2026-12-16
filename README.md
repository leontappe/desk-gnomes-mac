# Desk Gnomes for macOS

A native macOS app for [desk-gnomes](https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald)
character packs: small pixel characters live on your desktop. They walk along the bottom of the screen
and over the tops of your windows, ride along when you move a window, climb up the screen edges, hang
from the menu bar and fall back down. They also play their actions (smoke, laptop, guitar, Bosseln, …)
and now and then say something. You can drag them around and throw them.

The app reads the same pack format as desk-gnomes (`pack.toml`, `actions.toml`, `sayings.toml`,
`skins/<name>/skin.toml` + `sheet.png`) from the same place, `~/.config/desk-gnomes/packs/`. It has no
character art of its own.

## Install (no terminal needed)

1. Download `DeskGnomes-<version>.zip` from the
   [latest release](https://gitlab.mittwald.it/ltappe/desk-gnomes-mac/-/releases) and double-click it.
2. Drag **Desk Gnomes** into your **Applications** folder.
3. Open it. The app is not notarized by Apple, so macOS refuses the first start:
   - Click **Done** in the warning.
   - Open **System Settings → Privacy & Security**, scroll down to
     *“Desk Gnomes” was blocked to protect your Mac* and click **Open Anyway**, then confirm.
   - You only need to do this once.
4. Download the character pack: on
   [desk-gnomes-mittwald](https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald) click
   **Code → Download source code → zip**
   ([direct link](https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald/-/archive/master/desk-gnomes-mittwald-master.zip)).
5. On first start the app asks for a pack: click **Install Pack…** and choose the downloaded `.zip`.

The app lives in the menu bar (the waving figure icon). It has no Dock icon.

## Menu bar

| Item | What it does |
|---|---|
| Characters | Tick who is on the desktop; Show All, Random 5, Hide All |
| Play Action | All gnomes play an action now |
| Say Something | A random gnome says one of its sayings |
| Speech Bubbles | Sayings on/off |
| Click Through Gnomes | Gnomes ignore the mouse, so they never get in the way of clicks |
| Pause and Hide | Hide all gnomes until you untick it |
| Install Character Pack… | Install a pack folder or `.zip`; installing again updates it |
| Show Packs Folder | Opens `~/.config/desk-gnomes/packs` |
| Open at Login | Start automatically (the app must be in Applications) |

With the mouse: click a gnome to make it talk (or wave), drag it to pick it up, let go while moving to throw it.

## Behaviour

- Standing surfaces are the bottom of each screen (above the Dock) and the visible top edges of other
  apps' windows. Window positions are read with `CGWindowListCopyWindowInfo`, which needs no extra
  permission.
- At the end of a window top a gnome walks off and falls, peeks over the edge (`when = "edge"`
  actions) or turns around. Where another window covers the edge it turns around.
- At a screen edge it may climb up (`climb`), hang below the menu bar (`hang`) and drop.
  Where a neighbouring screen continues at floor height, gnomes walk over and drop to its floor.
- Actions: an extra is picked by its `weight` in `skin.toml`; that is what `[cast]` in `actions.toml`
  turns into. `when = "idle"` extras play while standing, `when = "walk"` while walking. Side-view
  actions (`view = "side"` in `actions.toml`) are mirrored when the gnome faces left. A `prop` of kind
  `ball` rolls off at its release frame.
- Sayings from `sayings.toml` (`all` + the character's list) appear every one to three minutes.
- `packs = [...]` in `~/.config/desk-gnomes/config.toml` limits the loaded packs, as in desk-gnomes.

## Command line

```sh
DeskGnomes --pack ~/src/desk-gnomes-mittwald --count 8   # load a pack folder directly, show 8 characters
DeskGnomes --extra bosseln                               # everyone plays an action once landed
DeskGnomes --install-pack ~/Downloads/pack.zip           # install a pack and exit
DESK_GNOMES_DEBUG=1 DeskGnomes                           # print gnome states every 2 s
```

The binary inside the app is `/Applications/Desk Gnomes.app/Contents/MacOS/DeskGnomes`.

## Build

Requires Xcode (or the Command Line Tools) with Swift 5.9+; runs on macOS 13 or later.

```sh
swift run DeskGnomes --pack /path/to/pack     # debug run
scripts/build-app.sh 0.2.0                    # build/Desk Gnomes.app + build/DeskGnomes-0.2.0.zip (universal, ad-hoc signed)
```

Releasing: tag `vX.Y.Z`, run `scripts/build-app.sh X.Y.Z`, then
`glab release create vX.Y.Z build/DeskGnomes-X.Y.Z.zip`.
