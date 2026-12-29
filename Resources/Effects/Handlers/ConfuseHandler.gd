class_name ConfuseHandler
extends EffectHandler

# CONFUSE: Attacks random targets, ally or enemy. A hit snaps the unit out of it.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.CONFUSE

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.control_override = EffectConfig.ControlOverride.CONFUSE
	config.ends_on_damage = true
	return config
