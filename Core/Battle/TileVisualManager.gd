class_name TileVisualManager
extends Node

# The single source of truth for per-effect tile colors — used by the effect
# glow (_update_effect_light) AND the directional force arrows, so an effect
# reads one color everywhere. Add an entry here to give an effect its color.
const EFFECT_COLORS: Dictionary = {
	EffectId.Id.REDHOT: Color(1.0, 0.1, 0.0, 1.0),
	#EffectId.Id.BURNING: Color(1.0, 0.5, 0.0, 1.0),
	#EffectId.Id.SOAKED: Color(0.2, 0.4, 1.0, 1.0),
	EffectId.Id.DISEASED: Color(0.5, 0.0, 0.8, 1.0),
	#EffectId.Id.ELECTRIFIED: Color(0.9, 0.9, 0.0, 1.0),
	EffectId.Id.FROZEN: Color(0.5, 0.9, 1.0, 1.0),
	EffectId.Id.MAGNETISED: Color(0.55, 0.55, 0.62, 1.0),	# magnetics — grey
	EffectId.Id.WINDY: Color(0.78, 0.95, 0.25, 1.0),		# wind — yellow-green
}

# fallback for an effect with no authored color (keeps visuals from vanishing)
const DEFAULT_EFFECT_COLOR := Color(1.0, 1.0, 1.0, 1.0)

# the tile color for an effect, from the shared EFFECT_COLORS pipeline
func get_effect_color(effect_id: EffectId.Id) -> Color:
	return EFFECT_COLORS.get(effect_id, DEFAULT_EFFECT_COLOR)

# terrain type -> [atlas_source_id, atlas_coords] for converted terrain visuals
const TERRAIN_CONVERSION_TILES: Dictionary = {
	BattleTileData.TerrainType.LAVA: [0, Vector2i(13, 5)],	# replace with actual coords
	BattleTileData.TerrainType.ASH: [0, Vector2i(0, 5)],	# replace with actual coords
	BattleTileData.TerrainType.ICE: [0, Vector2i(13, 3)],	# replace with actual coords
}

const LIGHT_Y_OFFSET: float = -8.0
const FADE_IN_SECONDS: float = 0.4	# direction arrows fading in and out

var _terrain_layers: Node2D = null
var _grid: BattleGrid = null
# only used for highlight_z, so force arrows share the overlay z-tier order
var _highlight_manager: HighlightManager = null
# the crisp front of half-step tiles
var _pit_edges: PitEdges = null

# directional force arrows (wind/magnetics), keyed per cell like _effect_lights
# so a tile refresh updates just its own arrow. Cell -> arrow Node2D.
var _effect_direction_indicators: Dictionary = {}
# directional effects that also show drifting motes over their tiles (WindDrift)
const DRIFTING_EFFECTS: Array[EffectId.Id] = [EffectId.Id.WINDY]

# effect lights — one PointLight2D per affected tile
# Vector3i -> PointLight2D
var _effect_lights: Dictionary = {}

# tweens per light — Vector3i -> Array[Tween] so we can kill them on refresh
var _effect_tweens: Dictionary = {}

# effect sprites — Vector3i -> Dictionary[EffectId.Id -> Node]
var _effect_sprites: Dictionary = {}

func setup(grid: BattleGrid, terrain_layers: Node2D, highlight_manager: HighlightManager) -> void:
	_grid = grid
	_terrain_layers = terrain_layers
	_highlight_manager = highlight_manager
	# Godot lets only 16 lights touch one drawn item, and a layer draws its
	# tiles in 16x16 blocks: past 16 lit tiles in a block the rest went dark.
	# One tile per item keeps each within the limit
	if _terrain_layers != null:
		for layer in _terrain_layers.get_children():
			if layer is TileMapLayer:
				layer.rendering_quadrant_size = 1
	_pit_edges = PitEdges.new()
	add_child(_pit_edges)
	_pit_edges.setup(grid)

# =============================================================================
# DIRECTIONAL FORCE INDICATORS (wind / magnetics)
#
# Part of the persistent effect-visual refresh (like the glow), NOT a
# handler-facing API: an effect opts in simply by setting a `direction` (not NONE)
# on its EffectInstance, and refresh() draws the matching arrow — colored from
# the shared EFFECT_COLORS pipeline and pointing that way. Handlers never touch
# the visual manager.
# =============================================================================

