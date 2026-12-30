class_name DebugPanel
extends PanelContainer

# The debug editing panel (toggle with `). Acts on the tiles selected by
# click-dragging on the map (debug.gd owns the selection and does the work;
# this panel only collects choices and reports them as signals).
#
#   pick an effect (one grid, one choice) -> optional heading -> what it goes
#   on (the tiles, the units standing on them, or both) -> Apply / Remove
#   Clear all strips every effect from the chosen targets
#   click a terrain to set it, toggle walkable, Tick runs one effect tick
#
# Built entirely in code. No popups (OptionButton etc.): the panel is drawn at
# 0.25 scale for crisp text, and popup windows don't inherit that scale.
# Per-tile detail lives in the hover inspector (G), not here.

signal effect_applied(effect_id: EffectId.Id, direction: Direction.Cardinal)
signal effect_removed(effect_id: EffectId.Id)
signal effects_cleared
signal terrain_selected(terrain_type: int)
signal walkable_toggled(value: bool)
signal tick_requested

const FONT_SIZE := 13
const SMALL_FONT_SIZE := 11
const MARGIN := 4.0				# gap to the screen edge, in viewport pixels
const BUTTON_WIDTH := 132.0
const EFFECT_COLUMNS := 3
const TERRAIN_COLUMNS := 6
const EFFECT_ROWS_VISIBLE := 4		# the effect grid scrolls (wheel) past this
const ROW_HEIGHT := 26.0
const LOG_LINES := 5			# what-happened lines shown; the rest are summarised
const C_HEAD := Color("#ffd84d")
const C_DIM := Color("#9aa3ad")

# false (default): debug actions happen at once, with no camera pans, zooms
# or letterbox beats. Visuals (a fire sprite, a gust arrow) still appear.
var play_cinematics: bool = false

var _selected_effect: EffectId.Id = EffectId.Id.NONE
var _heading: Direction.Cardinal = Direction.Cardinal.NONE

# what Apply / Remove / Clear all / Tick act on: the selected tiles, the units
# standing on them, or both
enum Target { TILES, UNITS, BOTH }
var target: Target = Target.TILES
var _has_selection := false

var _title: Label
var _summary: RichTextLabel
var _log: RichTextLabel
var _apply_button: Button
var _remove_button: Button
var _clear_button: Button
var _tick_button: Button
var _walkable_toggle: Button
var _selection_buttons: Array[Button] = []	# disabled while nothing is selected

func _ready() -> void:
	add_theme_stylebox_override("panel", _panel_style())
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	add_child(column)

	column.add_child(_build_header())
	_summary = _rich_label()
	column.add_child(_summary)
	_log = _rich_label()
	_log.visible = false
	column.add_child(_log)
	column.add_child(HSeparator.new())
	column.add_child(_section_label("EFFECT"))
	column.add_child(_build_effect_grid())
	column.add_child(_build_heading_row())
	column.add_child(_build_target_row())
	column.add_child(_build_effect_actions())
	column.add_child(HSeparator.new())
	column.add_child(_section_label("TERRAIN  (click to set)"))
	column.add_child(_build_terrain_grid())
	column.add_child(_build_tile_row())

	resized.connect(_place)
	get_viewport().size_changed.connect(_place)
	_place()
	refresh_selection_info([], null)

# --- layout -------------------------------------------------------------------

# pinned to the top-right corner (the hover inspector owns the top-left)
func _place() -> void:
	var screen := get_viewport_rect().size
	position = Vector2(screen.x - size.x * scale.x - MARGIN, MARGIN)

