# From level files to a running tribe

The [asset converter](../../tools/convert_assets.sh) reads the installed game
and writes local data to `gamedata/`. The level provides the landscape and
placed objects. Its header also determines which scripts govern the rival tribes.

## Selecting the script

The main computer-player script selector is at byte offset 89 in the level
header, counting from zero. An early reading placed it one byte earlier.
Checking the candidate values against the available script numbers exposed
the error. A plausible value in one level is a weak test of a file layout.

## Reading a compiled script

The [script interpreter](../../sim/AIScript.gd) reads version 12 scripts
named `cpscrNNN.dat`. The interpreter distinguishes three kinds of operand.
A constant supplies a value directly, a user variable belongs to the script,
and an internal value can query the game world.

| Structure | Capacity | Purpose |
|---|---:|---|
| Code | 4,096 unsigned 16-bit words | Instructions and operand references |
| Field pool | 512 records of 8 bytes | Operand types and values |
| User variables | 64 signed 32-bit values | Working memory for one script |

These are capacities in memory. Two campaign files illustrate why a parser
cannot require every file to fill the complete record. Script 081 occupies
9,480 bytes and script 099 occupies 8,328 bytes.

The interpreter evaluates the script once per game turn. The
[computer player](ai-computer-player.md) handles requests that depend on
the map, people or buildings. Keeping those responsibilities separate makes
it possible to test an instruction without running an entire battle.
