# Native route planner core (GDExtension)

The [GDScript route planner](../sim/RoutePlanner.gd) searches for paths over
a world that wraps in both directions. An unsuccessful search can use the
entire step budget on both slope masks. Several such searches in a single
turn can slow large battles.

The [C++ implementation](src/route_core.cpp) accelerates the search. Results
must match the GDScript version byte for byte. GDScript remains the reference
implementation and the fallback when the extension is unavailable.

## What is native and what is not

| part | where |
|---|---|
| prologue: memo stamping (`epoch`, `_tm_sync`), wrap candidates, vehicle-mode classification of the endpoints, the on-foot reach early-out, mode bounds | GDScript (`_find_core`) |
| the driver loop (candidates x modes x the two slope masks), the partial-retry tail | C++ `RouteCore.run` (GDScript reference `_drive_gd`) |
| the step, both wall-followers, the met check, commit, the route cap | C++ |
| the oracle `_probe` with its vehicle arms, the probe memos (`_pass_memo`, `_slope_memo`, `_cls_memo`, `_foot_memo`, `_memo`, `_memo_ctx`) | C++, with the same layouts and the same clear points |
| string pulling (`_pull_route`, `pull`, line of sight) inside a search, and `los()` with no `blocked_fn` | C++ |
| Main's oracle: the terrain half of `passable` (class solid bit, NO_ENTRY layer, half-cell relief), `slope_ok`, the terrain class flags | C++ (`set_oracle`), opt-in through `RoutePlanner.native_oracle`; a building MARKER cell still asks the GDScript `passable` (pass-through stays GDScript) |
| the export trim, the failure cache, the report, `route_cells`/`route_points` | GDScript |

**The oracle.** Without it, every memo miss calls the GDScript `passable`
lambda (~10 us each), and the memos are wiped whenever the terrain or the
footprints move, which in a battle is most turns: a cold search makes ~4,500
such calls, so the C++ search spent most of its time waiting on GDScript. Main's
`passable` is `terrain_passable && (no marker on the cell || pass-through)` and
its `slope_ok` is the NO_ENTRY test plus the cell's four-corner relief, all pure
in `World.alt`, `World.no_entry_in_masks` / `no_entry_count` and the marker
cells. `Main._route_oracle_grids` hands those over at every search (the arrays
are refcounted, not copied; the marker grid is rebuilt when Buildings rebuilds
its cell sets). The oracle is valid only for Main's two lambdas, which is why it
is opt-in; `--route-native-gd-oracle` turns it off for an A/B.

Anything else that is not a pure function of the grid is asked back through the
**same** callables and objects the GDScript uses: `passable`, `slope_ok`,
`world.terrain_class_flags`, `vehicles.boat_for / may_berth / may_enter`. They
are asked only on a memo miss, and the memos are cleared at exactly the points
the GDScript clears its own (`clear_find_memos`, `reset_terrain_memos`,
`clear_ctx_memo`, forwarded from `_find_core` and `_tm_sync`). So the native
core cannot see a different world from the one a GDScript search would see.

**Changing the planner:** change the GDScript first (it is the decode), port
the change to `route_core.cpp` (every function names the GDScript function it
ports), rebuild, and run `test_native_route`. The two must stay in lockstep.

## Selection

`Settings.route_native` (`--gfx route_native=auto|off`, not persisted):

- `auto` (default): the native core when its library exists and loads,
  otherwise GDScript, silently.
- `off`: GDScript always.

`sim/NativeRoute.gd` loads the library at runtime with
`GDExtensionManager.load_extension("res://native/populous_native.gdext.cfg")`,
and only if the library file for this platform exists. The config is
deliberately **not** named `*.gdextension`: the editor auto-loads those and
logs an engine `ERROR` when the library is missing, and `tools/run_tests.sh`
fails on unlisted engine errors, which would break the suite on any checkout
that has not built the library.

Harness:

- `--route-native-check`: every search (and every external `los`) runs both
  ways; the GDScript run's outputs and memos are compared with the native
  run's, and any difference prints `ROUTE_NATIVE_MISMATCH`. With `--tick-prof`
  a `ROUTE_NATIVE ... checks=N mismatches=M` line follows every `TICK_PROF`.
- `--route-record <file> [cap]`: records searches for the identity test
  (`sim/RouteRecord.gd`), every search slower than 20 ms plus every 40th
  other, up to `cap` (240).

## Verification

`tests/native_route_tests.gd` (`test_native_route`; skipped when the library
is absent):

1. Synthetic worlds (islands, a strait, an island across the seam, a ridge only
   the loose mask passes, walls) on foot and in vehicle mode with a fleet whose
   answers vary by cell, memos on and off, warm memos, a terrain edit that
   moves the epoch, epoch -1, a pass-through context, every order type the
   trim reads. Every output, the memo contents and the failure cache must be
   equal.
2. Recorded searches from real battle soaks (`tests/data/route_searches/*.bin`):
   each is replayed from its oracle tables through a GDScript planner and a
   native one; both must reproduce the recorded outputs exactly, with equal
   memos, and with no oracle question the recording did not see.
3. The oracle: its terrain passability, slope and class answers against
   `RoutePlanner.terrain_passable`, Main's `slope_ok` and `World` on every
   half-cell and both masks of a rough world with NO_ENTRY cells; then planners
   with Main's `passable` shape against a native one on the oracle, on foot
   and in vehicle mode, asserting the core asks GDScript only on marker cells.
4. Controls: a planted world difference, a recorded search with its passable
   answers flipped, and an oracle given a stale marker set must all be caught.

Recordings contain terrain information from the selected level and are
excluded from the public source tree. To generate a local test recording
after converting the game files, run the following commands.

```bash
mkdir -p tests/data/route_searches
godot --headless --fixed-fps 60 --path . -- --campaign --campaign-level 14 \
  --autoplay-player --no-flyby --no-start-cam --msg-auto-ok --deterministic \
  --quit-on-endgame --route-record $PWD/tests/data/route_searches/L14.bin 160 \
  --quit-tick 9000
```

## Building

The library is never committed (`native/bin/` and `native/godot-cpp/` are
git-ignored). godot-cpp is pinned to `godot-4.5-stable` (commit `e83fd09`),
whose extension API loads in Godot 4.5 and every later 4.x, 4.6.3 included.

### Linux

```bash
pip install scons
native/fetch_godot_cpp.sh
scons -C native platform=linux target=template_debug -j4
```

Output: `native/bin/libpopulous_native.linux.template_debug.x86_64.so`.

### macOS arm64

Needs the Xcode Command Line Tools (`xcode-select --install`), Python 3 with
`pip install scons`, git, and about 200 MB of disk for the godot-cpp build tree
(build time a few minutes on an M1).

```bash
native/fetch_godot_cpp.sh
scons -C native platform=macos arch=arm64 target=template_debug -j8
```

Output: `native/bin/libpopulous_native.macos.template_debug.arm64.dylib`, the
path the config names for `macos.debug`. The linker ad-hoc signs arm64
binaries, and the official Godot editor is built to load unsigned extension
libraries; if macOS ever refuses the dylib, `codesign -s - -f <dylib>`.
`template_debug` is what the editor (and every harness run) loads; an exported
release build wants `target=template_release` too. After building, the
godot-cpp tree can be deleted to recover the disk (`rm -rf native/godot-cpp`);
re-fetching rebuilds it from scratch.

Then check it loads and matches:

```bash
POP_TEST_ONLY=test_native_route tools/run_tests.sh
tools/run_tests.sh
```

The first must show the native tests passing, not `SKIP: native library not
built`.
