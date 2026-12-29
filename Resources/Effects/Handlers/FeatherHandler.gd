class_name FeatherHandler
extends EffectHandler

# FEATHER: Lightened by a gust: the unit is carried along by WINDY tiles instead of
# walking through them (see WindyHandler, which applies and consumes it).
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.FEATHER

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.for_unit_status()
	return config
