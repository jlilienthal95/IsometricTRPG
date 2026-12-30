class_name WindDrift
extends Node2D

# Drifting motes over a windy tile: small pixel specks and short dashes that
# float through the air above (and a little around) the tile, carried along
# the wind's heading, bobbing gently across it as they go. Sits with the
# tile's DirectionArrow (same layer: over units, so it reads as air they stand
# in) and backs it up: the arrow says which way, the motes say "it's moving".
#
# Drawn by hand, every position snapped to whole pixels, so it keeps the same
# chunky look as the rest of the art. Each tile scatters its own motes at
# random, so a long line of windy tiles never pulses in step.

const MOTES := 7					# alive at once on one tile
const LIFE := Vector2(1.1, 2.0)		# seconds one mote lasts (random in range)
const SPEED := Vector2(14.0, 24.0)	# screen px / s along the heading
const RISE := 3.0					# px / s upward: it floats rather than skates
const BOB := Vector2(1.5, 0.7)		# sway across the heading: px, cycles / s
const SPREAD := 0.65				# spawn area, in tiles from the centre (a tile is +-0.5)
const HEIGHT := Vector2(0.0, 22.0)	# px above the tile face a mote starts at
const DASH_CHANCE := 0.55			# streaks; the rest are single specks
const DASH_STEPS := Vector2i(1, 3)	# a streak's tail, in 2:1 pixel steps (random in range)
const FADE := 0.3					# fraction of a life spent fading in / out
const ALPHA_LEVELS := 4.0			# stepped fades, like the arrow
const FADE_IN_SECONDS := 0.4		# the whole drift fading in when it appears

var _heading_px := Vector2.ZERO		# screen direction of the wind (unit length)
var _step := Vector2i.ZERO			# one whole 2:1 pixel step along the heading
var _across := Vector2.ZERO			# screen direction across it (for the bob)
var _color := Color.WHITE
var _motes: Array[Dictionary] = []

func setup(heading: Direction.Cardinal, color: Color) -> void:
	var offset := Direction.to_vector(heading)
	# grid (dx, dy) -> screen ((dx - dy) * 16, (dx + dy) * 8)
	var screen := Vector2((offset.x - offset.y) * 16, (offset.x + offset.y) * 8)
	_heading_px = screen.normalized()
	_step = Vector2i(signi(int(screen.x)) * 2, signi(int(screen.y)))
	_across = Vector2(-_heading_px.y, _heading_px.x)
	_color = color.lerp(Color.WHITE, 0.85)
	# the tile's own effect glow would wash pale motes out: keep them unlit
	light_mask = 0
	for i in MOTES:
		# already part-way through their lives, so a new drift isn't one burst
		_motes.append(_spawn(randf()))
	modulate.a = 0.0
	create_tween().tween_property(self, "modulate:a", 1.0, FADE_IN_SECONDS)

func _spawn(age_fraction: float = 0.0) -> Dictionary:
	var u := randf_range(-SPREAD, SPREAD)
	var v := randf_range(-SPREAD, SPREAD)
	var life := randf_range(LIFE.x, LIFE.y)
	return {
		"start": Vector2((u - v) * 16.0, (u + v) * 8.0 - randf_range(HEIGHT.x, HEIGHT.y)),
		"speed": randf_range(SPEED.x, SPEED.y),
		"life": life,
		"age": life * age_fraction,
		"phase": randf() * TAU,
		"dash": randi_range(DASH_STEPS.x, DASH_STEPS.y) if randf() < DASH_CHANCE else 0,
	}

func _process(delta: float) -> void:
	for i in _motes.size():
		_motes[i]["age"] += delta
		if _motes[i]["age"] >= _motes[i]["life"]:
			_motes[i] = _spawn()
	queue_redraw()

func _draw() -> void:
	for m in _motes:
		var t: float = m["age"]
		var k: float = t / m["life"]
		var fade := minf(1.0, minf(k, 1.0 - k) / FADE)
		var alpha := ceilf(fade * ALPHA_LEVELS) / ALPHA_LEVELS
		if alpha <= 0.0:
			continue
		var pos: Vector2 = m["start"] + _heading_px * m["speed"] * t + Vector2(0, -RISE * t) \
			+ _across * sin(m["phase"] + t * TAU * BOB.y) * BOB.x
		var p := Vector2i(pos.round())
		var c := Color(_color, alpha)
		_pixel(p, c)
		# a streak's tail trails behind on the 2:1 grid like the arrow, fading
		# toward its end
		var steps: int = m["dash"]
		for j in range(1, steps + 1):
			var tail := Color(_color, alpha * (1.0 - float(j) / (steps + 1)))
			_pixel(p - _step * j + Vector2i(signi(_step.x), 0), tail)
			_pixel(p - _step * j, tail)

func _pixel(p: Vector2i, c: Color) -> void:
	draw_rect(Rect2(Vector2(p), Vector2.ONE), c)
