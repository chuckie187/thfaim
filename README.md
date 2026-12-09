[README.md](https://github.com/user-attachments/files/36091846/README.md)
# thfaim

An Ashita v4 addon for Thieves. It shows how well you are lined up for **Sneak Attack (SA)** and **Trick Attack (TA)** on your current target, as a percentage, so you can see at a glance when to hit the job ability or weapon skill.

- **SA**: how closely you are behind the monster.
- **TA**: how closely the best-aligned party member (or a locked ally) is between you and the monster.

## Installation

1. Copy `thfaim.lua` into a folder named `thfaim` inside your Ashita addons directory:
   `Ashita/addons/thfaim/thfaim.lua`
2. Load it in game: `/addon load thfaim`
3. To load it automatically, add `/addon load thfaim` to your Ashita login script.

Settings are saved automatically and persist between sessions.

## Quick start

Type `/thfaim config` to open the settings window. Everything below can be changed there, and the overlay can be dragged with the mouse.

The overlay only draws when you have a living **monster** targeted. Sub-targets are respected.

## Display styles

| Style | Description |
|---|---|
| Text | `SA 87%` / `TA 92% (Ally)` lines |
| Bars | Colored progress bars |
| Compact | One line, e.g. `SA 87% TA 92%` |
| Circles | Circular gauges with the percentage in the middle |

Optional **top-down radar** shows you, the monster, and the TA ally.

Colors change with the percentage: green at or above the high threshold, yellow at or above the medium threshold, red below it. Both thresholds and all three colors are configurable.

## Commands

Both `/thfaim` and `/taim` work.

| Command | What it does |
|---|---|
| `/thfaim config` | Open or close the settings window (also the default with no argument) |
| `/thfaim ally <name>` | Lock TA to one party member |
| `/thfaim ally auto` | Go back to picking the best-aligned party member |
| `/thfaim sound <path>` | Set the `.wav` file used for sound alerts |
| `/thfaim sa <n>` | SA tolerance in degrees |
| `/thfaim ta <n>` | TA tolerance in degrees |
| `/thfaim range <n>` | TA ally range in yalms |
| `/thfaim flip` | Flip the facing convention (use if values look mirrored) |
| `/thfaim debug` | Toggle debug text (angles off, and status messages when nothing is shown) |

## Settings

### Display
Style, show SA, show TA, radar (size and range), circle size, scale, background opacity, position, lock position.

> Some Ashita builds cannot scale text. In that case, scale only affects bars, circles and the radar.

### Tuning
- **SA tolerance**: how many degrees off from directly behind still counts. Default 45.
- **TA tolerance**: same for the ally line. Default 30.
- **TA ally range**: how far away an ally can be and still count. Default 8 yalms.
- **Flip**: use if the percentages look mirrored.

### Alerts
Flash the overlay and/or play a sound when SA or TA rises to or above a threshold (default 90%). SA and TA can be enabled separately. A **Test alert** button is included.

### Visibility
- **Only show when THF is main or sub job**
- **Hide the whole display unless SA or TA is active**: nothing is drawn at all unless the Sneak Attack or Trick Attack buff is up, regardless of what you have targeted. "Active" means the buff is on you, not that the ability is off recast.
- **Show each of SA / TA only while its own buff is active**: shows each gauge only while its own buff is up.

The Visibility section also lists what the addon currently detects (SA/TA buff status, buff IDs, and which source found them), which is useful for troubleshooting.

## Troubleshooting

- **Display does not hide when SA/TA are down**: reload the addon with `/addon reload thfaim`, then check the "Detected right now" lines in the Visibility section.
- **Buffs are not detected**: the addon reads buffs from your player memory, the party status icons, and the game's buff packet. Buff-packet data fills in the next time your buffs change, so use SA or TA once after reloading. The "Sources" line shows how many buffs each source found.
- **Small "thfaim: ..." message boxes appear**: debug mode is on. Turn it off with `/thfaim debug`.
- **Percentages look mirrored**: use `/thfaim flip`.
- **No sound**: check that the file exists and set it with `/thfaim sound <path to .wav>`.

## Notes

- Buff IDs used: Sneak Attack `65`, Trick Attack `87`.
- Requires Ashita v4 with the `imgui` and `settings` libraries (included with Ashita).
