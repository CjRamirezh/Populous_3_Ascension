# Testing and validation

The test suite checks the file readers, game mechanics and campaign
progression. For selected routines, the Unicorn emulator runs the original
code with thousands of inputs. The same inputs are passed to Godot and
the results compared. The [combat example](engine/combat.md) shows why
the order of two calculations can change the damage from a single blow.

## Campaign progression

On 26 November 2026, automated tests under Faithful rules checked all
37 levels. The tests removed the opposing tribes, preserved the ally on
level 19 and checked that the game recorded victory and unlocked the next
level. The last level of each campaign set its completion flag.

| Campaign | Levels that passed |
|---|---:|
| Populous: The Beginning | 25 of 25 |
| Undiscovered Worlds | 12 of 12 |

## Extended play

Separate runs put a computer player in control of the human tribe on each
map for up to 20,000 turns. These runs exercised construction, movement,
combat and spell casting. They exposed a fault on level 14 where a builder
could lose its position. A regression test now covers that case.

The progression checks establish what happens once the victory conditions
are met. Completing objectives through normal play still requires playtesting,
particularly on timed levels and missions involving allies.

[Run the tests](../README.md#how-the-game-is-tested) · [Report a problem](../README.md#reporting-bugs)
