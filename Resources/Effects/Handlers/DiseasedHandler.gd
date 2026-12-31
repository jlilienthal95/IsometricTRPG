class_name DiseasedHandler
extends EffectHandler

# DISEASED: Sickness on a unit: damage over time. Starting point; tune or add
# contagion (spreads_to_tile_on_turn_end) as the disease system takes shape.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.DISEASED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	config.deals_damage = true
	config.damage_multiplier = 0.25
	config.element = ElementData.Element.DISEASE
	return config
