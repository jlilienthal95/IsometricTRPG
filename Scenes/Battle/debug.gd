extends Node2D

# =============================================================================
# Debug tools: grid overlay, hover inspector, and a tile-effect/terrain panel
# that operates on a click-and-drag multi-tile selection.
#
# The debug panel bypasses BattleManager's state machine entirely (it calls
# EffectExecutor/BattleGrid directly). Every panel action goes through _run():
# by default the CinematicDirector runs in quick mode, so changes land at once
# with no camera beats; with "Play cinematics" on, the beats play and the HUD
# is restored afterwards (in real gameplay that's BattleUI._on_state_changed()'s
# job, triggered by a state transition, but no state transition happens here).
# =============================================================================

var show_grid: bool = false
var debug_mode: bool = false

# every cell currently selected for a debug operation — populated by
# click-and-drag in _unhandled_input. Empty means nothing selected.
var _selected_cells: Array[Vector3i] = []
var _dragging: bool = false

var _debug_panel: DebugPanel = null
var _battle_grid: BattleGrid = null
var _effect_executor: EffectExecutor = null
var _unit_mover: UnitMover = null
var _tile_visual_manager: TileVisualManager = null
var _highlight_manager: HighlightManager = null
var _battle_ui: BattleUI = null
var _cinematic_director: CinematicDirector = null
var _reference_layer: TileMapLayer = null
var _input_handler: Node = null
var _hover_label: RichTextLabel = null
var _hovered_xy: Vector2i = Vector2i(999999, 999999)	# last cell the cursor was over
var _hover_refresh_left: float = 0.0

const HOVER_FONT_SIZE := 8
const HOVER_REFRESH_SECONDS := 0.25	# re-read while hovering so countdowns stay live
# section colors for the hover inspector
const C_HEAD := "#ffd84d"	# coordinates / section titles
const C_DIM := "#9aa3ad"		# labels, secondary values
const C_GOOD := "#7ee787"	# player, walkable
const C_BAD := "#ff7b72"		# enemy, blocked, expiring
const C_FX := "#79c0ff"		# effect names

func _ready() -> void:
	_battle_grid = get_parent().get_node("BattleGrid")
	_effect_executor = get_parent().get_node("EffectExecutor")
	_unit_mover = get_parent().get_node("UnitMover")
	_tile_visual_manager = get_parent().get_node("TileVisualManager")
	_highlight_manager = get_parent().get_node("HighlightManager")
	_battle_ui = get_parent().get_node("CanvasLayer/BattleUI")
	_reference_layer = get_parent().get_node("TerrainLayers/Elevation1")
	_input_handler = get_parent().get_node("InputHandler")
	_debug_panel = get_parent().get_node("CanvasLayer/DebugPanel")
	_debug_panel.terrain_selected.connect(_on_terrain_selected)
	_debug_panel.effect_applied.connect(_on_effect_applied)
	_debug_panel.effect_removed.connect(_on_effect_removed)
	_debug_panel.effects_cleared.connect(_on_effects_cleared)
	_debug_panel.walkable_toggled.connect(_on_walkable_toggled)
	_debug_panel.tick_requested.connect(func(): await _run(_tick_selected_tiles, {"kind": "tick"}))
	_debug_panel.visible = false
	
	var canvas = CanvasLayer.new()
	canvas.layer = 100  # above everything
	add_child(canvas)
	
	# hover inspector: one BBCode label with a built-in drop shadow (replaces the
	# old pair of stacked Labels), sized to its content
	_hover_label = RichTextLabel.new()
	_hover_label.position = Vector2(10, 10)
	_hover_label.bbcode_enabled = true
	_hover_label.fit_content = true
	_hover_label.autowrap_mode = TextServer.AUTOWRAP_OFF
	_hover_label.scroll_active = false
	_hover_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for font_size_name in ["normal_font_size", "bold_font_size", "mono_font_size"]:
		_hover_label.add_theme_font_size_override(font_size_name, HOVER_FONT_SIZE)
	_hover_label.add_theme_color_override("default_color", Color.WHITE)
	_hover_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.9))
	_hover_label.add_theme_constant_override("shadow_offset_x", 1)
	_hover_label.add_theme_constant_override("shadow_offset_y", 1)
	# translucent backing panel so the text stays legible over busy map art
	var panel := StyleBoxFlat.new()
	panel.bg_color = Color(0.05, 0.06, 0.08, 0.72)
	panel.set_corner_radius_all(2)
	panel.content_margin_left = 4
	panel.content_margin_right = 4
	panel.content_margin_top = 2
	panel.content_margin_bottom = 2
	_hover_label.add_theme_stylebox_override("normal", panel)
	_hover_label.visible = show_grid
	canvas.add_child(_hover_label)
	_input_handler.cell_hovered.connect(func(cell):
		_hovered_xy = cell
		_refresh_hover()
	)

