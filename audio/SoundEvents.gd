extends RefCounted
#
# Sound event ids. The IDS are DECODED — they index the engine's own event
# table, 229 rows of 12 bytes at popTB.exe 0x005a5c70 (D3DPopTB.exe
# 0x005acf60), which `tools/convert_audio.py` extracts into
# `gamedata/audio.json` under `event_table`. `audio/AudioBank.gd` resolves an
# id to samples, volume and playback rate; `audio/SfxPlayer.gd` plays it.
#
# The NAMES are the community Script4 roster realigned onto those ids, which is
# inference, not decode — so every constant carries the sample the engine's
# table actually points at. **Trust the comment over the name.** Where the two
# disagree the sample wins: `ZOOMIN` really does play `Zoom_out`, and
# `INFO_DROP` really does play `infobnc`. Full derivation, and the four rows
# where a label looks swapped, in docs/formats/sdt-audio.md.
#
# `SILENT in retail` marks a row whose sample index is 0. That is the engine's
# own "no sound" (0x004197fb returns without playing), not a decode failure —
# those events exist in the enum and were never given a sample. CORRECTED
# 2026-10-22 for the two rows whose count is 2: the pick is first + r mod count,
# so SHAM_SHIELD / ESHAM_SHIELD roll index 1 (`convert`) one start in two
# (docs/formats/sdt-audio.md "The variant pick"; `AudioBank.pick_sfx_for_event`
# plays exactly that since 2026-10-22, held to dec4_sound_variant).
#
# Only the events a reimplementation is likely to fire are listed. The other 85
# rows are in the manifest and reachable by id; add a constant when you need it
# rather than hardcoding a number.
#
# `test_sound_event_table` pins every id below against the sample its row
# points at, so a wrong number fails a test rather than playing a wrong sound.

