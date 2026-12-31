class_name EffectConfig
extends RefCounted

# Everything that describes how one effect behaves, declared as data. Each
# handler returns one from get_effect_config(); the generic EffectHandler
# pipeline reads it, so most effects need no code beyond their config.
#
# Fields marked [live] are read by the pipeline today. Fields marked [reserved]
# are declared so handlers can state their intent now; no system reads them
# yet. When you build that system (stat resolution, turn control, targeting...),
# read the field here instead of special-casing effect ids.
#
# Still outside this class (see EffectRules): duration lengths, threshold
# ticks, susceptible terrain, neutralization.

enum Stat { ATTACK, DEFENSE, MAGIC, CRIT_CHANCE, MOVE, JUMP }

# who decides a unit's actions while the effect is on it
enum ControlOverride {
	NONE,
	BERSERK,	# attacks the nearest unit every turn, no other actions
	CONFUSE,	# acts with random targets, ally or enemy
	CHARM,		# fights for the opposing side
}

# shared tuning for the classic stat buffs/debuffs (ATTACK_UP, DEFENSE_DOWN...)
const STAT_UP_MULTIPLIER: float = 1.25
const STAT_DOWN_MULTIPLIER: float = 0.75

# Starting point for an effect that only ever sits on units/objects (statuses,
# buffs, debuffs): it never spreads to or from tiles. Tweak the result.
static func for_unit_status(beneficial: bool = false) -> EffectConfig:
	var config := EffectConfig.new()
	config.is_beneficial = beneficial
	config.spreads_to_occupants = false
	config.spreads_to_tile_on_turn_end = false
	config.spreads_on_entry = false
	return config

# --- classification ---
var is_beneficial: bool = false		# [reserved] buff vs debuff: AI weighting, UI color, dispel rules

# --- visuals ---
var has_visual_effects: bool = true		# [live] tile sprite/animation exists for this effect

# true = when one cast covers many tiles, they fade in together (and fade out
# together when they expire) instead of one camera beat per tile
var appears_all_at_once: bool = false		# [live]

# --- propagation ---
var propagation_style: EffectHandler.PropagationStyle = EffectHandler.PropagationStyle.NONE	# [live]
var propagates_vertically: bool = false		# [live]
var decrement_before_propagation: bool = false	# [live]
var spreads_to_occupants: bool = true			# [live] tile -> unit standing on it, on the terrain tick
var spreads_to_tile_on_turn_end: bool = false	# [live] unit -> tile it stands on, on its turn end
var spreads_on_entry: bool = true				# [live] tile -> actor that walks/slides onto it
# if true, gradual/instant propagation only spreads to liquid terrain types
# (water, etc.) — the effect can still be applied to any susceptible terrain
# manually, it just won't self-propagate to non-liquid neighbors
var spreads_to_liquid_only: bool = false		# [live]
var min_ticks_before_spread: int = 1			# [live]

# --- duration ---
# the handler counts its own duration down (e.g. FROZEN's thaw), so the generic
# unit turn-end countdown (BattleManager._count_down_unit_effect) skips it
var manages_own_duration: bool = false	# [live]

# --- damage over time ---
var deals_damage: bool = false			# [live]
var damage_multiplier: float = 1.0		# [live] 1.0 = Constants.ENVIRONMENT_HP_FRACTION of max HP
var element: ElementData.Element = ElementData.Element.NONE	# [live] for elemental resistance
var damages_objects: bool = true			# [live] false = objects keep the effect but take no damage (frozen barrel)
var damage_on_apply: bool = false		# [reserved] deal damage when first applied
var damage_every_tick: bool = true		# [reserved] deal damage each terrain turn tick
var respects_immunities: bool = true		# already handled in base resolve, but explicit here

# --- healing over time ---
var heals: bool = false					# [live] heals the actor each tick (turn end for units)
var heal_multiplier: float = 0.0			# [live] 1.0 = Constants.ENVIRONMENT_HP_FRACTION of max HP

# --- terrain conversion ---
var converts_terrain: BattleTileData.TerrainType = -1	# [live] -1 = no conversion
var converts_on_threshold: bool = true   				# [live] converts when ticks_active hits threshold
var converts_instantly: bool = false						# [live] converts immediately on application
# true = the conversion is a REVERSIBLE override: the tile caches its previous
# terrain and restores it when this effect is removed (e.g. ice melting back to
# grass/water). false = a permanent change (e.g. stone charred to lava).
var reverts_terrain_on_removal: bool = false				# [live]

# --- stats ---
# Stat -> multiplier applied on top of the resolved stat (1.25 = +25%)
var stat_multipliers: Dictionary = {}	# [reserved]
# shifts the unit's JobData.SpeedRank for turn order (+1 = one rank faster)
var speed_rank_shift: int = 0			# [reserved]

# --- turn control ---
var skips_turn: bool = false			# [reserved] unit takes no actions (sleep, stop, petrify)
var blocks_movement: bool = false		# [reserved] Move is unavailable
var blocks_abilities: bool = false		# [reserved] job/physical abilities unavailable
var blocks_magic: bool = false			# [reserved] spells unavailable (silence)
var ends_on_damage: bool = false			# [reserved] removed when the unit takes damage (sleep)
var control_override: ControlOverride = ControlOverride.NONE	# [reserved]

# --- defense / targeting ---
var physical_damage_taken_multiplier: float = 1.0	# [reserved] protect 0.5
var magic_damage_taken_multiplier: float = 1.0		# [reserved] shell 0.5
var reflects_magic: bool = false			# [reserved] single-target spells bounce back
var untargetable: bool = false			# [reserved] can't be picked as an ability target
var ignores_terrain_effects: bool = false	# [reserved] tile effects don't apply on entry (float)
var counts_as_defeated: bool = false		# [reserved] for win/loss checks (petrify)
var ko_on_expire: bool = false			# [reserved] the unit falls when the duration runs out (doom)
