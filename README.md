# Wanderer_bhaptics
bhaptics support for Wanderer: The Fragments of Fate

This is for the PC VR version on Steam.

## Installation
1. Download [UE4SS v4.0.0](https://github.com/UE4SS-RE/RE-UE4SS/releases/download/v4.0.0/UE4SS_v4.0.0.zip) and unzip the contents into the folder `Wanderer\Binaries\Win64` in your game folder (in Steam, right-click the game and go to "Manage" → "Browse local files"). You should then have `dwmapi.dll` and a folder `ue4ss` next to `Wanderer-Win64-Shipping.exe`.
2. Download the [latest release](https://github.com/floh-bhaptics/Wanderer_bhaptics/releases/latest/download/Wanderer_bhaptics.zip) of the mod, unzip it anywhere and run `Install.bat`. It finds the game (or asks you for the folder) and copies the mod into it.
3. Start the bHaptics Player, then the game. There should be a heartbeat on startup to show you that the mod is working.

If the game crashes, open `Wanderer\Binaries\Win64\ue4ss\Mods\mods.txt` and set everything except `Wanderer_bhaptics` and `Keybinds` to `0`. Those are sample mods that come with UE4SS, and this mod doesn't need them.

## Supported effects
- **Time travel:** leaving and arriving
- **Watch:** inserting and pulling out artefacts, storing and taking things, collecting shards, the button, taking the watch out of its socket
- **Backpack:** storing and taking things
- **Damage:** directional hits, electrocution, drowning, death
- **Health:** heartbeat at low health
- **Explosions nearby**
- **Weapons:** gun recoil, bow shots, melee hits
- **Movement:** jumping, landing, crouching, climbing, teleporting
- **Hallucinations**