# Draws (or clears) this tile's force arrow. The first active effect carrying a
# non-zero direction wins; arbitration between stacked forces is a separate
# concern (see ForcedMovement). The screen-space heading is derived from
# the world delta to the neighbour cell, so it's correct under the iso skew.
func _refresh_direction_indicator(tile: BattleTileData) -> void:
	var directional: EffectInstance = null
	for instance in tile.active_effects:
		if instance.direction != Direction.NONE:
			directional = instance
			break

	if directional == null:
		_remove_direction_indicator(tile.cell)
		return
	# refresh() runs on every occupancy change: an arrow that's still right is
	# left alone, so it doesn't restart its fade each time
	var key := [directional.effect_id, directional.direction]
	var current = _effect_direction_indicators.get(tile.cell)
	if current != null and current.get_meta("key") == key:
		current.z_index = DepthOrder.tile_effect_z(_grid, tile.cell)
		for child in current.get_children():
			if child is WindDrift:
				child.set_front_z(DepthOrder.floating_z(_grid, tile.cell))
		return
	_remove_direction_indicator(tile.cell)

	var cell := tile.cell
	var arrow := DirectionArrow.new()
	arrow.setup(directional.direction, get_effect_color(directional.effect_id))
	add_child(arrow)
	# wind also gets motes drifting through the air over the tile; a child of
	# the arrow, so they share its place and layer and go when it goes
	if DRIFTING_EFFECTS.has(directional.effect_id):
		var drift := WindDrift.new()
		drift.setup(directional.direction, get_effect_color(directional.effect_id))
		drift.set_front_z(DepthOrder.floating_z(_grid, cell))
		arrow.add_child(drift)
	# onto the middle of the tile face (_cell_to_world sits near the diamond's
	# bottom), on a whole pixel so the art stays crisp; the arrow draws its own
	# heading, nothing is rotated
	arrow.global_position = (_cell_to_world(cell) + Vector2(0, -(Constants.TILE_ORIGIN_OFFSET / 2))).round()
	arrow.z_index = DepthOrder.tile_effect_z(_grid, cell)	# behind units and objects, like other tile effects
	arrow.set_meta("key", key)
	arrow.modulate.a = 0.0
	arrow.create_tween().tween_property(arrow, "modulate:a", EffectVisualStyle.ARROW_OPACITY, FADE_IN_SECONDS)
	_effect_direction_indicators[cell] = arrow

func _remove_direction_indicator(cell: Vector3i) -> void:
	if _effect_direction_indicators.has(cell):
		var arrow: Node2D = _effect_direction_indicators[cell]
		_effect_direction_indicators.erase(cell)
		var tween := arrow.create_tween()
		tween.tween_property(arrow, "modulate:a", 0.0, FADE_IN_SECONDS)
		tween.tween_callback(arrow.queue_free)

# =============================================================================
# REFLECTED GLOW — whoever occupies a lit tile is lit from below in step with it.
# Read from the grid every frame, so walking, slides, expiry and death need no
# hooks of their own.
# =============================================================================

var _glowing: Dictionary = {}	# BattleActor -> true while it has any glow

func _process(delta: float) -> void:
	if _grid == null:
		return
	var underfoot := {}		# BattleActor -> the light of its tile
	for cell in _effect_lights:
		var tile := _grid.get_tile(cell)
		if tile == null:
			continue
		var actor: BattleActor = tile.object_ref if tile.object_ref != null else tile.unit_ref
		if actor != null:
			underfoot[actor] = _effect_lights[cell]
			_glowing[actor] = true
	for actor in _glowing.keys():
		if not is_instance_valid(actor):
			_glowing.erase(actor)
			continue
		var light: PointLight2D = underfoot.get(actor)
		var color := Color.BLACK
		var strength := 0.0
		if light != null:
			color = light.color
			var pulse := clampf(inverse_lerp(EffectVisualStyle.GLOW_ENERGY_MIN, EffectVisualStyle.GLOW_ENERGY_MAX, light.energy), 0.0, 1.0)
			strength = EffectVisualStyle.ACTOR_GLOW * lerpf(EffectVisualStyle.ACTOR_GLOW_PULSE_FLOOR, 1.0, pulse)
		if not actor.follow_ground_glow(color, strength, delta):
			_glowing.erase(actor)

# =============================================================================
# EFFECT VISUALS
# =============================================================================

