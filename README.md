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

**Faithful** recreates the look and feel of the 1998 game, from the
original menus and sprites to the timing of a fight.

**Ascension** reimagines the world of Populous with new 3D models for
buildings and followers, new skies, terrain and water, and an overhaul
of lighting, weather and spell effects. Skies darken, lightning flashes
across the landscape, spells erupt in bursts of light and debris, and
fire leaves scorched earth in its wake.

Ascension also includes [six experimental spells](docs/ascension/spells.md).
In an Ascension game, press **Ctrl + backtick** and turn on **Ascension spells**.
Close the menu and press `]` to open the second spell page.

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

Both campaigns use the original maps, AI scripts and level progression.
The main campaign spans 25 worlds, with another 12 in **Undiscovered Worlds**.

## Playing

The [current beta](https://github.com/Josh-Ascension/Populous_3_Ascension/releases)
runs on **64-bit Windows** and on **Macs with Apple silicon** (M1 or later,
macOS 11 or newer). It requires the **GOG 1.02** edition of
*Populous: The Beginning* and about **2 GB of free disk space**.

### Windows

1. Install the original game. Setup needs the installed files and cannot read the GOG installer directly.
2. Download the Windows ZIP from [Releases](https://github.com/Josh-Ascension/Populous_3_Ascension/releases) and extract the entire folder.
3. Open `PopulousAscension.exe`. The beta is unsigned, so Windows may display a warning.
4. If setup cannot find the game, select the installation folder. The first conversion takes a few minutes.

### Mac

1. Get the original game's files. GOG has no Mac version, so copy the installed folder from a Windows PC, or unpack the GOG installer with [innoextract](https://constexpr.org/innoextract/) as shown in [Running from source](#running-from-source).
2. Download the macOS ZIP from [Releases](https://github.com/Josh-Ascension/Populous_3_Ascension/releases) and open it to unpack the app.
3. Open **Populous Ascension**. macOS blocks it because the beta is unsigned. Go to **System Settings → Privacy & Security**, choose **Open Anyway**, then open it again.
4. Choose **Browse for the game folder**, click the game folder once, then **Select This Folder**. The first conversion takes a few minutes.

### Choosing an edition

Choose **Faithful** or **Ascension** at launch. The edition determines
the rules for the campaign.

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

On a Mac, run either command from the folder holding the app.

```bash
open "Populous Ascension.app" --args -- --edition faithful
open "Populous Ascension.app" --args -- --edition ascension
```

</details>

### Controls

| Keys | Action |
|---|---|
| **WASD** | Move the camera |
| **Q** and **E** | Rotate the camera |
| **R** and **F** | Zoom in and out |
| Backtick (`` ` ``) | Switch graphics while keeping the current campaign rules |
| `]` and `[` | Open the additional spell page when enabled, or return to the original spells |

In Ascension, **Esc → Options → Ascension** opens the
[graphics settings](docs/ascension/settings.md) and the model viewer.

### Reporting bugs

[Report a bug](https://github.com/Josh-Ascension/Populous_3_Ascension/issues/new?template=bug_report.md)
with the level, edition and steps needed to reproduce it.

| Key | Action |
|---|---|
| F3 | Display camera and map coordinates |
| F9 | Save a screenshot and log the current game state around the pointer |
| F10 | Record ten seconds of gameplay and audio, together with diagnostic data |

Point at the affected area before pressing **F9** or **F10**. The session
log records nearby followers’ positions, health, actions and targets.
The [bug report template](.github/ISSUE_TEMPLATE/bug_report.md) lists the file locations.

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

### Building for Linux

Put the extracted game in `oldgamefiles/extracted`, where the developer tools
look for it. Some tests look in `gamefiles/extracted`, so symlink that to it,
and add an empty `.gdignore` to both folders so Godot does not import them.
Install the Python packages `pefile capstone pillow unicorn numpy scons
pyinstaller`, and use Godot 4.6.3 with its Linux export templates.

To play from source, convert the game and build the native route planner:

```bash
tools/convert_assets.sh oldgamefiles/extracted
native/fetch_godot_cpp.sh
scons -C native platform=linux target=template_debug
godot --path .
```

To make a bundle for other Linux machines, build its native parts in an
Ubuntu 22.04 container first. This needs podman or docker (`CONTAINER=docker`
to choose), and makes the bundle run on any distro with glibc 2.35 or later,
whatever the build machine runs.

```bash
tools/release/build_linux_deps.sh build/linux-deps
GODOT=/path/to/godot-4.6.3 tools/release/build.sh linux --deps build/linux-deps
```

The result is `build/tester/linux/PopulousAscension-<id>-linux.tar.gz`. It
contains the game, the converter with its own ffmpeg, and the native route
planner. On first launch, Setup looks for a Steam, Wine, Heroic or Lutris
install and otherwise asks for your game folder.

## How the game is tested

The [engine and file format notes](docs/) describe how the original game
works. The [testing guide](docs/testing.md) covers comparisons with the
original executable and automated checks across all 37 levels.

From the repository root, run the test suite after converting the game files.

```bash
tools/run_tests.sh
```

For visual comparisons, capture the same scene at the same point in play.
This example saves a screenshot after 40 frames.

```bash
tools/screenshot.sh /tmp/shot.png 40
```

## Repository layout

| Path | Contents |
|---|---|
| `Main.gd`, `Settings.gd` | World, camera, controls, on-screen information and graphics settings. |
| `sim/` | World simulation, followers, buildings, combat, spells and computer players. |
| `render/` | Projection, terrain, models, sprites, effects and shaders. |
| `ui/` | Menus, side panel and Ascension settings. |
| `audio/` | Sound banks and the music director. |
| `native/` | The C++ route planner (GDExtension). |
| `tools/` | The converters, emulator comparisons, automated tests and screenshot tools. |
| `tests/` | The GDScript test suite. |
| `docs/` | Reference documentation on the engine and its file formats. |

## Credits

Special thanks to the [Populous: Reincarnated](https://www.popre.net/)
community for keeping the game alive for over two decades.

[Community tools and research](docs/community-tools.md) helped identify
the original model formats and AI instructions. The [sound credits](ascension/sounds/sacrifice/README.md)
list the Freesound contributors.

AI tools assisted with code analysis, implementation, testing and artwork.

## Licence

The [GPL-3.0 licence](LICENSE) covers the project’s code and assets unless otherwise stated. If you distribute
a modified version, you must also make its source available under GPL-3.0.
The [documentation](docs/LICENSE) is in the public domain under CC0.

Please read the [contribution guide](CONTRIBUTING.md) before submitting changes.

Electronic Arts owns Populous: The Beginning and its game data. The repository and builds
exclude the original game code and data.
