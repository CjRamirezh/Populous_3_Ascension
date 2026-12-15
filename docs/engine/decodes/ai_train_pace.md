# When will the first preacher appear?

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

## Why an apparently slow temple mattered

An early implementation classified a follower inside a temple as idle.
A construction crew could recruit that follower partway through training,
leaving the temple unused for roughly 900 turns. The original retains the
training order. Keeping that order active also prevents the recruit from
being selected for another job.

In a run using the level’s starting seed, the relevant message appeared
at turn 8,319. Original gameplay recordings placed it around turns
8,340–8,350. This is a comparison from one starting state. The timing
varies with the sequence of decisions, other jobs and player actions.

See [computer-player scheduling](../../formats/ai-computer-player.md).