func _build_header() -> Control:
	var row := HBoxContainer.new()
	_title = Label.new()
	_title.add_theme_font_size_override("font_size", FONT_SIZE + 2)
	_title.add_theme_color_override("font_color", C_HEAD)
	_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_title)
	var cinematics := Button.new()
	cinematics.toggle_mode = true
	cinematics.button_pressed = play_cinematics
	cinematics.tooltip_text = "off: debug changes apply instantly, no camera beats"
	_small(cinematics)
	_style_toggle(cinematics)
	var label_for := func(on: bool): return "Cinematics: " + ("on" if on else "off")
	cinematics.text = label_for.call(play_cinematics)
	cinematics.toggled.connect(func(on):
		play_cinematics = on
		cinematics.text = label_for.call(on))
	row.add_child(cinematics)
	return row

func _build_effect_grid() -> Control:
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size = Vector2(BUTTON_WIDTH * EFFECT_COLUMNS + 16, ROW_HEIGHT * EFFECT_ROWS_VISIBLE)
	var grid := GridContainer.new()
	grid.columns = EFFECT_COLUMNS
	scroll.add_child(grid)
	var group := ButtonGroup.new()
	for key in EffectId.Id.keys():
		if key == "NONE":
			continue
		var id: EffectId.Id = EffectId.Id[key]
		var button := _toggle(key, group)
		# tinted with the effect's tile color, where it has one
		var tint: Color = TileVisualManager.EFFECT_COLORS.get(id, Color.WHITE)
		button.add_theme_color_override("font_color", tint.lerp(Color.WHITE, 0.45))
		button.add_theme_color_override("font_pressed_color", Color.WHITE)
		button.pressed.connect(func(): _select_effect(id))
		grid.add_child(button)
	return scroll

func _build_heading_row() -> Control:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = "Heading"
	label.custom_minimum_size.x = 70
	_small(label)
	label.add_theme_color_override("font_color", C_DIM)
	row.add_child(label)
	var group := ButtonGroup.new()
	for key in Direction.Cardinal.keys():
		var value: Direction.Cardinal = Direction.Cardinal[key]
		var button := _toggle("—" if key == "NONE" else key, group)
		button.custom_minimum_size.x = 48
		button.tooltip_text = "no heading" if key == "NONE" else "applied heading %s (directional effects like WINDY)" % key
		button.button_pressed = value == _heading
		button.pressed.connect(func(): _heading = value)
		row.add_child(button)
	return row

func _build_target_row() -> Control:
	var row := HBoxContainer.new()
	var label := Label.new()
	label.text = "On"
	label.custom_minimum_size.x = 70
	_small(label)
	label.add_theme_color_override("font_color", C_DIM)
	row.add_child(label)
	var group := ButtonGroup.new()
	for key in Target.keys():
		var value: Target = Target[key]
		var button := _toggle(key.capitalize(), group)
		button.custom_minimum_size.x = BUTTON_WIDTH * 0.75
		_small(button)
		button.button_pressed = value == target
		button.pressed.connect(func(): target = value)
		row.add_child(button)
	return row

func _build_effect_actions() -> Control:
	var row := HBoxContainer.new()
	_apply_button = _action("Apply", func(): effect_applied.emit(_selected_effect, _heading))
	_remove_button = _action("Remove", func(): effect_removed.emit(_selected_effect))
	_clear_button = _action("Clear all", func(): effects_cleared.emit())
	_clear_button.tooltip_text = "remove every effect from the chosen targets"
	for b in [_apply_button, _remove_button, _clear_button]:
		row.add_child(b)
	_selection_buttons.append_array([_apply_button, _remove_button, _clear_button])
	return row

func _build_terrain_grid() -> Control:
	var grid := GridContainer.new()
	grid.columns = TERRAIN_COLUMNS
	for key in BattleTileData.TerrainType.keys():
		var value: int = BattleTileData.TerrainType[key]
		var button := _action(key, func(): terrain_selected.emit(value))
		button.custom_minimum_size.x = BUTTON_WIDTH * 0.5
		_small(button)
		grid.add_child(button)
		_selection_buttons.append(button)
	return grid

