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
#
# Heading: like WINDY, a magnetic field takes its pull direction from the
# applying context when it lands (the latest field wins, none = no pull). The
# tile shows it with the drifting chevrons, in this effect's grey. Nothing acts
# on the heading yet.

const EFFECT = EffectId.Id.MAGNETISED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.new()
	return config

@warning_ignore("unused_parameter")
func on_applied(target, instance: EffectInstance, context: EffectContext, refreshed: bool) -> void:
	if context != null and context.direction != Direction.NONE:
		instance.direction = context.direction
