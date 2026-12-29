class_name FloatHandler
extends EffectHandler

# FLOAT: Hovers above the ground: tile effects don't affect the unit when it
# steps onto them.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.FLOAT

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status(true)
	config.ignores_terrain_effects = true
	return config
