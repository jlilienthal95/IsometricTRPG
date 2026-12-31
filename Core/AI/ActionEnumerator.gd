class_name ActionEnumerator
extends RefCounted

# generates all legal ActionCandidates

static func enumerate_actions(unit: Unit, origin: BattleTileData, pathfinder: Pathfinder, context: TurnContext) -> Array[ActionCandidate]:
	#TODO take full advantage of turncontext to power this
	
	var actions: Array[ActionCandidate] = []
	# fetch all reachable tiles from pathfinder + origin
	var reachable = get_reachable_tiles(unit, origin, pathfinder)
	# fetch all currently valid abilities qualified with prereqs like mp
	var abilities = get_unit_abilities(unit)

	# where each walk really ends. Walks with the same outcome are one choice
	var moves := _outcomes(unit, origin.cell, reachable, pathfinder)

	for move: ActionCandidate in moves:
		# nothing is cast by a unit the trip would kill
		if not _is_fatal(unit, move):
		# loop through each ability and test if there is a valid target in range
			for ability in abilities:
				context.select_ability(ability, pathfinder, move.end_cell())
				# one candidate per distinct choice (a line ability: one per direction)
				for choice in _choices(context):
					var action = _generate_action(move.move_cell, ability, choice["cell"])
					action.direction = choice["direction"]
					_copy_outcome(move, action)
					actions.push_back(action)
		# create action with no ability use for each move
		actions.push_back(move)
	
	# generate actions with ability use from origin tile, and subsequent move
	for ability in abilities:
		#select_ability uses origin tile by default if no third arg exists
		context.select_ability(ability, pathfinder)
		DebugLog.ai("considering %s — %d reachable targets, %d valid" % [ability.ability_name, context.reachable_target_cells.size(), context.reachable_target_cells.values().count(true)])
		# loop through target_tiles from origin tile
		for choice in _choices(context):
			# loop through moves from reachable
			for move: ActionCandidate in moves:
				if _is_fatal(unit, move):
					continue
				# create action for each viable move AFTER ability and store it in actions array. Set acts_first to true
				var action = _generate_action(move.move_cell, ability, choice["cell"], true)
				action.direction = choice["direction"]
				_copy_outcome(move, action)
				actions.push_back(action)
	return actions

# one move-only candidate per distinct outcome among the walkable destinations,
# clicking the tile it ends on where that's an option
static func _outcomes(unit: Unit, origin: Vector3i, reachable: Dictionary, pathfinder: Pathfinder) -> Array[ActionCandidate]:
	var grid: BattleGrid = pathfinder._grid
	var paths := pathfinder.get_paths(origin, RangeQuery.for_movement(unit.data), unit)
	var found := {}		# [end cell, damage] -> ActionCandidate
	for move_tile: Vector3i in reachable:
		#only check tiles with truthy value
		if not reachable[move_tile]:
			continue
		var outcome := MovePredictor.predict(grid, unit, origin, paths[move_tile])
		var key := [outcome["cell"], outcome["damage"]]
		if found.has(key) and move_tile != outcome["cell"]:
			continue
		var move := _generate_action(move_tile, null, Vector3i(999,999,999))
		move.landing = outcome["cell"]
		move.travel_damage = outcome["damage"]
		found[key] = move
	var moves: Array[ActionCandidate] = []
	moves.assign(found.values())
	return moves

static func _copy_outcome(from: ActionCandidate, to: ActionCandidate) -> void:
	to.landing = from.landing
	to.travel_damage = from.travel_damage

static func _is_fatal(unit: Unit, move: ActionCandidate) -> bool:
	return move.travel_damage.get(unit, 0) >= unit.data.current_hp

# the distinct casts of the selected ability: { "cell", "direction" }
static func _choices(context: TurnContext) -> Array[Dictionary]:
	if AbilityLine.is_column_ability(context.ability):
		return context.column_choices()
	var choices: Array[Dictionary] = []
	for cell in context.target_choices():
		choices.append({ "cell": cell, "direction": Direction.NONE })
	return choices

static func get_reachable_tiles(unit: Unit, origin: BattleTileData, pathfinder: Pathfinder) -> Dictionary:
	var query = RangeQuery.for_movement(unit.data)
	var reachable = pathfinder.get_cells_in_range(origin.cell, query, unit)
	return reachable
	
static func get_unit_abilities(unit: Unit) -> Array[AbilityData]:
	var possible_abilities = unit.data.abilities
	var abilities: Array[AbilityData] = []
	
	abilities.push_back(unit.data.job.fight_ability)
	for ability: AbilityData in possible_abilities:
		# check any ability reqs before adding to list
		if unit.data.current_mp >= ability.mp_cost:
			abilities.push_back(ability)
	return abilities
	
static func _generate_action(move_cell: Vector3i, ability: AbilityData, target_cell: Vector3i, acts_first: bool = false) -> ActionCandidate:
	var action = ActionCandidate.new()
	action.move_cell = move_cell
	action.ability = ability
	action.target_cell = target_cell
	action.acts_first = acts_first
	return action
