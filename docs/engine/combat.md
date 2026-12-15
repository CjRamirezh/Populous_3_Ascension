# How a fight unfolds

A duel begins when two followers square up. The duel controls their
approach and charge. Damage is resolved once the encounter becomes a
melee. In the original executable, the turn loop updates duels at
`0x00518630` and melees at `0x00518fb0`.

A melee can match one fighter against up to three opponents. The central
fighter and those on the surrounding ring share an encounter record.
Tracking that record separately allows the simulation to handle a new
arrival or the death of one participant while the others keep fighting.

## Damage per blow

The exchange routine at `0x004a39c0` scales base damage by current health,
rounds down to a whole number and applies a minimum of 32. Bloodlust then
triples the result. A clean hit damages the target alone. In an exchange,
both blows are calculated before either fighter loses health.

| Attacker | Health | Normal damage | With Bloodlust |
|---|---:|---:|---:|
| Warrior | 100% | 360 | 1,080 |
| Warrior | 25% | 90 | 270 |
| Brave | 100% | 60 | 180 |
| Brave | 25% | 32 | 96 |

The wounded brave is a useful test case. Scaling gives 15, the minimum
raises it to 32 and Bloodlust brings it to 96. Applying the multiplier
before the minimum would give 45.

## Why the timing differs

The action and the follower type select an animation. Its frame count
and the timing multiplier determine the duration in turns. A brave’s
punch takes seven turns and a shaman’s takes four. The relevant lookup
starts at `0x005194fb`.

See the [animation converter](../../tools/convert_animations.py) and
[combat simulation](../../sim/Combat.gd) to trace those values from the
game data to a running encounter.
