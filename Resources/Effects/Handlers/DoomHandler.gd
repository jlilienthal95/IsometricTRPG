class_name DoomHandler
extends EffectHandler

# DOOM: A countdown: when the duration runs out, the unit falls.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.DOOM

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.ko_on_expire = true
	return config
