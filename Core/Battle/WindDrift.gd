class_name WindDrift
extends Node2D

# Drifting motes over a windy tile: small pixel specks and short dashes that
# float through the air above (and a little around) the tile, carried along
# the wind's heading, bobbing gently across it as they go. A child of the
# tile's DirectionArrow that backs it up: the arrow says which way, the motes
# say "it's moving".
#
# Each mote is either behind actors (the arrow's layer) or in front of them (a
# child layer, see set_front_z), picked at random, so the air has some depth.
# A few leaf-like strays ride along too, and lose the wind part way: some are
# caught by a cross-breeze and curve off, others stall, flutter down and settle.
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
const FRONT_CHANCE := 0.35			# motes that pass in front of actors

const STRAYS := 3					# leaves alive at once on one tile
const STRAY_LIFE := Vector2(2.2, 3.2)
const STRAY_LEAVE := Vector2(0.25, 0.55)	# fraction of its life spent in the wind
const STRAY_SWAY := Vector2(3.0, 1.1)		# px, cycles / s: looser than the motes
const CROSS_PULL := 22.0			# px / s^2 sideways once a cross-breeze has it
const SETTLE_SECONDS := 0.9			# from losing the wind to touching down
const SETTLE_CHANCE := 0.5			# else it's the cross-breeze

var _heading_px := Vector2.ZERO		# screen direction of the wind (unit length)
var _step := Vector2i.ZERO			# one whole 2:1 pixel step along the heading
var _across := Vector2.ZERO			# screen direction across it (for the bob)
var _color := Color.WHITE
var _motes: Array[Dictionary] = []
var _strays: Array[Dictionary] = []
var _front := Node2D.new()			# draws whatever passes in front of actors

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
	_front.light_mask = 0
	_front.z_as_relative = false
	_front.draw.connect(_paint.bind(_front, true))
	add_child(_front)
	for i in STRAYS:
		_strays.append(_spawn_stray(randf()))
	for i in MOTES:
		# already part-way through their lives, so a new drift isn't one burst
		_motes.append(_spawn(randf()))
	modulate.a = 0.0
	create_tween().tween_property(self, "modulate:a", 1.0, FADE_IN_SECONDS)

# the z of the layer in front of actors (DepthOrder.floating_z for the tile)
func set_front_z(z: int) -> void:
	_front.z_index = z

func _spawn_stray(age_fraction: float = 0.0) -> Dictionary:
	var u := randf_range(-SPREAD, SPREAD)
	var v := randf_range(-SPREAD, SPREAD)
	var life := randf_range(STRAY_LIFE.x, STRAY_LIFE.y)
	return {
		"ground": Vector2((u - v) * 16.0, (u + v) * 8.0),
		"height": randf_range(6.0, HEIGHT.y),
		"speed": randf_range(SPEED.x, SPEED.y) * 0.8,
		"life": life,
		"age": life * age_fraction,
		"phase": randf() * TAU,
		"leave": life * randf_range(STRAY_LEAVE.x, STRAY_LEAVE.y),
		"settles": randf() < SETTLE_CHANCE,
		"side": 1.0 if randf() < 0.5 else -1.0,
		"front": randf() < FRONT_CHANCE,
	}

# where a stray is `t` seconds into its life
func _stray_position(s: Dictionary, t: float) -> Vector2:
	var leave: float = s["leave"]
	var held := minf(t, leave)			# time spent carried by the wind
	var loose := maxf(t - leave, 0.0)	# time since losing it
	var along: float = s["speed"] * held
	var across: float = sin(s["phase"] + held * TAU * STRAY_SWAY.y) * STRAY_SWAY.x
	var height: float = s["height"] + RISE * held
	if s["settles"]:
		# runs out of push, flutters down and lies where it lands
		var fall := minf(loose, SETTLE_SECONDS)
		var k := fall / SETTLE_SECONDS
		along += s["speed"] * fall * (1.0 - k * 0.5)
		across += sin(fall * TAU * 2.0) * 2.0 * (1.0 - k)
		height *= 1.0 - k * k
	else:
		# peels away sideways, curving more the longer the breeze has it
		along += s["speed"] * loose * 0.7
		across += s["side"] * 0.5 * CROSS_PULL * loose * loose
		height += RISE * loose * 2.0
	return s["ground"] + _heading_px * along + _across * across + Vector2(0, -height)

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
		"front": randf() < FRONT_CHANCE,
	}

func _process(delta: float) -> void:
	for i in _motes.size():
		_motes[i]["age"] += delta
		if _motes[i]["age"] >= _motes[i]["life"]:
			_motes[i] = _spawn()
	for i in _strays.size():
		_strays[i]["age"] += delta
		if _strays[i]["age"] >= _strays[i]["life"]:
			_strays[i] = _spawn_stray()
	queue_redraw()
	_front.queue_redraw()

func _draw() -> void:
	_paint(self, false)

# draws the motes and strays belonging to one of the two layers
func _paint(canvas: CanvasItem, front: bool) -> void:
	for m in _motes:
		if m["front"] != front:
			continue
		var t: float = m["age"]
		var alpha := _alpha_at(t, m["life"])
		if alpha <= 0.0:
			continue
		var pos: Vector2 = m["start"] + _heading_px * m["speed"] * t + Vector2(0, -RISE * t) \
			+ _across * sin(m["phase"] + t * TAU * BOB.y) * BOB.x
		var p := Vector2i(pos.round())
		_pixel(canvas, p, Color(_color, alpha))
		# a streak's tail trails behind on the 2:1 grid like the arrow, fading
		# toward its end
		var steps: int = m["dash"]
		for j in range(1, steps + 1):
			var tail := Color(_color, alpha * (1.0 - float(j) / (steps + 1)))
			_pixel(canvas, p - _step * j + Vector2i(signi(_step.x), 0), tail)
			_pixel(canvas, p - _step * j, tail)

	for s in _strays:
		if s["front"] != front:
			continue
		var t: float = s["age"]
		var alpha := _alpha_at(t, s["life"])
		if alpha <= 0.0:
			continue
		var p := Vector2i(_stray_position(s, t).round())
		var c := Color(_color.darkened(0.15), alpha)
		# two pixels that turn over as it tumbles; still once it has landed
		var tumbling: float = minf(t, s["leave"] + SETTLE_SECONDS) if s["settles"] else t
		var turn := int(tumbling * 6.0 + s["phase"]) % 3
		var other: Vector2i = [Vector2i(1, 0), Vector2i(1, -1), Vector2i(0, 1)][turn]
		_pixel(canvas, p, c)
		_pixel(canvas, p + other, c)

func _alpha_at(age: float, life: float) -> float:
	var k := age / life
	return ceilf(minf(1.0, minf(k, 1.0 - k) / FADE) * ALPHA_LEVELS) / ALPHA_LEVELS

func _pixel(canvas: CanvasItem, p: Vector2i, c: Color) -> void:
	canvas.draw_rect(Rect2(Vector2(p), Vector2.ONE), c)
