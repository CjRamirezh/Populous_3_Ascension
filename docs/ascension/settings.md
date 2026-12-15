# Ascension settings

Open **Esc → Options → Ascension** while playing the Ascension edition.
Changes appear immediately. Try changing one setting at a time with the
camera still to see which part of the scene it affects.

## Switching looks

Press the backtick key (or **§** on a UK Mac keyboard) to compare both
looks in the same scene. **Faithful** restores the original appearance.
Switching back restores the individual Ascension settings. **Custom**
indicates that individual options have been adjusted from the Faithful look.

The **Gameplay** tab shows the rules in use. Those rules stay with the
campaign and its saves. To choose an edition each time the game starts,
enable **Ask edition at launch**. Holding **Shift** during launch also
brings the choice back.

The **Viewer** lets both versions of a model be rotated and inspected
together. See [models and animation](README.md) for how they stay in sync.

## Finding a setting

The tables follow the [settings menu](../../ui/LookRows.gd). The last column
gives the internal setting name for use in bug reports. For example,
`water_style` identifies the water setting even when several effects at
the shoreline are visible at once.

## Terrain

Water controls the surface of the sea. Coast changes the beach along its edge. Neither changes where followers can walk.

| Setting | Choices | Key |
|---|---|---|
| Ground art | Faithful, Ascension | `terrain_quality` |
| Water | Faithful, Ascension | `water_style` |
| Coast | Faithful, Ascension | `coast_style` |
| Ground clutter | Off, On | `ground_scatter` |
| Coastline | Smooth, Eroded | `coast_rag` |
| Hollows and ridges | Off, On | `ground_cavity` |
| Moist hollows | Off, On | `ground_moisture` |
| Worn paths | Off, On | `worn_paths` |
| Disturbed earth | Off, On | `disturbed_earth` |
| Spell scars | Off, On | `ground_scars` |
| Lush and dry patches | Off, On | `ground_macro` |
| Crisp grass edges | Off, On | `ground_edges` |
| Cloud shadows | Off, On | `cloud_shadows` |
| Ground contact shade | Off, On | `ground_contact` |
| Ground light | Faithful, Ascension | `ground_shade` |
| Ground materials | Faithful, Ascension | `ground_material` |
| Rock on steep faces | Off, On | `rock_blend` |

## Models

Choose which buildings, vehicles and followers use 3D replacements. Select **Per tribe** for reincarnation stones to choose a design for each tribe.

| Setting | Choices | Key |
|---|---|---|
| Buildings | Ascension, Faithful | `hut_model` |
| Guard Post | Ascension, Faithful | `guardpost_model` |
| Tower lookouts | Faithful, Ascension | `tower_lookout` |
| People | Ascension, Faithful | `unit_model` |
| Carried wood | Faithful, Ascension | `carry_bundle` |
| Trees | Ascension, Faithful | `tree_model` |
| Monuments | Ascension, Faithful | `monument_model` |
| Boats | Ascension, Faithful | `boat_model` |
| Balloons | Ascension, Faithful | `balloon_model` |
| Wood piles | Ascension, Faithful | `woodpile_model` |
| Flying creatures | Ascension, Faithful | `creature_model` |
| Reincarnation stones | Per tribe, Carved, Claw, Forked, Twin horns, Stacked, Crescent, Faithful | `talon_model` |
| Blue stone | Crescent, Claw, Stacked, Forked, Twin horns, Carved | `talon_blue` |
| Red stone | Crescent, Claw, Stacked, Forked, Twin horns, Carved | `talon_red` |
| Yellow stone | Crescent, Claw, Stacked, Forked, Twin horns, Carved | `talon_yellow` |
| Green stone | Crescent, Claw, Stacked, Forked, Twin horns, Carved | `talon_green` |
| Model shading | Faithful, Ascension | `model_shade` |

## Effects

If the game slows down during a large battle, try lowering the resolution of the 3D view or reducing the spell effect budget. To soften bright spells, start with flashes and bloom.