func _process(delta: float) -> void:
	if not show_grid:
		return
	# effects tick, units move and terrain converts while the cursor sits still,
	# so the inspector re-reads the hovered tile on a short timer
	_hover_refresh_left -= delta
	if _hover_refresh_left <= 0.0:
		_hover_refresh_left = HOVER_REFRESH_SECONDS
		_refresh_hover()

func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_home"):
		show_grid = not show_grid
		_hover_label.visible = show_grid
		_refresh_hover()
		queue_redraw()
	if event.is_action_pressed("debug_toggle"):
		debug_mode = not debug_mode
		_debug_panel.visible = debug_mode
		_input_handler.set_process_unhandled_input(not debug_mode)
		if not debug_mode:
			_clear_selection()

# =============================================================================
# INPUT — click-and-drag builds up _selected_cells; releasing the mouse ends
# the drag but leaves the selection in place until the next click starts a
# new one. Right-click clears the current selection.
# =============================================================================

func _unhandled_input(event: InputEvent) -> void:
	if not debug_mode:
		return

	if event is InputEventMouseButton:
		if _debug_panel.visible and _debug_panel.get_global_rect().has_point(get_viewport().get_mouse_position()):
			return  # clicks over the panel itself never touch the grid

		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				_dragging = true
				_clear_selection()
				_try_add_cell_at_screen_pos(event.global_position)
			else:
				_dragging = false

		elif event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			_clear_selection()

	elif event is InputEventMouseMotion and _dragging:
		_try_add_cell_at_screen_pos(event.global_position)

	if event.is_action_pressed("ui_accept"):
		await _run(_tick_selected_tiles, {"kind": "tick"})

# resolves the tile under screen_pos and adds it to the selection if it
# isn't already there (drag can pass back over the same tile repeatedly).
func _try_add_cell_at_screen_pos(screen_pos: Vector2) -> void:
	var tile := _resolve_tile_at_screen_pos(screen_pos)
	if tile == null:
		return
	if _selected_cells.has(tile.cell):
		return
	_selected_cells.append(tile.cell)
	_debug_panel.refresh_selection_info(_selected_cells, _battle_grid)
	_refresh_selection_highlight()

# shared click/drag tile resolution — was duplicated inline in the old
# single-click handler; now used by both click and drag-motion.
func _resolve_tile_at_screen_pos(screen_pos: Vector2) -> BattleTileData:
	var mouse_pos = _reference_layer.get_global_mouse_position()
	var local_pos = _reference_layer.to_local(mouse_pos)
	local_pos.y += Constants.TILE_ORIGIN_OFFSET
	var map_pos = _reference_layer.local_to_map(local_pos)
	return _battle_grid.get_tile_at_highest_elevation(map_pos)

func _clear_selection() -> void:
	_selected_cells.clear()
	_highlight_manager.clear_highlights()
	_debug_panel.refresh_selection_info(_selected_cells, _battle_grid)
	queue_redraw()

# reuses HighlightManager's existing move-range highlight rather than a
# separate debug-only highlight system — every selected cell renders as a
# normal (non-red) highlight since "invalid" has no meaning here.
# get_parent() is battle_scene, which already exposes grid_to_world exactly
# as every other Callable-based caller in the project expects it.
func _refresh_selection_highlight() -> void:
	var cells: Dictionary = {}
	for cell in _selected_cells:
		cells[cell] = true
	_highlight_manager.show_move_range(cells, get_parent().grid_to_world)
	queue_redraw()

# =============================================================================
# ACTIONS — all operate over the full selection, not a single tile
# =============================================================================

