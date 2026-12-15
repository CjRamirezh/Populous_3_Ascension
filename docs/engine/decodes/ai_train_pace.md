# Training preachers on level 7

On level 7, a completed temple can stand empty even when a tribe has enough
mana. The computer player still has to choose training over other jobs,
choose a building, find a recruit and send that recruit to the entrance.

## From a decision to a trained follower

| Stage | Original routine | What affects the timing |
|---|---|---|
| Decision | `0x004625e0` | One opportunity every 64 turns, shared with other priorities |
| Selection | `0x004e59a0` | A finished building, a population below the desired share and an available recruit |
| Recruitment | `0x004c8490` | Followers already walking to training count towards the target |
| Gathering | `0x004f8490` | Eligible followers must be located and given an order |
| Training | `0x00405b80` | The temple draws mana from the tribe as training proceeds |

Level 7 sets `MAX_TRAIN_AT_ONCE` to one. When both a warrior hut and a
temple are eligible, the random choice between them matters. In the
measured runs, a preacher was typically ordered every five or six
decisions. Gathering, walking and training then took about 170 turns.

## The warning about invisible enemies

Yellow’s script checks for more than four preachers, enough mana and a
free task slot before ordering an attack with Invisibility. The check
runs at intervals of 2,048 turns. Missing the opportunity on turn 8,127
can delay the attack by nearly three minutes of game time.

The warning uses a separate timer. When the attack conditions were met on
turn 8,127, the script requested the warning on turn 8,319. In recordings
of the original game the message became visible around turns 8,340–8,350.

See [computer-player scheduling](../../formats/ai-computer-player.md).
