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
(`D3DPopTB.exe`, image base `0x400000`). Keep the executable version with
each finding. A different build can put the same routine at a different address.

## Checking a change

1. Choose a small behaviour, such as the damage dealt by a wounded warrior.
2. Record the relevant inputs, including health, unit type and spell effects.
3. Trace the calculation in the original executable. Write down the order of operations, especially rounding and minimum values.
4. Where the routine can run in isolation, use the [Unicorn comparison tools](../tools/x86_oracle.py) to obtain reference results. Exercise boundary cases as well as ordinary values.
5. Compare the Godot results and check a complete encounter in play. A matching damage value alone says little about the interval between blows.

A reference result used to check a new implementation is sometimes called
an *oracle*. Original game files and reference data derived from them stay
on the machine used for testing. See the [contribution guide](../CONTRIBUTING.md).