# runs one panel action over the selection, then shows what it did and why
# (DebugExplainer diffs every tile and actor before/after). Quick (the
# default): the director skips every staged beat, so nothing pans, zooms or
# hides the HUD; effect visuals still play. With "Play cinematics" on, the
# beats play as in a real turn and the HUD is restored once the last one is
# done (apply_effect's await only covers the handler's immediate resolve, not
# the beats it queues). `info` describes the action for the explanation:
# { kind, effect_id, direction }.
func _run(action: Callable, info: Dictionary) -> void:
	if _selected_cells.is_empty():
		return
	var director := _get_cinematic_director()
	var quick: bool = director != null and not _debug_panel.play_cinematics
	var explainer := DebugExplainer.new()
	explainer.begin(_battle_grid, _effect_executor)
	if quick:
		director.quick = true
	await action.call()
	if quick:
		director.quick = false
	if director != null:
		await director.wait_until_idle()
	info["cells"] = _selected_cells.duplicate()
	info["targets"] = _targets().map(DebugExplainer.key_of)
	_debug_panel.show_explanation(explainer.finish(info))
	_debug_panel.refresh_selection_info(_selected_cells, _battle_grid)
	if not quick:
		await _battle_ui.fade_in()

func _selected_tiles() -> Array[BattleTileData]:
	var tiles: Array[BattleTileData] = []
	for cell in _selected_cells:
		var tile := _battle_grid.get_tile(cell)
		if tile != null:
			tiles.append(tile)
	return tiles

# the units standing on the selected tiles (riders on object tops included)
func _selected_units() -> Array[Unit]:
	var units: Array[Unit] = []
	for tile in _selected_tiles():
		var unit = tile.unit_ref
		if unit is Unit and is_instance_valid(unit) and not units.has(unit):
			units.append(unit)
	return units

# what the panel's "On" choice points the effect actions at: tiles, the units
# on them, or both (tiles first, so a unit sees its tile's effect land first)
func _targets() -> Array:
	var out: Array = []
	if _debug_panel.target != DebugPanel.Target.UNITS:
		out.append_array(_selected_tiles())
	if _debug_panel.target != DebugPanel.Target.TILES:
		out.append_array(_selected_units())
	return out

# tiles tick as on the terrain turn; units as at the end of their own turn
# (turn-end hook, then the countdown), so each behaves as it does in play
func _tick_selected_tiles() -> void:
	var context = EffectContext.create(_battle_grid, _unit_mover, _effect_executor)
	for target in _targets():
		if target is Unit:
			await BattleManager._process_unit_turn_end_effects(target)
			continue
		for instance in target.active_effects.duplicate():
			await _effect_executor.process_tick(target, instance, context, true)
	BattleManager.current_state = BattleManager.BattleState.ACTION_SELECT

func _on_terrain_selected(terrain_type: int) -> void:
	await _run(func():
		for tile in _selected_tiles():
			tile.terrain_type = terrain_type
			_tile_visual_manager.refresh(tile)
	, {"kind": "terrain"})

# `direction` is the panel's chosen heading (ZERO for none): handed to the
# effect through its context, exactly as a cast or a map hazard would
func _on_effect_applied(effect_id: EffectId.Id, direction: Direction.Cardinal) -> void:
	await _run(func():
		var context := EffectContext.create(_battle_grid, _unit_mover, _effect_executor)
		context.direction = direction
		for target in _targets():
			await _effect_executor.apply_effect(target, effect_id, -1, context)
	, {"kind": "apply", "effect_id": effect_id, "direction": direction})

func _on_effect_removed(effect_id: EffectId.Id) -> void:
	await _run(func():
		for target in _targets():
			if target.has_effect(effect_id):
				await _effect_executor.remove_effect(target, effect_id)
	, {"kind": "remove", "effect_id": effect_id})

func _on_effects_cleared() -> void:
	await _run(func():
		for target in _targets():
			var effects: Array = target.active_effects if target is BattleTileData else target.data.active_effects
			for instance in effects.duplicate():
				if target.has_effect(instance.effect_id):	# an earlier removal may have taken it
					await _effect_executor.remove_effect(target, instance.effect_id)
	, {"kind": "clear"})

func _on_walkable_toggled(value: bool) -> void:
	await _run(func():
		for tile in _selected_tiles():
			tile.is_walkable = value
	, {"kind": "walkable"})

# =============================================================================
# DRAWING
# =============================================================================

func _draw() -> void:
	if not show_grid:
		return
	# selection highlighting is handled by HighlightManager now (see
	# _refresh_selection_highlight) — this just draws the plain grid outline
	for cell in _battle_grid.get_all_cells():
		var local_pos = _reference_layer.map_to_local(Vector2i(cell.x, cell.y))
		var world_pos = _reference_layer.to_global(local_pos)
		world_pos.y -= Constants.TILE_ORIGIN_OFFSET
		var top = world_pos + Vector2(0, -8)
		var right = world_pos + Vector2(16, 0)
		var bottom = world_pos + Vector2(0, 8)
		var left = world_pos + Vector2(-16, 0)
		draw_polyline(PackedVector2Array([top, right, bottom, left, top]), Color.WHITE, 1.0)

