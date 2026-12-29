class_name BerserkHandler
extends EffectHandler

# BERSERK: Attacks the nearest unit every turn with a boosted attack; can't cast or
# choose actions.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.BERSERK

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.control_override = EffectConfig.ControlOverride.BERSERK
	config.blocks_magic = true
	config.stat_multipliers = {EffectConfig.Stat.ATTACK: 1.5}
	return config