func refresh(tile: BattleTileData) -> void:
	_refresh_tile_effect_visuals(tile)
	_refresh_terrain_visual(tile)
	_refresh_direction_indicator(tile)
	
func _refresh_tile_effect_visuals(tile: BattleTileData) -> void:
	if tile.active_effects.is_empty():
		_remove_effect_light(tile.cell)
	else:
		_update_effect_light(tile)
		
func _refresh_terrain_visual(tile: BattleTileData) -> void:
	# restamp only into the layer the tile came from. A tile with no source layer
	# has no terrain art to swap: object tops (drawn by the object's own sprite)
	# and procedural/test tiles. Never fall back to _grid.get_layer(z). For an
	# object top that writes a full terrain block into an empty cell, a floating
	# cube over the object (a burning barrel top turned to ASH did exactly this).
	# get_layer(z) is also the wrong layer when several share an elevation
	# (Elevation3 vs Elevation3W_Bottom), so the tile would jump z bands.
	var layer: TileMapLayer = tile.source_layer
	if layer == null:
		return
	var cell_2d = Vector2i(tile.cell.x, tile.cell.y)
	var source_id := tile.atlas_source_id
	var coords := tile.atlas_coords
	var atlas := layer.tile_set.get_source(source_id) as TileSetAtlasSource
	var authored_terrain: int = atlas.get_tile_data(coords, 0).get_custom_data("terrain_type")
	if TERRAIN_CONVERSION_TILES.has(tile.terrain_type) and tile.terrain_type != authored_terrain:
		source_id = TERRAIN_CONVERSION_TILES[tile.terrain_type][0]
		coords = TERRAIN_CONVERSION_TILES[tile.terrain_type][1]
	# conversion art is full height: on a half-step tile draw it lowered
	var alternative := 0
	if tile.surface_drop > 0 and coords != tile.atlas_coords:
		alternative = _lowered_tile(layer.tile_set, source_id, coords, tile.surface_drop)
	# refresh() runs on every occupancy change, so skip the write when the
	# layer already shows this tile
	if layer.get_cell_source_id(cell_2d) == source_id and layer.get_cell_atlas_coords(cell_2d) == coords \
			and layer.get_cell_alternative_tile(cell_2d) == alternative:
		return
	layer.set_cell(cell_2d, source_id, coords, alternative)
	if tile.surface_drop > 0:
		_pit_edges.rebuild(tile)
		_resettle_occupant(tile)

# a copy of a tile that draws `drop` pixels lower, made on first use
func _lowered_tile(tile_set: TileSet, source_id: int, coords: Vector2i, drop: int) -> int:
	var atlas := tile_set.get_source(source_id) as TileSetAtlasSource
	var id := 100 + drop
	if not atlas.has_alternative_tile(coords, id):
		atlas.create_alternative_tile(coords, id)
		var full := atlas.get_tile_data(coords, 0)
		var lowered := atlas.get_tile_data(coords, id)
		lowered.texture_origin = full.texture_origin - Vector2i(0, drop)
		lowered.y_sort_origin = full.y_sort_origin
		for layer in tile_set.get_custom_data_layers_count():
			lowered.set_custom_data_by_layer_id(layer, full.get_custom_data_by_layer_id(layer))
	return id

# frozen water is stood on, thawed water waded into
func _resettle_occupant(tile: BattleTileData) -> void:
	var actor: BattleActor = tile.object_ref if tile.object_ref != null else tile.unit_ref
	if actor == null:
		return
	var feet := _cell_to_world(tile.cell) + Vector2(0, tile.stand_drop() - tile.surface_drop - LIGHT_Y_OFFSET - Constants.TILE_ORIGIN_OFFSET)
	actor.create_tween().tween_property(actor, "global_position", feet, 0.2)
	actor.refresh_footing()
		