const CHOP_WOOD              :=   1   # chop1 x5
const STOMP                  :=   2   # Stomp4 x4
const EAT                    :=   3   # Eat1 x5
const SPLASH                 :=   4   # drink1 x7
const CONVERT                :=   5   # convert
const FIRE                   :=   6   # Fire_04 x4
const BEAMDOWN               :=   7   # first 0, count 4 (convert / erode / fire 3 starts in 4); NEVER requested
const BEAMUP                 :=   8   # first 0, count 4, as BEAMDOWN; NEVER requested
const LAND_OOF               :=   9   # v_land01 x7
const LIFT_WOOD              :=  10   # chop1 x5
const DROP_WOOD              :=  11   # chop1 x5
const CONSTRUCTION           :=  12   # chop1 x5
const PUSH                   :=  13   # Punch31 x8
const PUNCH                  :=  14   # Punch31 x8
const SHAMAN_DIE             :=  15   # Sv_die
const DIE                    :=  16   # v_die015 x15
const DROWN                  :=  17   # V_drwn01 x3
const BLDG_EXPLODE           :=  18   # Wexp2 x2
const SHRAPNEL               :=  19   # Shrap01 x3
const BUILD                  :=  20   # build1 x5
const LANDSPLIT              :=  21   # quake
const OH                     :=  22   # oh001 x14
const FOOTSTEP               :=  23   # oh001
const SHAM_SELECTED          :=  24   # Sv_sel02 x2
const SHAM_AFFIRM            :=  25   # Sv_yes2 x2
const SCREAM                 :=  26   # Sv_scrm01 x2
const GRUNT                  :=  27   # Sv_grnt01 x4
const SPOT_AMBIENT           :=  28   # amb1001 x20
const LAND_AMB_LOOP          :=  29   # amb_m1005 x5
const COAST_AMB_LOOP         :=  30   # amb2006 x6
const HIGH_LAND_AMB_LOOP     :=  31   # amb_w1006 x6
const SEA_AMB_LOOP           :=  32   # amb_sea01 x4
const SPACE_AMB_LOOP         :=  33   # spacey10 x10
const GHOST_DIE              :=  34   # ghostdi3 x3
const FIGHT_ALARM            :=  35   # fgtalarm
const BLDG_STAMP             :=  36   # bldgstmp
const NOBLDG_STAMP           :=  37   # wrong
const BLDG_ROTATE            :=  38   # rotate
const SWORD                  :=  39   # swords8 x7
const BIRTH                  :=  40   # birth_temp1
const BUILD_BRIDGE           :=  41   # l_bridge
const HYPNOTISE              :=  42   # hypno
const FLESH_HIT              :=  43   # sw_flsh6 x5
const W_SPLASH               :=  44   # w_wtr03 x3
const CHARGE1                :=  45   # Attk01_c x3
const CHARGE2                :=  46   # Attk02_b x2
const CHARGE3                :=  47   # Attk03_c x3
const CHARGE99               :=  48   # Attk99_a
const INVIS                  :=  49   # Invis
const FLESH_OUCH             :=  50   # v_hit10 x7
const PREACH                 :=  51   # v_pre_pre001 x4
const WOOD_STRESS            :=  52   # Wstress3 x3
const INVIS_OFF              :=  53   # Invisoff
const SET_ALIGHT             :=  54   # Alight04 x4
const OK1                    :=  55   # v_ok005 x5
const BALLOON_BREAK          :=  76   # bloonpop
const BOAT_BREAK             :=  77   # boatexp
const BALLOON_RIDE           :=  78   # bloonrid_4 x4
const BOAT_RIDE              :=  79   # boatrid_1 x4
const ONFIRE                 :=  81   # v_onfire01 x3
const HEADPRAY               :=  82   # v_hdprey01 x4
const BLDG_ONFIRE            :=  83   # Bldg_fire04 x4
const ROCK_SPLASH            :=  85   # Bouldersplash01 x3
const SELECT_BLDG            :=  96   # Sel_bldg
const SNAPSHOT               :=  99   # Snapshot
const OPT_SELECT             := 102   # selectfe
const CONFIRM                := 106   # confirm
const SHAMAN_RETURN          := 107   # sham_rtn
const WAR_LOOP               := 108   # warloop
const PAGETURN               := 109   # Pageturn
const ZOOMIN                 := 110   # Zoom_out
const ZOOMOUT                := 111   # Zoom_in
const DISCOVERY_START        := 113   # discopop
const DISCOVERY_END          := 114   # discoend
const SPELL_CLICK            := 115   # Sel_spel
const SHAM_DANCE             := 116   # Sv_dance x2
const SHAM_BURN              := 117   # Sv_blast x2
const SHAM_BLAST             := 118   # Sv_blast x2
const SHAM_LGHTNG            := 119   # Sv_bolt x2
const SHAM_WIND              := 120   # Sv_wind x2
const SHAM_INSECT            := 121   # Sv_insect x2
const SHAM_INVIS             := 122   # Sv_invis x2
const SHAM_HYPNO             := 123   # Sv_hypno x2
const SHAM_FSTORM            := 124   # Sv_fstm x2
const SHAM_GHOST             := 125   # Sv_ghost x2
const SHAM_ERODE             := 126   # Sv_erode x2
const SHAM_SWAMP             := 127   # Sv_swamp x2
const SHAM_BRDGE             := 128   # Sv_bridge x2
const SHAM_ANGEL             := 129   # Sv_angel2 x2
const SHAM_QUAKE             := 130   # Sv_quake x2
const SHAM_FLATTEN           := 131   # Sv_flat x2
const SHAM_VOLCANO           := 132   # Sv_volc2 x2
const SHAM_CONVERT           := 133   # Sv_dance x2
const SHAM_WRATH             := 134   # Sv_blast x2
const SHAM_SHIELD            := 135   # first 0, count 2: `convert` 1 in 2 in retail (see top)
const REIN_BUILD             := 158   # sitespel
const REIN_ROCK              := 159   # rokrise x3
const SP_DANCE               := 160   # SILENT in retail
const SP_BLAST               := 161   # blast5 x5
const SP_LIGHTNING           := 162   # Lghtng x2
const SP_WHIRLWIND           := 163   # Wind_01 x4
const SP_INSECT              := 164   # Swarm_04 x4
const SP_INVIS               := 165   # fire
const SP_HYPNO               := 166   # fire
const SP_FIRESTORM           := 167   # fire
const SP_GHOST               := 168   # ghost
const SP_ERODE               := 169   # erode
const SP_SWAMP               := 170   # Swamp06 x6
const SP_LND_BRDGE           := 171   # Landb2
const SP_ANGEL               := 172   # angel
const SP_QUAKE               := 173   # volstart
const SP_FLATTEN             := 174   # sitespel
const SP_VOLC_START          := 175   # volstart
const SP_VOLC_RISE           := 176   # volrise
const SP_WRATH               := 177   # fire
const EXPLOSION_1            := 178   # blastexp x4
const SKY_FIRE               := 179   # skyfire
const CONVERT_WILDMAN        := 180   # Conv_bg
const VOLCANO_FIRE           := 181   # Volcfire
const FIRE_HIT               := 182   # Fireexp
const SHOT_VOLCANO           := 188   # Volbrst6 x6
const ENEMY_PREACH           := 189   # En_v_pre_pre001 x4
const GUARD_POST             := 192   # Guard_04 x4
const STONE_HEAD             := 193   # Stonehead x5
const SHIELD                 := 195   # Shield
const INTO_AIR               := 196   # v_intoair01 x2
const ROCK_SINK              := 197   # roksink x3
const TWEETS                 := 207   # tweets
const SHAMKILL_SWIRL         := 208   # swirl
const SHAMDIE_SWIRL          := 209   # badswirl
const INTO_WWIND             := 210   # v_intowind01 x8
const BRANCH_BREAK           := 212   # branch_off01 x4
const ANGEL_APPEAR           := 216   # AngelD1 x2
const ANGEL_FALL             := 217   # Angelfall
const ANGEL_LAND             := 218   # Angelland
const ANGEL_WINGFLAP         := 219   # AngelWing2
const ANGEL_BLAST            := 220   # Angelblast
const BOOKMARK_SET           := 221   # bookmark_set2
const BOOKMARK_GOTO          := 222   # bookmark_ret2
const NEWPLAYER              := 224   # newplayer2
const NOCANDO                := 225   # noentry
const SHAM_NOCANDO           := 226   # Sv_aff01 x2
const INFO_DROP              := 227   # infobnc
const INFO_BOUNCE            := 228   # infodrp
