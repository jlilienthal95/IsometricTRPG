class_name SoakedHandler
extends EffectHandler

# SOAKED: no active behavior of its own. Its role is passive: it neutralizes
# BURNING on contact (EffectRules.NEUTRALIZE_MAP) and expires after its
# duration. Walking into a soaked tile soaks you (spreads_on_entry).
# Future: soaked + ELECTRIFIED synergy (conductive targets).

const EFFECT = EffectId.Id.SOAKED

func get_effect_config() -> EffectConfig:
	var config := EffectConfig.new()
	config.spreads_on_entry = true
	return config
