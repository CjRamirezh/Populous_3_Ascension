#!/bin/sh
# Sourced by bake_brave.sh, bake_unit.sh and bake_tribal_shaman.sh: the `--clip` list of the
# Mixamo and Meshy-motion clips (docs/ascension/units.md "Mixamo and motion clips"), as NEWCLIPS.
# $G is the GLB that holds the retargeted actions (tools/blender/retarget_units.sh: mx_<name>
# for the Mixamo FBX, sm_<name> for the text-to-motion ones, the four idles under their own
# names). Spec syntax is bake_unit_vat.py's: #ACTION @F0-F1 %SAMPLES !once (once = no wrap).
#
# Sub-ranges are in the action's own frames (Mixamo 30 fps, Meshy motion 30 fps, Meshy idles
# 24 fps), chosen by looking at the baked rows (contact sheets in the scratch dir).
# Alternatives for the playtester's pick are baked beside the wired clip and named in the table
# (cheer_a/b/c against `cheer`, death against `die`).
NEWCLIPS="\
 --clip punch=$G#mx_punch%10!once \
 --clip kick=$G#mx_kick%10!once \
 --clip flinch=$G#mx_flinch%8!once \
 --clip push=$G#mx_push%2!once \
 --clip pushed=$G#mx_pushed%10!once \
 --clip jump=$G#mx_jump%10!once \
 --clip throw=$G#mx_throw%12!once \
 --clip electric=$G#mx_electrocuted@1-80%10 \
 --clip paddle=$G#mx_paddle%12 \
 --clip cheer=$G#Cheer%12 \
 --clip cheer_a=$G#mx_cheer_a%10 \
 --clip cheer_b=$G#mx_cheer_b%12 \
 --clip cheer_c=$G#mx_cheer_c%8 \
 --clip death=$G#mx_death%12!once \
 --clip pushups=$G#mx_pushups%12 \
 --clip push_out=$G#mx_push_out_building%12 \
 --clip push_stop=$G#mx_push_stop%10!once \
 --clip pray=$G#sm_pray+ground%16 \
 --clip spirit=$G#sm_spirit+ground%8 \
 --clip scratch=$G#Confused_Scratch@24-80%12!once \
 --clip look=$G#Short_Breathe_and_Look_Around%10 \
 --clip idle3=$G#Idle_3%12 \
 --clip idle7=$G#Idle_7%12 \
 --clip stretch_arms=$G#mx_idle_stretch_arms%12 \
 --clip stretch_neck=$G#mx_idle_stretch_neck%10 \
 --clip getup=$G#mx_getup+inplace%12!once"
# Unit-specific (pass through EXTRA of bake_unit.sh; @ stands for the unit's glb):
#   preacher: --clip preach=@#mx_preach_a+inplace%24
#   wildman:  --clip eat=@#sm_eat+ground%14 --clip drink=@#mx_drink@80-250+inplace%14 --clip kneel=@#mx_kneel+inplace%12
# The drowning, every unit (bake_brave.sh, bake_unit.sh, bake_tribal_shaman.sh append it as their LAST
# clip, so every earlier VAT row keeps its place): Meshy text-to-motion Prime sm_drown, a man
# thrashing his arms overhead in deep water, standing at one height - the sim lowers him itself
# (People._sink_turn, Main's sink offset), so the clip is baked +ground and never sinks on its own.
# Loop = frames 40-60 of the 24 fps resample (= 50-75 of the 30 fps take; the retargeted action runs 0.8-60,
# the best whole-skeleton match found for the thrash, pelvis height back within 3 cm), 20 samples.
DROWNCLIP="--clip drown=$G#sm_drown@40-60+ground%20"
# The ten Meshy text-to-motion (Prime) DEATHS (ascension/meshy/death_motions_v1, retargeted as sm_d_<name>),
# appended after every other clip (the drowning, the spy's juggle...) so no earlier VAT row moves. Each is a
# sub-range of its 30 fps take (the clips are 2-3.5 s; the body plays them in the soul's 4-turn FALL phase,
# render/vfx/SpiritVfx.gd, then holds the last pose): from the impact / the start of the collapse to the
# frame the body lies still (picked off per-sample height and motion tables of the whole take, then looked
# at). `+floor` puts every sample's lowest vertex on the ground (a death stands at its start and lies at its
# end; +ground's single lift left the standing start floating). One-shots, 12 rows each.
# Which one a death plays: render/vfx/DeathClips.gd.
DEATHCLIPS="\
 --clip die_back_thrown=$G#sm_d_back_thrown@13-43+floor%12!once \
 --clip die_back_stagger=$G#sm_d_back_stagger@22-55+floor%12!once \
 --clip die_knees_side=$G#sm_d_knees_side@25-55+floor%12!once \
 --clip die_twist_face=$G#sm_d_twist_face@4-24+floor%12!once \
 --clip die_crumple=$G#sm_d_crumple@1-24+floor%12!once \
 --clip die_lightning=$G#sm_d_lightning@22-52+floor%12!once \
 --clip die_fire=$G#sm_d_fire@30-66+floor%12!once \
 --clip die_melee=$G#sm_d_melee@17-50+floor%12!once \
 --clip die_blast=$G#sm_d_blast@1-34+floor%12!once \
 --clip die_swarm=$G#sm_d_swarm@25-64+floor%12!once"
