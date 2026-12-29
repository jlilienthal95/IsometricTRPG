class_name CharmHandler
extends EffectHandler

# CHARM: Fights for the other side. A hit breaks the charm.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.CHARM

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.control_override = EffectConfig.ControlOverride.CHARM
	config.ends_on_damage = true
	return config
