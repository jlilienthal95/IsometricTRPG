class_name PetrifyHandler
extends EffectHandler

# PETRIFY: Turned to stone: takes no turns and counts as defeated for win/loss
# checks until cured. Permanent until removed.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.PETRIFY

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.skips_turn = true
	config.counts_as_defeated = true
	return config
