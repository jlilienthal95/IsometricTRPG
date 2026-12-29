class_name SleepHandler
extends EffectHandler

# SLEEP: Skips its turns until the duration ends or something hits it.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.SLEEP

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.skips_turn = true
	config.ends_on_damage = true
	return config
