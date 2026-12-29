class_name AbilityForce
extends Node

enum Level {
	NONE,
	LIGHT,
	HEAVY,
	CRUSHING,
}

# How many tiles a hit of this force can shove a target: the cap on a knockback
# slide (e.g. across ice). Loose caps on purpose so chained "rube goldberg"
# interactions work; CRUSHING has no cap and slides until something stops it.
# NONE = no knockback at all. The slide still stops early at any obstacle or
# solid (non-slippery) footing.
const UNCAPPED: int = 999

static func slide_distance(level: Level) -> int:
	match level:
		Level.LIGHT: return 3
		Level.HEAVY: return 6
		Level.CRUSHING: return UNCAPPED
		_: return 0	# NONE