# =============================================================================
# HOVER INSPECTOR (G): everything about the top tile under the cursor, grouped
# as TILE / EFFECTS / OCCUPANTS / RENDER. Read-only, rebuilt from live data.
# =============================================================================

func _refresh_hover() -> void:
	if _hover_label != null and show_grid:
		_hover_label.text = _get_hover_text(_hovered_xy)

func _get_hover_text(cell: Vector2i) -> String:
	if not show_grid:
		return ""
	var tile = _battle_grid.get_tile_at_highest_elevation(cell)
	if tile == null:
		return _c(C_DIM, "(%d, %d)  no tile" % [cell.x, cell.y])
	var lines: Array[String] = []
	lines.append_array(_hover_tile_section(tile))
	lines.append_array(_hover_effects_section(tile))
	lines.append_array(_hover_occupants_section(tile))
	lines.append_array(_hover_render_section(tile))
	return "\n".join(lines)

# --- TILE: where it is and what it's made of ---
func _hover_tile_section(tile: BattleTileData) -> Array[String]:
	var c := tile.cell
	var head := _c(C_HEAD, "[b](%d, %d, %d)[/b]" % [c.x, c.y, c.z]) + "  " + _terrain_name(tile.terrain_type)
	# base_terrain_type is only meaningful while a reversible conversion is active
	for inst in tile.active_effects:
		var handler = EffectRegistry.get_handler(inst.effect_id)
		if handler != null and handler.get_effect_config().reverts_terrain_on_removal:
			head += _c(C_DIM, "  (was %s)" % _terrain_name(tile.base_terrain_type))
			break
	var flags: Array[String] = []
	flags.append(_c(C_GOOD, "walkable") if _battle_grid.is_walkable(c) else _c(C_BAD, "blocked"))
	if tile.is_object_top:
		flags.append(_c(C_FX, "object top"))
	return [head, "  " + _c(C_DIM, " · ").join(flags)]

# --- EFFECTS: each active effect with its timers and what happens when they run out ---
func _hover_effects_section(tile: BattleTileData) -> Array[String]:
	var lines: Array[String] = [_section("EFFECTS")]
	if tile.active_effects.is_empty():
		lines.append("  " + _c(C_DIM, "none"))
		return lines
	for inst in tile.active_effects:
		lines.append("  " + _describe_tile_effect(inst))
	return lines

func _describe_tile_effect(inst: EffectInstance) -> String:
	var parts: Array[String] = [_c(C_FX, _effect_name(inst.effect_id))]
	var handler = EffectRegistry.get_handler(inst.effect_id)
	var config: EffectConfig = handler.get_effect_config() if handler != null else null

	# how many more ticks until this effect ends, and how it ends. Mirrors
	# EffectHandler._resolve_tile_propagation: decrement-first effects end when
	# rounds hit 0; the rest end at DURATION_THRESHOLD_TICKS (or rounds, if sooner).
	var ticks_left := -1
	if config != null and config.decrement_before_propagation:
		ticks_left = inst.rounds_remaining
	else:
		var threshold: int = EffectRules.DURATION_THRESHOLD_TICKS.get(inst.effect_id, -1)
		if threshold >= 0:
			ticks_left = maxi(0, threshold - inst.ticks_active)
		if inst.rounds_remaining > 0:
			ticks_left = inst.rounds_remaining if ticks_left < 0 else mini(ticks_left, inst.rounds_remaining)

	if ticks_left < 0:
		parts.append(_c(C_DIM, "permanent"))
	else:
		parts.append(_c(C_BAD if ticks_left <= 1 else C_DIM, "%d tick%s left" % [ticks_left, "" if ticks_left == 1 else "s"]))
	parts.append(_c(C_DIM, "active %d" % inst.ticks_active))

	if config != null and config.converts_terrain >= 0:
		var into := _terrain_name(config.converts_terrain)
		if config.converts_instantly:
			parts.append(_c(C_DIM, "converted → ") + into)
		elif config.converts_on_threshold and ticks_left >= 0:
			parts.append(_c(C_DIM, "→ ") + into + _c(C_DIM, " in %d" % ticks_left))
		if config.reverts_terrain_on_removal:
			parts.append(_c(C_DIM, "reverts on removal"))
	if config != null and config.spreads_to_tile_on_turn_end and inst.ticks_active < config.min_ticks_before_spread:
		parts.append(_c(C_DIM, "spreads in %d" % (config.min_ticks_before_spread - inst.ticks_active)))
	if inst.direction != Direction.NONE:
		parts.append(_c(C_DIM, "dir %s" % Direction.name_of(inst.direction)))
	if handler == null:
		parts.append(_c(C_BAD, "NO HANDLER"))
	return _c(C_DIM, " · ").join(parts)

