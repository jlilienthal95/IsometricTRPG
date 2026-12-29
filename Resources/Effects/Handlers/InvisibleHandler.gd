class_name InvisibleHandler
extends EffectHandler

# INVISIBLE: Can't be targeted by abilities. Decide whether acting breaks it
# (would need an ends_on_action flag).
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.INVISIBLE

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status(true)
	config.untargetable = true
	return config