func _build_tile_row() -> Control:
	var row := HBoxContainer.new()
	_walkable_toggle = Button.new()
	_walkable_toggle.toggle_mode = true
	_walkable_toggle.custom_minimum_size.x = BUTTON_WIDTH * 1.2
	_walkable_toggle.add_theme_font_size_override("font_size", FONT_SIZE)
	_style_toggle(_walkable_toggle)
	_walkable_toggle.toggled.connect(func(on):
		walkable_toggled.emit(on)
		_set_walkable_shown(on, false))
	row.add_child(_walkable_toggle)
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	_tick_button = _action("Tick effects", func(): tick_requested.emit())
	_tick_button.tooltip_text = "tiles: one terrain-turn tick; units: one of their turn ends (also: Enter)"
	row.add_child(_tick_button)
	_selection_buttons.append_array([_walkable_toggle, _tick_button])
	return row

# --- state --------------------------------------------------------------------

func _select_effect(id: EffectId.Id) -> void:
	_selected_effect = id
	_update_enabled(_has_selection)

func _update_enabled(has_selection: bool) -> void:
	_has_selection = has_selection
	for b in _selection_buttons:
		b.disabled = not has_selection
	var no_effect := _selected_effect == EffectId.Id.NONE
	_apply_button.disabled = not has_selection or no_effect
	_remove_button.disabled = not has_selection or no_effect

# what the last action did and why (from DebugExplainer), under the summary
func show_explanation(lines: Array[String]) -> void:
	var shown := lines.slice(0, LOG_LINES)
	var text := ""
	for line in shown:
		text += "[color=#ffd84d]›[/color] " + line + "\n"
	if lines.size() > LOG_LINES:
		text += "[color=#9aa3ad]… and %d more[/color]" % (lines.size() - LOG_LINES)
	_log.text = text.strip_edges()
	_log.visible = not lines.is_empty()

# summary of the whole selection: how many tiles, their terrain, which effects
# (with how many tiles carry each, and their headings). Mixed selections are
# summarised, not listed tile by tile: hover a tile with G for its details.
func refresh_selection_info(cells: Array[Vector3i], grid: BattleGrid) -> void:
	_update_enabled(not cells.is_empty() and grid != null)
	if cells.is_empty() or grid == null:
		_log.visible = false
		_title.text = "DEBUG"
		_summary.text = "[color=#9aa3ad]drag on the map to select tiles · right-click clears[/color]"
		_set_walkable_shown(true, false)
		return
	var terrains := {}
	var effects := {}		# name -> { count, headings }
	var walkable := 0
	var tiles := 0
	var unit_parts: Array[String] = []
	for cell in cells:
		var tile: BattleTileData = grid.get_tile(cell)
		if tile == null:
			continue
		tiles += 1
		if tile.unit_ref != null and is_instance_valid(tile.unit_ref):
			unit_parts.append(_describe_unit(tile.unit_ref))
		var terrain: String = BattleTileData.TerrainType.keys()[tile.terrain_type]
		terrains[terrain] = terrains.get(terrain, 0) + 1
		if tile.is_walkable:
			walkable += 1
		for inst in tile.active_effects:
			var effect_name: String = EffectId.Id.keys()[inst.effect_id]
			var entry: Dictionary = effects.get(effect_name, {"count": 0, "headings": {}})
			entry["count"] += 1
			if inst.direction != Direction.NONE:
				entry["headings"][Direction.name_of(inst.direction)] = true
			effects[effect_name] = entry
	_title.text = "DEBUG · %d tile%s" % [tiles, "" if tiles == 1 else "s"]
	var terrain_parts: Array[String] = []
	for t in terrains:
		terrain_parts.append(t + _times(terrains[t], tiles))
	var effect_parts: Array[String] = []
	for e in effects:
		var part: String = "[color=#79c0ff]%s[/color]%s" % [e, _times(effects[e]["count"], tiles)]
		if not effects[e]["headings"].is_empty():
			part += " " + "/".join(effects[e]["headings"].keys())
		effect_parts.append(part)
	_summary.text = "[color=#9aa3ad]terrain[/color]  %s\n[color=#9aa3ad]effects[/color]  %s" % [
		", ".join(terrain_parts), ", ".join(effect_parts) if not effect_parts.is_empty() else "[color=#9aa3ad]none[/color]"]
	_summary.text += "\n[color=#9aa3ad]units[/color]  %s" % ("; ".join(unit_parts) if not unit_parts.is_empty() else "[color=#9aa3ad]none[/color]")
	_set_walkable_shown(walkable * 2 >= tiles, walkable != 0 and walkable != tiles)