# --- OCCUPANTS: unit and/or object on this tile (or the object under a top tile) ---
func _hover_occupants_section(tile: BattleTileData) -> Array[String]:
	var lines: Array[String] = [_section("OCCUPANTS")]
	var object: BattleObject = tile.object_ref
	var object_note := ""
	if object == null and tile.is_object_top:
		object = _object_under_top(tile.cell)
		object_note = _c(C_DIM, " (below)")
	if tile.unit_ref == null and object == null:
		lines.append("  " + _c(C_DIM, "empty"))
		return lines
	if tile.unit_ref != null:
		lines.append("  " + _describe_actor(tile.unit_ref, "Unit"))
	if object != null:
		lines.append("  " + _describe_actor(object, "Object") + object_note)
	return lines

func _describe_actor(actor: BattleActor, kind: String) -> String:
	var data: BattleActorData = actor.data
	var name_text: String = data.name if data is UnitData else (data.object_name if data is BattleObjectData else str(actor.name))
	var team: String = BattleActorData.Type.keys()[data.type]
	var team_color := C_GOOD if data.type == BattleActorData.Type.PLAYER else (C_BAD if data.type == BattleActorData.Type.ENEMY else C_DIM)
	var parts: Array[String] = [
		_c(C_DIM, kind) + " [b]" + name_text + "[/b]",
		_c(team_color, team),
		"HP %d/%d" % [data.current_hp, data.max_hp],
	]
	if data is UnitData:
		parts.append("MP %d/%d" % [data.current_mp, data.max_mp])
	if data is BattleObjectData:
		parts.append(_c(C_DIM, "stand-on top" if data.is_walkable else "blocks"))
	if data.is_dead:
		parts.append(_c(C_BAD, "DEAD"))
	var fx: Array[String] = []
	for inst in data.active_effects:
		var rounds := "∞" if inst.rounds_remaining < 0 else str(inst.rounds_remaining)
		fx.append(_c(C_FX, _effect_name(inst.effect_id)) + _c(C_DIM, " " + rounds))
	if not fx.is_empty():
		parts.append(", ".join(fx))
	return _c(C_DIM, " · ").join(parts)

# a walkable object's top tile sits "straight up" from its base: (x-h, y-h, z+h)
func _object_under_top(top: Vector3i) -> BattleObject:
	for h in range(1, 5):
		var object := _battle_grid.get_object_at(Vector3i(top.x + h, top.y + h, top.z - h))
		if object != null and object.data.is_walkable and object.data.height == h:
			return object
	return null

# --- RENDER: which layer draws it and what occludes it (z-order debugging) ---
func _hover_render_section(tile: BattleTileData) -> Array[String]:
	var parts: Array[String] = []
	if tile.source_layer != null:
		parts.append("%s z%d" % [tile.source_layer.name, tile.source_layer.z_index])
	else:
		parts.append("no layer")
	var occluders: Array = _battle_grid.occlusion_map.get(tile.cell, [])
	if occluders.is_empty():
		parts.append("unoccluded")
	else:
		parts.append("%d occluder%s, lowest z%d" % [occluders.size(), "" if occluders.size() == 1 else "s", occluders[occluders.size() - 1].z])
	return [_section("RENDER"), "  " + _c(C_DIM, " · ".join(parts))]

# --- formatting helpers ---
func _section(title: String) -> String:
	return _c(C_HEAD, title)

func _c(color: String, text: String) -> String:
	return "[color=%s]%s[/color]" % [color, text]

func _terrain_name(terrain: int) -> String:
	return BattleTileData.TerrainType.keys()[terrain] if terrain >= 0 else "?"

func _effect_name(effect_id: int) -> String:
	return EffectId.Id.keys()[effect_id]

func _get_cinematic_director() -> CinematicDirector:
	if _cinematic_director == null:
		_cinematic_director = get_parent().get_node_or_null("CinematicDirector")
	return _cinematic_director
