# AutoSet

A World of Warcraft addon for the WoW Forever client that automatically switches
Blizzard's built-in equipment sets (Equipment Manager). It doesn't replace the
equipment sets with its own system; it just decides which of your sets to wear.

## Features

- **Spec sets**: a normal and a PvP (BG/arena) set per dual spec slot.
- **Mount set**: swaps to a mount set while mounted and back to the previous set
  when you dismount. Optional in BGs/arenas and raids.
- **Swim set**: swaps to a swim set after a second in the water and back three seconds
  after you leave it, so wading along a shore does not swap gear back and forth. Off by
  default; turn it on in `/autoset` ("When swimming") or per set in the gear menu
  ("Use when swimming"). Not used in BGs/arenas unless you ask for it.
- **Fishing set**: worn while a fishing pole is in your main hand (the set should contain the
  pole). Take the pole off and the normal rules take over again. Off by default; "When fishing"
  in `/autoset` or "Use when fishing" per set in the gear menu.
- **Manual override**: a set you put on by hand is left alone until you change zone, spec,
  mount, start swimming or enter combat (`/autoset auto` clears it right away). Can be turned
  off in `/autoset`. Only whole-set switches count, not single items.
- **PvP set** when PvP flagged in the world (optional).
- **Zone rules**: wear a set in a specific dungeon or zone (e.g. Stratholme).
- **Target rules**: wear a set against a creature type (e.g. Undead) or a specific
  boss/NPC (e.g. resistance gear for a boss).
- **Raid mode**: full, no creature type rules (default), or off.
- **Macros**: keeps per-character macros like `AS Charge` up to date, so one key
  press equips the right set and then casts the spell (e.g. Charge from a mount).
- Chat message on each swap, a warning that names the missing items if a set
  can't be equipped, and pause/resume with `/autoset pause` or a key binding.
- Pauses while you edit your equipment sets.

Rule priority: mount > swim > fishing > zone > PvP > target > spec.

Gear can't be swapped in combat, so swaps happen as soon as combat ends.

## Usage

- Open the character window, click the gear on an equipment set and choose
  **Automation** to set the rules for that set.
- `/autoset` opens the overview window with all settings.
- `/autoset status` shows what AutoSet sees right now.
- `/autoset pause` pauses or resumes AutoSet.

## Installation

Copy the `AutoSet` folder to `World of Warcraft\_forever_\Interface\AddOns\`.
