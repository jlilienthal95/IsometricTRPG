class_name DirectionArrow
extends Node2D

# The heading marker drawn on a tile carrying a directional effect (WINDY).
#
# Pixel art, generated: each chevron is shaped on the GROUND (in grid space,
# pointing along the heading) and projected into the isometric view before
# being rasterized, so it lies flat on the tile and its arms run exactly along
# the tile axes (2:1 pixel steps) instead of being a flat shape rotated toward
# the next tile. Rendered as a small nearest-filtered texture, so it scales up
# with the same chunky pixels as the rest of the art.
#
# Motion: STREAKS chevrons stream across the tile toward the heading, stepping
# one whole isometric pixel step at a time (2 across, 1 up/down), fading in at
# the back edge and out at the front.

const CYCLE_SECONDS := 1.4
const STREAKS := 2
const TRAVEL_STEPS := 4			# each chevron travels from -4 to +4 steps (one step = 2 px across, 1 px down)
const FADE := 0.3				# fraction of the trip spent fading in / out
const ALPHA_LEVELS := 4.0		# fades step through a few alpha levels, not a smooth ramp
const OPACITY := 0.8			# drawn over units, so they show through it

# texture size; even, so a centered sprite sits on whole pixels
const SIZE := Vector2i(24, 14)
# the chevron, in tile units on the ground (1 = one tile step), u along the
# heading, v across it: tip at (TIP, 0), arms back to (TIP - LENGTH, ±SPREAD)
const TIP := 0.2
const LENGTH := 0.24
const SPREAD := 0.26
const THICKNESS := 0.06

static var _textures: Dictionary = {}	# "dir|color" -> ImageTexture

var _sprites: Array[Sprite2D] = []
var _step := Vector2i.ZERO		# screen pixels per travel step along the heading
var _time := 0.0

func setup(heading: Direction.Cardinal, color: Color) -> void:
	var offset := Direction.to_vector(heading)
	# grid (dx, dy) projects to screen ((dx - dy) * 16, (dx + dy) * 8); one
	# travel step is an eighth of that: a whole 2:1 pixel step
	modulate.a = OPACITY	# on the node, so overlapping chevrons don't double up
	_step = Vector2i((offset.x - offset.y) * 2, offset.x + offset.y)
	var texture := texture_for(heading, color)
	for i in STREAKS:
		var sprite := Sprite2D.new()
		sprite.texture = texture
		sprite.texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST
		add_child(sprite)
		_sprites.append(sprite)
	_update()

func _process(delta: float) -> void:
	_time += delta
	_update()

func _update() -> void:
	for i in _sprites.size():
		var phase := fposmod(_time / CYCLE_SECONDS + float(i) / STREAKS, 1.0)
		var k := roundi(lerpf(-TRAVEL_STEPS, TRAVEL_STEPS, phase))
		_sprites[i].position = Vector2(_step * k)
		var fade := minf(1.0, minf(phase, 1.0 - phase) / FADE)
		_sprites[i].modulate.a = ceilf(fade * ALPHA_LEVELS) / ALPHA_LEVELS

# --- the pixel art ----------------------------------------------------------------

static func texture_for(heading: Direction.Cardinal, color: Color) -> ImageTexture:
	var key := "%d|%s" % [heading, color.to_html()]
	if _textures.has(key):
		return _textures[key]
	var fill := color.lerp(Color.WHITE, 0.55)
	var outline := Color(color.darkened(0.65), 0.75)
	var image := Image.create(SIZE.x, SIZE.y, false, Image.FORMAT_RGBA8)
	var inside := {}
	var offset := Direction.to_vector(heading)
	var h := Vector2(offset.x, offset.y)
	var across := Vector2(-h.y, h.x)
	for y in SIZE.y:
		for x in SIZE.x:
			# pixel center -> ground (grid) coordinates around the tile center
			var sx := x + 0.5 - SIZE.x / 2.0
			var sy := y + 0.5 - SIZE.y / 2.0
			var ground := Vector2(sx / 32.0 + sy / 16.0, sy / 16.0 - sx / 32.0)
			if _on_chevron(ground.dot(h), ground.dot(across)):
				inside[Vector2i(x, y)] = true
				image.set_pixel(x, y, fill)
	# a one-pixel dark rim around the fill so it reads on any ground
	for y in SIZE.y:
		for x in SIZE.x:
			var p := Vector2i(x, y)
			if inside.has(p):
				continue
			for n in [Vector2i(1, 0), Vector2i(-1, 0), Vector2i(0, 1), Vector2i(0, -1)]:
				if inside.has(p + n):
					image.set_pixel(x, y, outline)
					break
	var texture := ImageTexture.create_from_image(image)
	_textures[key] = texture
	return texture

static func _on_chevron(u: float, v: float) -> bool:
	var tip := Vector2(TIP, 0.0)
	var point := Vector2(u, v)
	for side in [-1.0, 1.0]:
		var tail := Vector2(TIP - LENGTH, SPREAD * side)
		if _distance_to_segment(point, tip, tail) <= THICKNESS:
			return true
	return false

static func _distance_to_segment(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var t := clampf((p - a).dot(ab) / ab.length_squared(), 0.0, 1.0)
	return p.distance_to(a + ab * t)
