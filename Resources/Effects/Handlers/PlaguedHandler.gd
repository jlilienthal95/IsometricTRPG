class_name PlaguedHandler
extends EffectHandler

# PLAGUED: plague on the ground. Creeps one tile per tick through soil and
# plants (EffectRules.SUSCEPTIBLE_TERRAIN), sickens whoever stands in it, and
# after 3 ticks leaves PLAGUE terrain behind (DURATION_THRESHOLD_TICKS). The AI
# already avoids it: DestinationSafety weights it 0.5.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.PLAGUED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.new()
	config.propagation_style = EffectHandler.PropagationStyle.GRADUAL
	config.spreads_to_occupants = true
	config.deals_damage = true
	config.damage_multiplier = 0.25
	config.element = ElementData.Element.DISEASE
	config.converts_terrain = BattleTileData.TerrainType.PLAGUE
	config.converts_on_threshold = true
	return config
