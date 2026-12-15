# Campaign testing

On 26 November 2026, automated checks covered all 25 original campaign
levels and all 12 levels of **Undiscovered Worlds** under Faithful rules.
Two tests addressed different questions.

## Does victory advance the campaign?

The [progression test](../tools/campaign_wipe_check.sh) removed opposing
tribes from turn 500 onwards, preserving the ally on level 19. It then
checked the victory result, the completion flag and the next available level.

| Campaign | Victory recorded | Final result |
|---|---:|---|
| Original | 25 of 25 | Level 25 completed the campaign |
| Undiscovered Worlds | 12 of 12 | Level 12 completed the expansion |

## What happened in extended play?

In a separate [battle test](../tools/battle_soak.sh), a computer script
controlled the player’s tribe for up to 20,000 turns or until the level
ended. No stuck duels or unresolved fight records were detected. A position
error affecting a builder on level 14 was reproduced, corrected and covered
by a regression test.

The script was written for an opponent with a particular starting position.
It can leave objectives untouched or send a shaman into danger. A run that
reaches the turn limit has no recorded result. The tests establish that
victory and progression work under the conditions above. They do not
establish that a human has completed every level in this build.

<details>
<summary>View the results for each level</summary>

The tables record the outcome for the computer-controlled player slot.
The turn number marks the end of the run where a victory or defeat occurred.
These historical results can vary with the starting seed and game version.

#### Original campaign

| Level | Outcome |
|---:|---|
| 1 | Turn limit |
| 2 | Defeat on turn 2,098 |
| 3 | Victory on turn 2,124 |
| 4 | Defeat on turn 9,295 |
| 5 | Turn limit |
| 6 | Turn limit |
| 7 | Turn limit |
| 8 | Turn limit |
| 9 | Turn limit |
| 10 | Defeat on turn 2,682 |
| 11 | Turn limit |
| 12 | Turn limit |
| 13 | Turn limit |
| 14 | Turn limit |
| 15 | Defeat on turn 9,322 |
| 16 | Defeat on turn 2,629 |
| 17 | Defeat on turn 10,677 |
| 18 | Turn limit |
| 19 | Turn limit |
| 20 | Turn limit |
| 21 | Defeat on turn 1,620 |
| 22 | Defeat on turn 398 |
| 23 | Defeat on turn 4,568 |
| 24 | Turn limit |
| 25 | Turn limit |

#### Undiscovered Worlds

| Level | Outcome |
|---:|---|
| 1 | Turn limit |
| 2 | Turn limit |
| 3 | Defeat on turn 1,991 |
| 4 | Defeat on turn 15,271 |
| 5 | Defeat on turn 11,420 |
| 6 | Turn limit |
| 7 | Defeat on turn 3,957 |
| 8 | Turn limit |
| 9 | Defeat on turn 3,691 |
| 10 | Turn limit |
| 11 | Defeat on turn 2,735 |
| 12 | Turn limit |

</details>

For current instructions, see [running the tests](../README.md#how-the-game-is-tested) and [reporting a bug](../README.md#reporting-bugs).