func _update_effect_light(tile: BattleTileData) -> void:
	# kill existing tweens for this cell
	if _effect_tweens.has(tile.cell):
		for tween in _effect_tweens[tile.cell]:
			if tween and tween.is_valid():
				tween.kill()
	_effect_tweens[tile.cell] = []

	# get or create the light
	var light: PointLight2D
	if _effect_lights.has(tile.cell):
		light = _effect_lights[tile.cell]
	else:
		light = _create_light(tile.cell)
		_effect_lights[tile.cell] = light

	# build color list from active effects
	var colors: Array[Color] = []
	for instance in tile.active_effects:
		if EFFECT_COLORS.has(instance.effect_id):
			colors.append(EFFECT_COLORS[instance.effect_id])

	if colors.is_empty():
		_remove_effect_light(tile.cell)
		return

	# start pulse tween
	var pulse_tween = light.create_tween().set_loops()
	pulse_tween.tween_property(light, "energy", EffectVisualStyle.GLOW_ENERGY_MAX, EffectVisualStyle.GLOW_PULSE_SECONDS)
	pulse_tween.tween_property(light, "energy", EffectVisualStyle.GLOW_ENERGY_MIN, EffectVisualStyle.GLOW_PULSE_SECONDS)
	_effect_tweens[tile.cell].append(pulse_tween)

	# start color cycle tween if multiple effects
	if colors.size() > 1:
		var color_tween = light.create_tween().set_loops()
		for color in colors:
			color_tween.tween_property(light, "color", color, EffectVisualStyle.GLOW_COLOR_SECONDS)
		_effect_tweens[tile.cell].append(color_tween)
	else:
		light.color = colors[0]

func _create_light(cell: Vector3i) -> PointLight2D:
	var world_pos = _cell_to_world(cell)

	var light = PointLight2D.new()
	light.global_position = world_pos
	light.texture = load("res://Assets/Sprites/Tilesets/DiamondHighlight_Blue.png")
	light.texture_scale = EffectVisualStyle.GLOW_SCALE
	light.energy = EffectVisualStyle.GLOW_ENERGY_MIN
	light.blend_mode = Light2D.BLEND_MODE_ADD
	light.z_index = DepthOrder.light_z(cell)
	add_child(light)
	return light

func _remove_effect_light(cell: Vector3i) -> void:
	if _effect_tweens.has(cell):
		for tween in _effect_tweens[cell]:
			if tween and tween.is_valid():
				tween.kill()
		_effect_tweens.erase(cell)

	if _effect_lights.has(cell):
		_effect_lights[cell].queue_free()
		_effect_lights.erase(cell)

func _cell_to_world(cell: Vector3i) -> Vector2:
	var layer = _grid.get_layer(cell.z)
	if layer == null:
		return Vector2.ZERO
	var world = layer.to_global(layer.map_to_local(Vector2i(cell.x, cell.y)))
	world.y += LIGHT_Y_OFFSET
	var tile: BattleTileData = _grid.get_tile(cell)
	if tile != null:
		world.y += tile.surface_drop
	return world

func play_effect_apply_animation(tile: BattleTileData, effect_id: EffectId.Id) -> void:
	DebugLog.effects("spawning %s at cell %s (world %s)" % [EffectId.Id.keys()[effect_id], tile.cell, _cell_to_world(tile.cell)])
	var scene_file: PackedScene = EffectSceneRegistry.get_scene(effect_id)
	if not scene_file:
		return
	var scene: Node2D = scene_file.instantiate()
	add_child(scene)
	scene.modulate.a = 0
	scene.global_position += _cell_to_world(tile.cell)
	scene.global_position.y -= Constants.TILE_ORIGIN_OFFSET
	var tween = create_tween()
	tween.tween_property(scene, "modulate:a", 1, 0.2)
	await tween.finished
	scene.z_as_relative = false
	# one z-slot below where an actor standing here would draw — a tile effect
	# sits under, not on top of, a unit or object occupying the same tile. On an
	# object's top tile the surface IS the object sprite, so it draws just above
	# it (DepthOrder.tile_effect_z).
	scene.z_index = DepthOrder.tile_effect_z(_grid, tile.cell)
	if not _effect_sprites.has(tile.cell):
		_effect_sprites[tile.cell] = {}
	_effect_sprites[tile.cell][effect_id] = scene

func play_effect_remove_animation(tile: BattleTileData, effect_id: EffectId.Id, reason: EffectExecutor.RemovalReason) -> void:
	if not _effect_sprites.has(tile.cell) or not _effect_sprites[tile.cell].has(effect_id):
		return
	var scene: Node2D = _effect_sprites[tile.cell][effect_id]
	scene.play("fade")
	var tween = create_tween()
	tween.tween_property(scene, "modulate:a", 0, Constants.FADE_TIMER)
	await tween.finished
	scene.queue_free()
	_effect_sprites[tile.cell].erase(effect_id)
	if _effect_sprites[tile.cell].is_empty():
		_effect_sprites.erase(tile.cell)
