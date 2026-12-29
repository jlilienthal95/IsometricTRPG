class_name AbilityTiming
extends RefCounted

# =============================================================================
# Pure frame/fps -> seconds math for ability animation timing.
#
# Pulled out of UnitAbilityExecutor._execute_sequence() specifically so it can
# be unit-tested without spinning up a full caster + sprite + executor chain.
# Before this, the "is the impact frame converted to a delay correctly" logic
# only existed inline in a big async sequencing function — which meant nobody
# could actually test the arithmetic in isolation. See Tests/AbilityTimingTests.gd
# for the tests this made possible.
# =============================================================================

# converts a frame number into a delay in seconds, given the animation's fps.
# e.g. frame 15 at 30fps = 0.5 seconds. fps <= 0 is treated as "no timing data"
# and returns 0.0 rather than dividing by zero.
static func frame_to_seconds(frame: int, fps: float) -> float:
	if fps <= 0.0 or frame <= 0:
		return 0.0
	return frame / fps

# seconds still to wait for impact_frame once charge_delay has already passed
# since the effect animation's frame 0 (projectiles animate during their charge)
static func effect_impact_delay(impact_frame: int, ability_fps: float, charge_delay: float) -> float:
	if impact_frame <= 0:
		return 0.0
	return frame_to_seconds(impact_frame, ability_fps) - charge_delay

# melee (no effect visual): seconds from the caster's attack animation start to
# the hit. impact_frame is a frame of that same animation, at its fps. With no
# impact_frame authored, the hit lands at the caster impact frame instead.
static func melee_hit_delay(impact_frame: int, caster_fps: float, caster_impact_delay: float) -> float:
	if impact_frame <= 0:
		return caster_impact_delay
	return frame_to_seconds(impact_frame, caster_fps)
