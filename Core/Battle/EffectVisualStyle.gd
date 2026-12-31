class_name EffectVisualStyle
extends RefCounted

# Every strength setting for the effect visuals laid over the grid, in one place.

# --- tile glow (lights the ground, never the actors on it) -------------------
const GLOW_ENERGY_MIN: float = 1.0			# the pulse runs between these two
const GLOW_ENERGY_MAX: float = 3.5
const GLOW_PULSE_SECONDS: float = 0.6		# one way, min to max
const GLOW_COLOR_SECONDS: float = 1.2		# per colour, on a tile with several effects
const GLOW_SCALE: float = 1.0				# how far the light spreads

# --- reflected glow (an actor lit from the tile it occupies) -----------------
const ACTOR_GLOW: float = 0.55				# strength at the feet; 0 = none
const ACTOR_GLOW_PULSE_FLOOR: float = 0.5	# share of it left at the pulse's low point
const ACTOR_GLOW_REACH: float = 0.4			# share of the body's height it fades out over
const ACTOR_GLOW_FADE_SPEED: float = 2.5	# per second, coming onto or off a tile

# --- wind / force arrows -----------------------------------------------------
const ARROW_OPACITY: float = 0.8
const ARROW_DIMMED_OPACITY: float = 0.25	# unchosen directions while aiming
