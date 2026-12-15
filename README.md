# Populous: Ascension

> Populous: Ascension is an unofficial fan project and is not affiliated
> with, endorsed by or sponsored by Electronic Arts or Bullfrog
> Productions. Populous is a trademark of Electronic Arts Inc. You need
> your own copy of Populous: The Beginning to play.

**Populous: The Beginning** (Bullfrog, 1998) returns, rebuilt from the
ground up in Godot 4. [Relive the original campaign](#playing) as you
remember it, or experience the world of Populous in a whole new light
with **Ascension**.

![The starting island of the first level, split down the middle, with Ascension on the left and Faithful on the right](media/readme/faithful_vs_ascension.jpg)

*Ascension on the left, Faithful on the right.*

**Faithful** brings back the Populous you remember from 1998.
From the original menus and graphics to the rhythm of combat, every
detail has been painstakingly recreated to capture the original experience.

**Ascension** reimagines the world of Populous with new 3D models for
buildings and followers, new skies, terrain and water, and an overhaul
of lighting, weather and spell effects. Skies darken, lightning flashes
across the landscape, spells erupt in bursts of light and debris, and
fire leaves scorched earth in its wake.

[Six new spells](docs/ascension/spells.md) demonstrate how the scope of
the original game can be expanded. Try Meteor, Hurricane, Thunderstorm,
Blizzard, Shockwave and Sacrifice.

<table>
  <tr>
    <td width="33%" align="center"><b>Meteor</b></td>
    <td width="33%" align="center"><b>Hurricane</b></td>
    <td width="33%" align="center"><b>Thunderstorm</b></td>
  </tr>
  <tr>
    <td><img src="https://github.com/user-attachments/assets/5a1e9bdc-efc2-4d7a-a0cc-cb8cca2e404a" width="100%" alt="Meteor"></td>
    <td><img src="https://github.com/user-attachments/assets/9b91e2d7-e9ba-467f-8b96-0cb88cf5899f" width="100%" alt="Hurricane"></td>
    <td><img src="https://github.com/user-attachments/assets/01db2f41-a9fc-4fe2-87a3-40b5ad330453" width="100%" alt="Thunderstorm"></td>
  </tr>
</table>

![Ascension models of a house, guard tower, warrior hut, boat hut and the Vault of Knowledge](media/readme/village.jpg)

## Campaigns

Relive all 25 levels of the original campaign and venture beyond into
the 12 additional worlds of the **Undiscovered Worlds** expansion,
complete with the original maps, AI scripts and campaign progression.

Extensive [notes on the engine and file formats](docs/) have been
compiled throughout development and testing, offering a detailed insight
into the inner workings of the original game and laying the foundations
for future development.

## Playing

1. Install **Populous: The Beginning**.
2. Download the build for your platform from the **Releases** section of this repository and unzip it.
3. Open the game. The first time you play, setup looks for your installation and converts the files on your computer. This takes a few minutes.

Builds are unsigned for now. On Windows choose **More info → Run anyway** the
first time; on macOS right-click the app and choose **Open**.

### Choosing an edition

When you launch the game, you'll be asked to choose between
**Faithful** and **Ascension**.

- **Faithful** recreates the original 1998 experience.
- **Ascension** introduces new visuals, effects and spells.

Tick **Always start in this edition** to skip this screen in future.
You can bring it back at any time by holding **Shift** while launching
the game, or in Ascension by turning **Ask edition at launch** back on under
**Esc → Options → Ascension → Gameplay**.

<details>
<summary>Launch an edition from the command line</summary>

On Windows, run either command from the game folder.

```bat
PopulousAscension.exe -- --edition faithful
PopulousAscension.exe -- --edition ascension
```

On macOS, type `open` followed by a space, drag the app into Terminal,
then append ` --args -- --edition ascension` or ` --args -- --edition faithful`.

</details>

You can also switch between graphical styles during gameplay without
changing the rules of your chosen edition: press the backtick key
(`` ` ``, or **§** on a UK Mac keyboard).

### Controls

The original manual covers the game controls. In Ascension, open
**Esc → Options → Ascension** to [adjust individual effects](docs/ascension/settings.md)
or compare the original and updated models side by side.

Modern camera controls have been introduced to make navigating the
world easier and more enjoyable. Use **WASD** to move the camera,
**Q** and **E** to rotate, and **R** and **F** to zoom in and out.

### Reporting bugs

If you spot a bug or something that behaves differently from the original
game, please open an issue using the bug report template.

The following shortcuts capture details that help reproduce a problem.

| Key | Action |
|---|---|
| F3 | Display camera and map coordinates |
| F9 | Save a screenshot and log the current game state around the pointer |
| F10 | Record ten seconds of gameplay and audio, together with diagnostic data |

When using **F9** or **F10**, position your pointer over the affected
area. The game logs details about nearby followers, including their
positions, health, current actions and targets. These details help pinpoint the cause
of a problem.

Screenshots, recordings and session logs are saved in the game's data
folder. The bug report template explains where to find them and which
files to include.

## Running from source

You need **Godot 4.6**, **Python 3** and your own copy of the game.

If you have the GOG offline installer, extract it with
[innoextract](https://constexpr.org/innoextract/). Skip this step if the
game is already installed.

```bash
innoextract --gog -d extracted setup_populous_the_beginning_*.exe
```

From the repository root, run the converter and start Godot. Replace
`extracted` with your installation folder if you skipped the first step.
The converter writes the game data to `gamedata/`.

```bash
tools/convert_assets.sh extracted
godot --path .
```

## How the game is tested

Where possible, timing and behaviour are taken directly from the original
executable. Values estimated from footage are marked for further testing.

For selected routines, the Unicorn emulator runs the original code with
thousands of inputs. The same inputs are passed to the Godot implementation
and the results compared. The test suite also checks the parsers that read
the original game files.

```bash
tools/run_tests.sh
```

For visual comparisons, capture the same scene at the same point in play.
This example saves a screenshot after 40 frames.

```bash
tools/screenshot.sh /tmp/shot.png 40
```

See [campaign testing](docs/testing.md) for results across all 37 levels.

## Repository layout

| Path | Contents |
|---|---|
| `Main.gd`, `Settings.gd` | World, camera, controls, on-screen information and graphics settings. |
| `sim/` | The simulation: the toroidal grid, people, buildings, combat, spells, the computer player. |
| `render/` | Projection, terrain, models, sprites, effects and shaders. |
| `ui/` | The menus and side panel, and the Ascension pages. |
| `audio/` | Sound banks and the music director. |
| `native/` | The C++ route planner (GDExtension). |
| `tools/` | The converters, emulator comparisons, automated tests and screenshot tools. |
| `tests/` | The GDScript test suite. |
| `docs/` | Reference documentation on the engine and its file formats. |

## Credits

Two community projects proved invaluable in verifying the findings.

- ALACN’s [3D model extractor](https://github.com/OpenPop/pop3dobj) helped confirm how the original game stores its models.
- The World Editor’s list of reserved words and the documentation on populous3.info helped identify the instructions used in AI scripts.

AI tools assisted with code analysis, implementation, testing and artwork.
The [research notes](docs/decoding-method.md) explain how findings were checked.

Sound effects from Freesound under CC0 are credited beside the files in
`ascension/sounds/`.

## Licence

The [GPL-3.0 licence](LICENSE) covers the project’s code and assets unless otherwise stated. If you distribute
a modified version, you must also make its source available under GPL-3.0.
The [documentation](docs/LICENSE) is in the public domain under CC0.

Please read the [contribution guide](CONTRIBUTING.md) before submitting changes.

Electronic Arts owns Populous: The Beginning and its game data. The repository and builds
exclude the original game code and data.
