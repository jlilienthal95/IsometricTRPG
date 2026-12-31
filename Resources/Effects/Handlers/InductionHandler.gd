class_name InductionHandler
extends EffectHandler

# INDUCTION: Current induced in metal by a nearby magnetised or electrified source.
# Natural fit: a weaker ELECTRIFIED that never spreads on its own.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.INDUCTION

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.new()
	config.spreads_on_entry = false
	config.spreads_to_occupants = true
	config.deals_damage = true
	config.damage_multiplier = 0.25
	config.element = ElementData.Element.ELECTRICITY
	return config
