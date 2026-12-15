# Contributing to Populous: Ascension

## Reporting a problem

The [bug report template](.github/ISSUE_TEMPLATE/bug_report.md) lists the
details needed to reproduce a problem. If the original game behaves
differently, include the level and the action that triggers the difference.

## Code and documentation

**Faithful** preserves the original menus, graphics and gameplay.
New features belong in **Ascension**. Each visual enhancement needs its
own setting so that its effect can be compared in the same scene.

For changes to original behaviour, cite the relevant executable version,
address or file offset. Mark estimates and explain what remains uncertain.
The [research guide](docs/decoding-method.md) describes how results are checked.

## Game files

The [local converter](tools/convert_assets.sh) reads each player’s installed
copy. Keep original and converted game files, screenshots of original
artwork and footage containing that artwork out of contributions.
Describe routines in original wording and include only the addresses
and constants needed to explain the behaviour.

## Before submitting

- Run `tools/run_tests.sh` and resolve any failures.
- Include a test for each new binary parser.
- For visual changes, compare the same scene before and after the change with [the screenshot tool](tools/screenshot.sh).

## Licence

By contributing, you agree to license code under [GPL-3.0](LICENSE) and
documentation in `docs/` under [CC0](docs/LICENSE).
