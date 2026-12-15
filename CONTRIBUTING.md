# Contributing to Populous: Ascension

Contributions are welcome. These guidelines explain how to document a finding,
test a change and keep original game files out of the repository.

## Never commit the original game

- No files from Populous: The Beginning, and nothing converted from them:
  levels, sprites, textures, sounds, music, models, video, tables. The game
  builds those on each player's own computer from their own copy.
- No screenshots or footage that show the original's art.
- No verbatim listings of the original program's instructions. Describe what
  a routine computes, with its address and constants, in your own words.

## Verifying original behaviour

Check the original executable before implementing a behaviour, then compare
the result with gameplay footage. Avoid fitting constants to screenshots
or videos. For estimates, add a comment explaining what still needs to be
verified.

## The two editions

**Faithful** must keep reproducing the original: its menus, its rules and,
with `--gfx preset=faithful`, its look. Improvements belong to **Ascension**,
and each visual one gets its own setting so the two can be compared live.

## Before you send a change

- Run `tools/run_tests.sh`. It must pass.
- If the change affects what is on screen, take a screenshot
  (`tools/screenshot.sh`) and look at it.
- Every binary parser needs a test.

## Licence

By contributing, you agree to license code under [GPL-3.0](LICENSE) and
documentation in `docs/` under [CC0](docs/LICENSE).