| Setting | Choices | Key |
|---|---|---|
| Fireball flinch | Ascension, Faithful | `fireball_flinch` |
| Anti-aliasing | Off, 2x, 4x, 8x | `msaa` |
| High-resolution 3D | Native, Capped (FSR) | `render_cap` |
| Animation frame rate | 40 (faithful), 60 | `draw_cap` |
| Ambient occlusion | Off, On | `ssao` |
| Bloom | Off, On | `glow` |
| Shadows | Off, On | `shadows` |
| Spell lighting | Off, On | `vfx_lights` |
| Spell flashes | Faithful, Ascension | `spell_flash` |
| Lightning afterimage | Off, On | `lightning_afterimage` |
| Reincarnation rite | Ascension, Faithful | `rite_vfx` |
| Death and spirit | Spirit, Light only, Faithful | `death_vfx` |
| Deaths | By cause, varied, One fall | `death_clips` |
| Firestorm smoke and crowns | Off, On | `firestorm_detail` |
| Shock ring refraction | Off, On | `refract_ring` |
| Shaman cast lightning | Off, On | `cast_lightning` |
| Spell effect budget and LOD | Off, On | `vfx_kit` |
| Burning buildings | Faithful, Ascension | `building_fire_vfx` |
| Burning people | Faithful, Ascension | `person_fire_vfx` |
| Chimney smoke | Ascension, Faithful | `chimney_smoke` |
| Ruin smoke | Ascension, Faithful | `ruin_smoke` |
| Debris | Ascension, Faithful | `debris_style` |
| Braziers and temple fires | Faithful, Ascension | `panel_fire_vfx` |
| Spell clouds | Ascension, Faithful | `spell_clouds` |
| Thunderstorm clouds | Tower, Deck | `thunder_clouds` |

## Spells

These options change how existing spells appear. The [six additional spells](spells.md) depend on the campaign rules.

| Setting | Choices | Key |
|---|---|---|
| Blast spell | Ascension, Faithful | `blast_vfx` |
| Lightning spell | Ascension, Faithful | `lightning_vfx` |
| Lightning stroke | Faithful, Ascension | `lightning_stroke` |
| Spell shot | Ascension, Sparkle, Faithful | `spell_shot_vfx` |
| Sparkle extras | Off, Glow, Light, Character, Burst, All | `sparkle_plus` |
| Firestorm spell | Ascension, Faithful | `firestorm_vfx` |
| Volcano spell | Ascension, Faithful | `volcano_vfx` |
| Tornado spell | Ascension, Faithful | `tornado_vfx` |
| Swarm spell | Ascension, Faithful | `swarm_vfx` |
| Earthquake spell | Ascension, Faithful | `earthquake_vfx` |
| Erosion spell | Ascension, Faithful | `erosion_vfx` |
| Flatten spell | Ascension, Faithful | `flatten_vfx` |
| Land Bridge spell | Ascension, Faithful | `landbridge_vfx` |
| Swamp spell | Ascension, Faithful | `swamp_vfx` |
| Invisibility spell | Ascension, Faithful | `invisibility_vfx` |
| Magical Shield spell | Ascension, Faithful | `shield_vfx` |
| Bloodlust spell | Ascension, Faithful | `bloodlust_vfx` |
| Hypnotism spell | Ascension, Faithful | `hypnotism_vfx` |
| Convert spell | Ascension, Faithful | `convert_vfx` |
| Teleport spell | Ascension, Faithful | `teleport_vfx` |
| Ghost Army spell | Ascension, Faithful | `ghost_army_vfx` |
| Angel of Death | Ascension, Faithful | `angel_vfx` |
| Armageddon spell | Ascension, Faithful | `armageddon_vfx` |

## Sky

Compare the sky and cloud settings separately. The sky sets the background while clouds add another layer above the landscape.

| Setting | Choices | Key |
|---|---|---|
| Sky style | Faithful, Ascension | `sky_style` |
| Clouds | Faithful, Ascension | `cloud_style` |

## Interface

Adjust the size of menus, icons and health bars here. Camera shake can also be turned off independently of spell effects.

| Setting | Choices | Key |
|---|---|---|
| Smooth flyby camera | Off, On | `flyby_smooth` |
| Impact camera shake | Off, Reduced, Full | `camera_impulse` |
| Tribe rim on people | Off, On | `unit_rim` |
| High-visibility outline | Off, On | `unit_outline` |
| Fill the window | Off, On | `region_fill` |
| Popup size | 1:1, Scaled | `popup_scale` |
| Menu size | 1:1, Scaled | `menu_scale` |
| Title smoothing | Off, On | `title_smooth` |
| Panel glyphs | Engine, Centred | `panel_glyphs` |
| Panel icon size | Ascension, Faithful | `panel_icon_scale` |
| Hover bracket | Faithful, Ascension | `hover_bracket` |
| Sky drag box | Faithful, Ascension | `sky_marquee` |
| Health bar size | Faithful, Ascension | `health_bar_px` |
| Hover rim size | Faithful, Ascension | `hover_rim_px` |
| Cursors | Ascension, Faithful | `cursor_art` |
| Drag region | Faithful, Cells | `drag_region` |
| Drag band | Faithful, Ascension | `drag_style` |
| Drag fill | Faithful, Smooth | `drag_fill` |
| Drag light | Faithful, God ray, Off | `drag_beam` |
| Planet overview | Direct3D, Software | `overview_build` |
| Solar system | Ascension, Faithful | `planet_screen` |
| Solar sun | Fiery, Plasma | `solar_sun` |
| Solar backdrop | Cool, Nebula | `solar_sky` |
| Solar planets | Ascension, Faithful | `solar_planets` |
