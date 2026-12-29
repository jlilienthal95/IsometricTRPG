class_name MagnetisedHandler
extends EffectHandler

# MAGNETISED: Magnetic charge on a metal tile or a unit in metal gear. Magnetics is in
# progress: decide here whether it pulls/pushes along LINE propagation and how
# it pairs with INDUCTION.
#
# Behavior comes from the config below through the generic EffectHandler
# pipeline. Override a hook (_resolve_unit, _resolve_tile, on_unit_turn_end,
# on_actor_entered_tile...) only for what the config can't express, and call
# super. EffectConfig marks which fields are live today and which are reserved.

const EFFECT = EffectId.Id.MAGNETISED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.new()
	return config