# "Theo: SOAKED 2, FROZEN" (rounds left where it counts down)
func _describe_unit(unit: Unit) -> String:
	var parts: Array[String] = []
	for inst in unit.data.active_effects:
		var part: String = "[color=#79c0ff]%s[/color]" % EffectId.Id.keys()[inst.effect_id]
		if inst.rounds_remaining > 0:
			part += " %d" % inst.rounds_remaining
		parts.append(part)
	return "%s: %s" % [unit.data.name, ", ".join(parts) if not parts.is_empty() else "[color=#9aa3ad]—[/color]"]

# "×3" when only part of a multi-tile selection has it; nothing for a single
# tile or when every selected tile has it
func _times(count: int, total: int) -> String:
	return "" if total <= 1 or count == total else " ×%d" % count

func _set_walkable_shown(on: bool, mixed: bool) -> void:
	_walkable_toggle.set_block_signals(true)
	_walkable_toggle.button_pressed = on
	_walkable_toggle.set_block_signals(false)
	_walkable_toggle.text = "Walkable: mixed" if mixed else ("Walkable: yes" if on else "Walkable: no")

# --- widgets ------------------------------------------------------------------

func _toggle(text: String, group: ButtonGroup) -> Button:
	var b := Button.new()
	b.text = text
	b.toggle_mode = true
	b.button_group = group
	b.clip_text = true
	b.tooltip_text = text
	b.custom_minimum_size.x = BUTTON_WIDTH
	b.add_theme_font_size_override("font_size", SMALL_FONT_SIZE)
	_style_toggle(b)
	return b

# the chosen option in a group reads at a glance: filled, with an accent edge
func _style_toggle(b: Button) -> void:
	var on := StyleBoxFlat.new()
	on.bg_color = Color(0.16, 0.3, 0.5, 0.95)
	on.set_border_width_all(1)
	on.border_color = Color(0.47, 0.75, 1.0)
	on.set_corner_radius_all(3)
	on.content_margin_left = 4
	on.content_margin_right = 4
	on.content_margin_top = 2
	on.content_margin_bottom = 2
	b.add_theme_stylebox_override("pressed", on)
	b.add_theme_stylebox_override("hover_pressed", on)

func _action(text: String, on_press: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.x = 90
	b.add_theme_font_size_override("font_size", FONT_SIZE)
	b.pressed.connect(on_press)
	return b

func _section_label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	_small(l)
	l.add_theme_color_override("font_color", C_HEAD)
	return l

func _rich_label() -> RichTextLabel:
	var r := RichTextLabel.new()
	r.bbcode_enabled = true
	r.fit_content = true
	r.scroll_active = false
	r.custom_minimum_size.x = BUTTON_WIDTH * EFFECT_COLUMNS
	r.add_theme_font_size_override("normal_font_size", SMALL_FONT_SIZE + 1)
	return r

func _small(c: Control) -> void:
	c.add_theme_font_size_override("font_size", SMALL_FONT_SIZE)

func _panel_style() -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = Color(0.05, 0.06, 0.08, 0.88)
	s.set_corner_radius_all(6)
	s.set_border_width_all(1)
	s.border_color = Color(1, 1, 1, 0.12)
	s.content_margin_left = 10
	s.content_margin_right = 10
	s.content_margin_top = 8
	s.content_margin_bottom = 10
	return s
