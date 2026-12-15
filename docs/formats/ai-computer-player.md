# How a computer player makes decisions

A rival tribe can receive an order long before its followers start to move.
To explain the delay, follow the order through three stages.

## Script execution

Each turn, the [interpreter](../../sim/AIScript.gd) evaluates the level’s
compiled instructions for each computer player. It handles variables,
conditions and scheduled blocks. The [simulation](../../sim/GameAISim.gd)
answers questions such as how many followers occupy a marked area.

A marker is a named location in a level. An instruction that counts people
near a marker needs both the marker coordinates and the current positions
of the tribe’s followers. Testing the parser alone cannot verify that count.

## Scheduling work

The original executable keeps ten task slots per computer player. The
first slot starts at offset `0x74` in the player record. Each occupies
82 bytes and bit zero marks a slot in use. A tribe with a full task list
can satisfy a script condition and still have no room to start the work.

The decision routine at `0x004625e0` runs once every 64 turns per tribe.
The schedule staggers the tribes using `(player + turn + 1) % 64 == 0`.
Up to ten modules compete for a decision. Those tried less often move
towards the front, and the first to start a job ends that decision.

## Carrying out an order

An attack can involve choosing a party, gathering followers, finding a
route and marching into range. Each step can affect the time of first
contact. A comparison between two runs is more informative when it records
the first march, party size and first fight separately.

The [level 7 training example](../engine/decodes/ai_train_pace.md) follows
a similar sequence from the decision to train through to a preacher entering
the field. The [campaign results](../testing.md) show how outcomes vary.
