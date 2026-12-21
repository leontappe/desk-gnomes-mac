# Desk Gnomes for macOS

A native macOS app for [desk-gnomes](https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald)
character packs: small pixel characters live on your desktop. They walk along the bottom of the screen
and over the tops of your windows, ride along when you move a window, climb up the screen edges, hang
from the menu bar and fall back down. They play their actions (smoke, laptop, guitar, Bosseln, …), say
things, wave at each other when they meet and take turns: one leaves, the next one drops in. You can
drag them around and throw them.

The app reads the same pack format as desk-gnomes (`pack.toml`, `actions.toml`, `sayings.toml`,
`skins/<name>/skin.toml` + `sheet.png`) from the same place, `~/.config/desk-gnomes/packs/`. It has no
character art of its own.

## Install (no terminal needed)

1. Download `DeskGnomes-<version>.zip` from the
   [latest release](https://github.com/leontappe/desk-gnomes-mac/releases/latest). Safari unpacks it
   for you; otherwise double-click the zip.
2. Drag **Desk Gnomes** into your **Applications** folder and open it from there. The app is signed
   and notarized by Apple.
3. Get a character pack. At mittwald: on
   [desk-gnomes-mittwald](https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald) (internal) click
   **Code → Download source code → zip**
   ([direct link](https://gitlab.mittwald.it/jkuettner/desk-gnomes-mittwald/-/archive/master/desk-gnomes-mittwald-master.zip)).
4. The app welcomes you and asks for the pack: click **Install Pack…** and choose the download
   (the `.zip`, or the folder if Safari unpacked it).

**Updates install themselves.** Every few hours the app looks for a new release here on GitHub. It
installs one only if it is the same app, signed by the same developer and notarized by Apple, and
waits while a meeting is going on or the gnomes are paused. Afterwards a gnome tells you the new
version; click the bubble for what's new. Switch it off with “Update automatically” at the bottom
of the settings; **Check for Updates…** in the menu works either way. Releases before 0.3.9 have no
updater: install 0.3.9 by hand once.

The app lives in the menu bar (the waving figure) and has no Dock icon. Opening the app again, for
example from Launchpad or Spotlight, shows the settings window. That also helps when the menu bar is
too full to show the icon.

## Settings

| Setting | What it does |
|---|---|
| The cast | Click characters to add or remove them. A green dot marks who is on the desktop right now |
| On screen at once | How many of the cast are out at the same time |
| Swap someone every | One gnome waves goodbye and the next one from the cast drops in (Never … 1 hour) |
| Size | Small, Normal, Large, Huge |
| Liveliness | Calm (lots of sitting about), Normal, Hyper (fast and busy) |
| Chattiness | How often speech bubbles appear: Silent, Rarely, Normal, Chatty |
| Gravity | Moon, Earth or Jupiter, for throwing gnomes around |
| Wave and chat when they meet | Gnomes standing next to each other greet each other |
| Beer o’clock on Friday afternoons | From 15:00 on Fridays, beer is much more popular |
| Click through gnomes | Gnomes ignore the mouse and never get in the way of clicks |
| Hide in screenshots and screen sharing | Keeps gnomes out of captures; not every app respects this, so use *Pause and Hide* before presenting |
| Open at login | Start automatically (the app must be in Applications) |

## Sayings

**Settings → Sayings** (or **Sayings…** in the menu) is an editor for catchphrases. Pick a character or
*Everyone* (lines any character may say), add lines, double-click one to change it, and try it with
**Say It**: the character walks on (if it isn't out already) and says the line. Every change is saved
straight into the pack's `sayings.toml`, in the pack's own layout, so the file can go into a merge
request for the pack as it is (**Show File**). Running gnomes use new lines at once.

Installing a newer version of a pack replaces its folder. The app keeps a copy of what you wrote in
`~/.config/desk-gnomes/own-sayings/<pack>.toml` and adds your lines back that the new version lacks.
Pack folders loaded with `--pack` are edited in place and get no copy.

The menu bar icon has the quick actions: **Bring On Stage** (call a character out now; again to send it
off), **Swap Someone Now**, **Everybody…** (all gnomes play an action, e.g. Dance), **Say Something**,
**Click Through Gnomes** and **Pause and Hide** (⌘H while the menu is open).

With the mouse: click a gnome to make it talk (or wave), drag it to pick it up, let go while moving
to throw it.

## GitLab reactions

Gnomes can react to what the people behind them do on GitLab: a merged merge request means beer, a
red pipeline headbanging, a release the guitar. Off until you connect.

1. **Settings → GitLab → Connect…** → **Create Token…** opens GitLab with a token named
   “Desk Gnomes” and the scope `read_api` filled in. Set an expiry date, create it, copy it, paste it
   into the dialog. It is stored in the Keychain.
2. **Who is who on GitLab:** each character needs the GitLab username of its person. **Find on GitLab**
   fills in what it can find: the first name (or a known nickname such as Benny → Benjamin) plus the
   username convention first letter + last name (Leon Tappe → `ltappe`). Where several people fit, the
   one who works in the same projects as the others wins, but only with a clear lead; otherwise the
   field suggests candidates and you type the username. A pack can also set `gitlab = "username"` in
   `skin.toml`; the app's own entries win over it.
3. Choose whether gnomes react to **only my own activity** or **everyone in the cast**, and which events.

| GitLab event | Gnome plays (first one the character has) | Bubble |
|---|---|---|
| Pipeline failed | headbang, saw, smoke, vape, yawn | Pipeline rot 💥 project!85 / project main |
| Pipeline green again (same ref) | dance, sing, wave | Wieder grün ✅ project main |
| Merge request merged (by that person) | beer, dance, wave | project!123 gemergt 🍺 title |
| Merge request approved | wave | LGTM 👍 project!123 title |
| Merge request opened | vibecode, laptop, hack | Neuer MR in project: title |
| Push to main/master (not merge commits) | hack, laptop, vibecode | → project/main: commit title |
| Tag pushed | guitar, sing, dance | Release project v1.2.3 🎸 |
| Comment (once per thread and half hour) | talk, laptop, look | Kommentar in project zu title |
| Issue opened / closed | yawn, look / bosseln, dance, wave | Neues Ticket in project: title / project#12 erledigt |

Bubbles with ↗ are links: click one to open the merge request, issue, comment, commit, tag or
pipeline in GitLab (switch off with “Click a bubble to open it in GitLab”). The rows of the Live view
open the same pages.

How it works: the app polls the GitLab API as you, one request at a time, so a full round over all
watched people takes about a minute (`/users/:username/events`, and the pipelines of the projects a
person pushed to in the last six hours, filtered by `username`). Only what happens after the app
started counts, also after it was closed for a while, so old events never flood in. Pipelines count
when the person started them by a push, an MR, by hand or via the API; scheduled, downstream and child
pipelines don't, since they run under the name of whoever owns the schedule or the upstream pipeline. A person reacts at most every three minutes (the most important event wins), reactions
start at least 15 s apart, and someone who is not on the desktop is brought on for it. It pauses while
the gnomes are hidden or the screens sleep. **Try It** in the settings plays a few made-up reactions.

**Catch-up meetings.** After a break of five minutes or more (Mac asleep, screens off, gnomes paused),
the first round of checks (about a minute) collects what happened meanwhile instead of replaying it
reaction by reaction. If two or more people were busy, they meet in the middle of the main screen:
whoever already stands there walks over, the others drop in, and then everybody talks at once: first a
summary (“Seit vorhin: 3× gemergt, 1× Pipeline rot, 5× Kommentar 🙈”), then details, bubbles at
staggered heights and clickable like any other. Nobody gets to the end of their story: after their last
bubble, or after four when they go too deep, a colleague cuts in with “Nicht so tief!”, “Rüdiger!”,
“Nicht so tief, Rüdiger!” or “Keine Kapriolen!” (team speak for a rabbit hole, after the model-plane
video). Once everyone has been stopped, someone closes the meeting and everyone goes
back to what they were doing; people who only came for the meeting leave again. With only one busy
person, or with “After a break, everyone catches up in a meeting” switched off, each person gets one
reaction with the summary. **Try a Meeting** in the settings and **Hold a Meeting** in the menu show
one with made-up activities.

The **Live** section of the GitLab page shows the last check and the five most recent activities with
what became of them: *played …*, *queued* (waiting for the person's cooldown or for the gnome to land),
*replaced by …* / *skipped* (a more important event of the same person won), *switched off*,
*paused* or *expired*.

You see only what your account may see on GitLab. Bubbles can leave out titles (“Show merge request,
issue and project names”), and “Hide in screenshots and screen sharing” keeps them out of meetings.
Showing colleagues' activity is a social thing too: ask them before you put their pipelines on your
desktop.

## Behaviour

- Standing surfaces are the bottom of each screen (above the Dock) and the visible top edges of other
  apps' windows. On a screen showing a full-screen app the Dock is away, so gnomes stand on the
  bottom edge; when the Dock comes back up beneath one, it hops onto the Dock. Window positions come from `CGWindowListCopyWindowInfo`, which needs no permission.
- At the end of a window top a gnome walks off and falls, peeks over the edge (`when = "edge"`
  actions) or turns around. Where another window covers the edge it turns around.
- At a screen edge it may climb up (`climb`), hang below the menu bar (`hang`) and drop. Where a
  neighbouring screen continues at the same or a lower floor, gnomes walk over.
- An extra is picked by its `weight` in `skin.toml`, which is what `[cast]` in `actions.toml` sets.
  `when = "idle"` extras play while standing, `when = "walk"` while walking. Side-view actions
  (`view = "side"` in `actions.toml`) are mirrored when the gnome faces left. A `prop` of kind `ball`
  rolls off at its release frame.
- Sayings come from `sayings.toml` (`all` plus the character's own list).
- `packs = [...]` in `~/.config/desk-gnomes/config.toml` limits the loaded packs, as in desk-gnomes.
- Installing a pack checks its name (it becomes a folder name), refuses symbolic links and replaces an
  installed pack of the same name only after the new copy is complete.

## Command line

```sh
DeskGnomes --pack ~/src/desk-gnomes-mittwald --count 8   # load a pack folder directly, 8 on screen
DeskGnomes --extra bosseln                               # everyone plays an action once landed
DeskGnomes --install-pack ~/Downloads/pack.zip           # install a pack and exit
DESK_GNOMES_DEBUG=1 DeskGnomes                           # print gnome states every 2 s
DESK_GNOMES_SNAPSHOT=/tmp/settings.png DeskGnomes        # render the settings window to a PNG
DESK_GNOMES_SNAPSHOT_PAGE=1 …                            #   … its GitLab page
DESK_GNOMES_TOKEN=glpat-… DeskGnomes --gitlab-dry-run    # print what each linked person's recent events would trigger
DeskGnomes --gitlab-demo                                 # play a few made-up GitLab reactions after start
DeskGnomes --meeting-demo                                # hold a catch-up meeting with made-up activities
DeskGnomes --catch-up-test                               # run the wake-up path: backlog → meeting
swift run DeskGnomes --self-test                          # check the pack file reading (TOML, [[shared]] sayings); exit code 1 on failure
DESK_GNOMES_SAYINGS_SELFTEST=1 swift run DeskGnomes --pack DIR   # debug builds: click through the sayings editor on DIR
```

The binary inside the app is `/Applications/Desk Gnomes.app/Contents/MacOS/DeskGnomes`.

## Build and release

Requires Xcode (or the Command Line Tools) with Swift 5.9+; the app runs on macOS 13 or later.

```sh
swift run DeskGnomes --pack /path/to/pack     # debug run
scripts/build-app.sh 0.2.0                    # build/Desk Gnomes.app + build/DeskGnomes-0.2.0.zip (universal)
```

Without further setup the app is ad-hoc signed. With a Developer ID Application certificate it can be
signed and notarized, so users get no Gatekeeper warning:

```sh
xcrun notarytool store-credentials desk-gnomes --apple-id <apple-id> --team-id <TEAMID>   # once
SIGN_IDENTITY="Developer ID Application: <Name> (<TEAMID>)" NOTARY_PROFILE=desk-gnomes \
  scripts/build-app.sh 0.2.0
```

Release: tag `vX.Y.Z`, build signed and notarized, then
`gh release create vX.Y.Z build/DeskGnomes-X.Y.Z.zip`. The asset name `DeskGnomes-X.Y.Z.zip` is what
the updater looks for; it accepts only notarized builds with the team ID in `Updater.requirement`.

## License

MIT, see [LICENSE](LICENSE). This covers the app only: character packs, such as the mittwald pack,
belong to their authors and are not part of this repository.
