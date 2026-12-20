# Wanderer_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

`_l` / `_r` events play on the side of the hand that does the action. The intensity is 1.0 if nothing else is listed.

| Event | Plays when | Intensity |
|---|---|---|
| `heartbeat` | Mod connected; every second below 30 % health | |
| `timetravel` | A time travel begins | |
| `arrive` | Arrived at the destination | |
| `artefactin`, `artefactout` | Artefact goes into the bottom of the watch, or is pulled out | |
| `watchstore`, `watchtake` | Something is put into the watch or taken out | |
| `watchbutton` | Button at the bottom of the watch | |
| `watchrelease`, `watchreturn` | The watch leaves its socket, or comes back | |
| `shard` | A shard goes into the watch | |
| `backpackstore_l`, `backpackstore_r` | Something is put into the backpack over the shoulder, also ammo | |
| `backpacktake_l`, `backpacktake_r` | Something is taken out of the backpack | |
| `impact` | Any damage except drowning and electricity; **directional** | 0.4 – 1.0 by damage |
| `electrocuted` | Electric shock, at most every 0.7 s | |
| `drowning` | Out of breath under water, repeats until it ends | 0.4 – 1.0 by progress |
| `death` | Player dies | |
| `explosionnearby` | Explosion within 30 m | 1.0 – 0.3 by distance |
| `recoil_l`, `recoil_r` | Gun or other ranged weapon fired | 0.6 for the supporting hand |
| `bow_release_l`, `bow_release_r` | Arrow shot, hand that holds the bow | 0.5 – 1.0 by draw |
| `meleehit_l`, `meleehit_r` | Thing in the hand, or the hand itself, hits something | 0.1 at 120 cm/s – 1.0 from 500 cm/s hand speed |
| `jump` | Jump | |
| `land` | Landing faster than 250 cm/s | |
| `crouch`, `uncrouch` | Crouching down, standing up again (button or for real) | |
| `climbgrab_l`, `climbgrab_r` | Hand grabs a hold while climbing | |
| `teleport` | Teleporting, if that is turned on in the game | |
| `hallucinating` | Repeats as long as the trip lasts | |

The directional pattern should be drawn on the **front** of the vest; the mod rotates it. `drowning` and `hallucinating` start again when the pattern is over, so they can have any length, and are stopped when the state ends.

## Building

Open `Wanderer_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `ue4ss\Mods\Wanderer_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- adds the mod to `mods.txt` if needed
- creates `release\Wanderer_bhaptics.zip`

For a release:
- `MOD_VERSION` at the top of `scripts\main.lua` has to match the release tag
- `DEBUG` has to be `false`

## Debugging

With `DEBUG = true`, hooks, effects and held things are written to `Win64\ue4ss\UE4SS.log`. Kinds of things that show up for the first time are listed as `New classes`, to find more effects.

Hooks are registered only once per game start. UE4SS finds them by the function's name, so they keep working when a class is loaded again.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
