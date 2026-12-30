class_name TurnContext
extends RefCounted

# bundles "who's acting" together with the pathfinding data derived from them.
# unit is set once, at construction, and never reassigned — every range query below
# is always computed FROM this unit, so there is no separate variable that can drift
# out of sync with whoever BattleManager actually considers active.

var unit: Unit = null

var move_query: RangeQuery = null
var reachable_move_cells: Dictionary = {} # Vector3i : target_isValid

var ability: AbilityData = null
var ability_query: RangeQuery = null
var reachable_target_cells: Dictionary = {} # Vector3i : target_isValid
# line abilities (AbilityLine): { Vector3i direction: Array[Vector3i] }. Every
# cell of every line is a valid target; choosing one picks its whole line.
var ability_lines: Dictionary = {}

# builds a context for the given unit, computing its movement range.
# this is the only constructor — a TurnContext cannot exist without a unit and
# matching move data computed for that exact unit.
static func for_unit(new_unit: Unit, pathfinder: Pathfinder) -> TurnContext:
	var context = TurnContext.new()
	context.unit = new_unit
	context.refresh_move_range(pathfinder)
	return context

# recomputes movement range — always keyed off this context's own unit, never an external variable
func refresh_move_range(pathfinder: Pathfinder) -> void:
	move_query = pathfinder.build_move_query(unit.data, true)
	reachable_move_cells = pathfinder.get_cells_in_range(unit.grid_position, move_query, unit)
	reachable_move_cells.erase(unit.grid_position)

# selects an ability and eagerly computes its target range — always keyed off this context's own unit
func select_ability(ability_data: AbilityData, pathfinder: Pathfinder, origin: Vector3i = unit.grid_position) -> void:
	ability = ability_data
	ability_query = pathfinder.build_ability_query(ability_data)
	ability_lines = {}
	if AbilityLine.is_line_ability(ability_data):
		ability_lines = AbilityLine.all_lines(pathfinder._grid, origin, ability_data)
		reachable_target_cells = {}
		for direction in ability_lines:
			for cell in ability_lines[direction]:
				reachable_target_cells[cell] = true
		return
	reachable_target_cells = pathfinder.get_cells_in_range(origin, ability_query, unit)

# the whole line a hovered/chosen target cell belongs to (empty for non-line
# abilities or a cell on no line)
func line_for_cell(cell: Vector3i) -> Array:
	for direction in ability_lines:
		if ability_lines[direction].has(cell):
			return ability_lines[direction]
	return []

# one target cell per distinct choice: for a line ability, the first cell of
# each direction (every cell on a line is the same choice); otherwise every
# valid reachable cell. Used by the AI so it doesn't weigh one line N times.
func target_choices() -> Array[Vector3i]:
	var choices: Array[Vector3i] = []
	if not ability_lines.is_empty():
		for direction in ability_lines:
			choices.append(ability_lines[direction][0])
		return choices
	for cell in reachable_target_cells:
		if reachable_target_cells[cell]:
			choices.append(cell)
	return choices

# clears the ability selection — called when returning to ACTION_SELECT
func clear_ability() -> void:
	ability = null
	ability_query = null
	reachable_target_cells = {}
	ability_lines = {}

# returns true if the given cell is a valid destination for whichever range is currently active
func is_reachable(cell: Vector3i, targeting: bool) -> bool:
	var cells = reachable_target_cells if targeting else reachable_move_cells
	return cells.has(cell) and cells[cell] == true
