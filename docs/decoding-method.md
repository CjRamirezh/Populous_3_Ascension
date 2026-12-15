# How the original behaviour is checked

A video can show when a warrior lands a blow. It cannot reveal whether the
delay depends on the animation, a timer or the opponent’s state. Each
question needs a different kind of evidence.

## Reading the evidence

| Label | Meaning | Example |
|---|---|---|
| Decoded | A value or operation can be traced to a file offset or a routine in a named executable. | The damage calculation in [combat](engine/combat.md) |
| Measured | A specified run produced an observable result. | The campaign completion flags in the [campaign tests](testing.md) |
| Inferred | Several observations support an explanation, but the underlying operation has yet to be verified. | A possible reason for a difference between two runs |
| Estimated | A number is approximate. | A timestamp read from a recording |
| Open | Evidence is insufficient to settle the question. | Whether a result holds for another executable version |

Addresses in these examples refer to the Direct3D executable
(`D3DPopTB.exe`, image base `0x400000`). Addresses can differ between builds.

## Comparing the two implementations

The [Unicorn comparison tools](../tools/x86_oracle.py) run selected routines
from a local copy of the original executable. The same inputs are then
passed to the corresponding Godot routine. Each original result serves
as the expected value for the comparison.

For example, a brave at a quarter of full health would deal 15 damage
before the minimum of 32 applies. With Bloodlust, the original routine
returns 96. That result establishes that the minimum applies before the
multiplier. [Combat timing](engine/combat.md) depends on a separate
animation calculation.

[Campaign tests](testing.md) exercise these routines together, while
recordings of the original game provide a comparison for visible behaviour.
