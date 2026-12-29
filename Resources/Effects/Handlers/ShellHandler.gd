class_name ShellHandler
extends EffectHandler

# SHELL: Takes less magic damage.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.SHELL

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status(true)
	config.magic_damage_taken_multiplier = 0.67
	return config
