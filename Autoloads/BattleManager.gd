extends Node

enum BattleState {
	SETUP,				# units being placed, pre-battle
	ACTION_SELECT,		# active unit's turn — player choosing an action (move, abilities, equipment, wait)
	EQUIPMENT_SELECT,	# player browsing equipped items
	ABILITIES_SELECT,	# player choosing which ability to use
	JOB_ABILITIES_SELECT,
	MOVE_SELECT,		# player selecting a destination tile
	TARGET_SELECT,		# player selecting a target for an ability
	RESOLVING,			# action is executing, no input accepted
	TERRAIN_TURN,		# resolving all round-based terrain effects and visuals
	BATTLE_END,			# battle is over, win or lose
	DIRECTION_SELECT,	# column abilities: tile chosen, now picking the direction
}

enum BattleWinCondition {
	DEFEAT_ALL,			# Player must defeat all enemies
	DEFEAT_ONE,			# Player must defeat specific enemy
	SURVIVE,				# Player must survive until a certain condition is met, usually round based
	PROTECT_ONE,			# Player must prevent a unit or object from being defeated/destroyed
	REACH_LOCATION		# Player must reach a specific tile/set of tiles with one or more units
}

signal state_changed(new_state: BattleState)
signal active_unit_changed(unit: Unit)
signal unit_moved(unit: Unit, to_cell: Vector3i)
signal ability_selected(unit: Unit, ability: AbilityData)
signal unit_executed_ability(caster: Unit, target_cell: Vector3i, ability: AbilityData, camera: BattleCamera, direction: Direction.Cardinal)
signal turn_ended(unit: Unit)

signal battle_ended(isWin: bool)

var current_state: BattleState = BattleState.SETUP
enum Outcome { UNDECIDED, WON, LOST }
var battle_over: bool = false
# a death may have decided the battle. It's judged once the turn has played out,
# so a turn that takes the last enemy and then the last player unit is a loss
var _outcome_pending: bool = false

func _ready() -> void:
	BattleEvents.actor_died.connect(func(_actor): _outcome_pending = true)
var active_unit: BattleActor = null
var player_units: Array[BattleActor] = []
var enemy_units: Array[BattleActor] = []
var current_round: int = 1

#TODO: create in BattleEndConditionContext
var current_win_condition: BattleWinCondition = BattleWinCondition.DEFEAT_ALL
var defeat_target: BattleActor = null
var protect_target: BattleActor = null
var survive_rounds: int = -1
var reach_tile: BattleTileData = null
var reach_requires_all: bool = false
var reach_arrived: Array[Unit] = []  # units that have already reached the tile

var _grid: BattleGrid = null
var _camera: BattleCamera = null
var _cinematic_director: CinematicDirector = null
var _unit_mover: UnitMover = null
var _unit_ability_executor: UnitAbilityExecutor = null
var _effect_executor: EffectExecutor = null
var _current_ability: AbilityData = null
var target_origin: Vector3i = Vector3i.ZERO	# the tile chosen in step one of a column cast
var _turn_queue: TurnQueue = null
var _input_handler: InputHandler = null

# =============================================================================
# SETUP / LIFECYCLE
# =============================================================================

# initializes battle manager with required system references.
# Note: no UI reference — the UI reacts to state_changed / turn signals on its
# own. BattleManager never drives presentation directly.
func setup(grid: BattleGrid, camera: BattleCamera, cinematic_director: CinematicDirector, unit_mover: UnitMover, unit_ability_executor: UnitAbilityExecutor, effect_executor: EffectExecutor, turn_queue: TurnQueue, input_handler: InputHandler) -> void:
	_grid = grid
	_camera = camera
	_cinematic_director = cinematic_director
	_unit_mover = unit_mover
	_unit_ability_executor = unit_ability_executor
	_effect_executor = effect_executor
	_turn_queue = turn_queue
	_input_handler = input_handler
	
	#TODO: fetch this information from battle instance .tres file on setup
	current_win_condition = BattleWinCondition.DEFEAT_ALL
	battle_over = false
	_outcome_pending = false

# clears all battle state — call when leaving a battle scene
func reset() -> void:
	current_state = BattleState.SETUP	# battle_over stays set until the next battle
	active_unit = null
	player_units.clear()
	enemy_units.clear()
	if _turn_queue != null:
		_turn_queue.reset()

# begins the battle with the given player and enemy unit arrays
func start_battle(p_units: Array[BattleActor], e_units: Array[BattleActor]) -> void:
	battle_over = false
	player_units = p_units
	enemy_units = e_units
	DebugLog.battle_state("battle starting — first turn queued")
	_turn_queue.call_deferred("start_next_turn")
	
# moves cursor to cell automatically
func _simulate_cell_hover(cell: Vector3i) -> void:
		_input_handler.emit_signal("cell_hovered", Vector2i(cell.x, cell.y))

# =============================================================================
# STATE MACHINE
# =============================================================================

# transitions to a new state and notifies all listeners
func change_state(new_state: BattleState) -> void:
	# once decided, nothing moves the battle on: whatever was mid-resolve (a
	# cast, an AI's turn) still finishes and would otherwise ask for more
	if battle_over and new_state != BattleState.BATTLE_END:
		return
	current_state = new_state
	state_changed.emit(new_state)
	DebugLog.battle_state("state -> %s" % BattleState.keys()[new_state])

func set_active_unit(participant) -> void:
	if participant == null:
		push_error("BattleManager.set_active_unit: participant is null — queue may be empty or exhausted")
		return
	if participant is TerrainTurnParticipant:
		change_state(BattleState.TERRAIN_TURN)
		current_round += 1
		return
	DebugLog.battle_state("active participant -> %s" % participant)
	_simulate_cell_hover(participant.grid_position)
	active_unit = participant
	active_unit.reset_turn()
	active_unit_changed.emit(active_unit)
	change_state(BattleState.ACTION_SELECT)

# =============================================================================
# PLAYER ACTIONS
# =============================================================================

# transitions to MOVE_SELECT if the active unit hasn't moved yet
func select_action_move() -> void:
	if current_state != BattleState.ACTION_SELECT:
		_state_error("select_action_move", BattleState.ACTION_SELECT)
		return
	if active_unit.can_move():
		change_state(BattleState.MOVE_SELECT)

# transitions to ABILITIES_SELECT to show the ability list
func select_action_abilities() -> void:
	if current_state != BattleState.ACTION_SELECT:
		_state_error("select_action_abilities", BattleState.ACTION_SELECT)
		return
	if active_unit.can_act():
		change_state(BattleState.ABILITIES_SELECT)

# transitions to EQUIPMENT_SELECT to show the unit's equipped items
func select_action_equipment() -> void:
	if current_state != BattleState.ACTION_SELECT:
		_state_error("select_action_equipment", BattleState.ACTION_SELECT)
		return
	change_state(BattleState.EQUIPMENT_SELECT)

func select_job_ability() -> void:
	if current_state != BattleState.ABILITIES_SELECT:
		_state_error("select_job_ability", BattleState.ABILITIES_SELECT)
		return
	change_state(BattleState.JOB_ABILITIES_SELECT)

# stores the chosen ability and transitions to TARGET_SELECT
func select_ability(ability: AbilityData) -> void:
	if current_state != BattleState.JOB_ABILITIES_SELECT and \
	current_state != BattleState.ABILITIES_SELECT:
		_state_error("select_ability", BattleState.JOB_ABILITIES_SELECT)
		return

	_current_ability = ability
	ability_selected.emit(active_unit, ability)
	change_state(BattleState.TARGET_SELECT)

# returns to ACTION_SELECT from any sub-selection state
func cancel_action() -> void:
	if current_state != BattleState.MOVE_SELECT and \
	   current_state != BattleState.TARGET_SELECT and \
	   current_state != BattleState.DIRECTION_SELECT and \
	   current_state != BattleState.EQUIPMENT_SELECT and \
	   current_state != BattleState.ABILITIES_SELECT and \
	   current_state != BattleState.JOB_ABILITIES_SELECT:
		_state_error("cancel_action", BattleState.MOVE_SELECT)
		return
	if current_state == BattleState.JOB_ABILITIES_SELECT:
		change_state(BattleState.ABILITIES_SELECT)
	elif current_state == BattleState.DIRECTION_SELECT:
		change_state(BattleState.TARGET_SELECT)
	else:
		change_state(BattleState.ACTION_SELECT)

# executes unit movement to target_cell and awaits completion before returning to ACTION_SELECT.
# consume_move happens HERE and only here — the single point where the turn
# resource is spent (it previously happened both here and in battle_scene,
# firing the move_consumed signal twice per move).
func confirm_move(target_cell: Vector3i) -> void:
	if current_state != BattleState.MOVE_SELECT:
		_state_error("confirm_move", BattleState.MOVE_SELECT)
		return
	unit_moved.emit(active_unit, target_cell)
	active_unit.consume_move()
	await _enter_resolving(_unit_mover.movement_complete, BattleState.ACTION_SELECT)

# executes an ability against target_cell and awaits completion before returning to ACTION_SELECT.
# consume_ability likewise happens only here.
func confirm_target(target_cell: Vector3i) -> void:
	if current_state != BattleState.TARGET_SELECT:
		_state_error("confirm_target", BattleState.TARGET_SELECT)
		return
	if not active_unit.can_act():
		push_error("confirm_target called when active_unit cannot act")
		return
	# a column ability only picks its tile here: nothing is spent until the direction is
	if AbilityLine.is_column_ability(_current_ability):
		target_origin = target_cell
		change_state(BattleState.DIRECTION_SELECT)
		return
	# TODO: display target unit's info, expected damage, elemental effects, and hit chance
	await _execute_ability(target_cell, Direction.NONE)

# step two of a column cast: blow along the chosen tile's column
func confirm_direction(direction: Direction.Cardinal) -> void:
	if current_state != BattleState.DIRECTION_SELECT:
		_state_error("confirm_direction", BattleState.DIRECTION_SELECT)
		return
	if direction == Direction.NONE or not active_unit.can_act():
		return
	await _execute_ability(target_origin, direction)

func _execute_ability(target_cell: Vector3i, direction: Direction.Cardinal) -> void:
	unit_executed_ability.emit(active_unit, target_cell, _current_ability, _camera, direction)
	active_unit.consume_ability()
	await _enter_resolving(_unit_ability_executor.ability_complete, BattleState.ACTION_SELECT)

# ends the active unit's turn and advances to the next
func end_turn() -> void:
	if battle_over:
		return
	#if current_state != BattleState.ACTION_SELECT or current_state != BattleState.TERRAIN_TURN:
		#return
	#if active_unit == null:
		#return
	if active_unit is Unit:
		# Arm a lazy sequence: it opens only if resolving the unit's turn-end
		# effects actually produces a beat (damage, an effect applied/removed).
		# Standing on a static frozen/slippery tile with nothing to resolve no
		# longer triggers an empty zoom.
		_cinematic_director.begin_batch(active_unit)
		await _process_unit_turn_end_effects(active_unit)
		await _cinematic_director.wait_until_idle()
		await _cinematic_director.end_batch()
	await _settle_wind()	# turn-end damage or a terrain tick may have freed a tile
	resolve_outcome()
	if battle_over:
		return
	active_unit = null
	turn_ended.emit()
	#await get_tree().create_timer(Constants.FADE_OUT_TIMER).timeout
	#_turn_queue.start_next_turn()

# =============================================================================
# INTERNALS
# =============================================================================

# transitions to RESOLVING, awaits a completion signal, then transitions to next_state
func _enter_resolving(completion_signal: Signal, next_state: BattleState) -> void:
	change_state(BattleState.RESOLVING)
	await completion_signal
	await _settle_wind()
	# reaching a tile is decided the moment a move lands; deaths wait for the turn
	if current_win_condition == BattleWinCondition.REACH_LOCATION:
		_check_for_battle_end()
	await get_tree().create_timer(1.0).timeout
	# won or lost: there's nothing left to do with this turn, so it ends here
	# (its turn-end effects still count before the result is called)
	if not battle_over and _outcome_pending and _outcome() != Outcome.UNDECIDED:
		await end_turn()
		return
	change_state(next_state)

# whatever just happened may have opened the way for someone held in the wind
func _settle_wind() -> void:
	if not is_instance_valid(_effect_executor) or not _effect_executor.has_unsettled_wind():
		return
	if current_state != BattleState.RESOLVING:
		change_state(BattleState.RESOLVING)	# no orders while they're moving
	await _effect_executor.settle_wind()

# runs each of the unit's effects for its turn end, then counts them down: an
# effect lasting N rounds acts at N of the unit's own turn ends, then expires.
# (Tiles and objects count down on the terrain turn, in EffectExecutor.process_tick.)
func _process_unit_turn_end_effects(unit: Unit) -> void:
	var context = EffectContext.new()
	context.grid = _grid
	context.executor = _effect_executor
	for instance in unit.data.active_effects.duplicate():
		var handler = EffectRegistry.get_handler(instance.effect_id)
		if handler != null:
			await handler.on_unit_turn_end(unit, instance, context)
		await _count_down_unit_effect(unit, instance, handler)

func _count_down_unit_effect(unit: Unit, instance: EffectInstance, handler: EffectHandler) -> void:
	# the turn-end hook may already have removed it (thawed, neutralized...)
	if unit.data.get_effect(instance.effect_id) != instance:
		return
	if handler != null and handler.get_effect_config().manages_own_duration:
		return
	if instance.rounds_remaining < 0:
		return	# permanent until removed
	instance.rounds_remaining -= 1
	if instance.rounds_remaining <= 0:
		await _effect_executor.remove_effect(unit, instance.effect_id, EffectExecutor.RemovalReason.EXPIRED)

# judges the battle if anything since the last look could have decided it. Call
# when a turn is over (surviving enough rounds isn't announced by a death)
func resolve_outcome() -> void:
	if battle_over or not (_outcome_pending or current_win_condition == BattleWinCondition.SURVIVE):
		return
	_outcome_pending = false
	_check_for_battle_end()

func _check_for_battle_end() -> void:
	var outcome := _outcome()
	if outcome == Outcome.UNDECIDED:
		return
	emit_signal("battle_ended", outcome == Outcome.WON)
	battle_over = true
	change_state(BattleState.BATTLE_END)

# how the battle stands right now. Losing every player unit comes first, so a
# double wipe is a loss
func _outcome() -> Outcome:
	if _turn_queue.get_all_living_players().is_empty():
		return Outcome.LOST
	var won := false
	match current_win_condition:
		BattleWinCondition.DEFEAT_ALL:
			won = _turn_queue.get_all_living_enemies().is_empty()
		BattleWinCondition.DEFEAT_ONE:
			won = not _turn_queue.get_all_living_enemies().has(defeat_target)
		BattleWinCondition.PROTECT_ONE:
			won = not _turn_queue.get_all_living_units().has(protect_target)
		BattleWinCondition.REACH_LOCATION:
			won = player_units.has(reach_tile.unit_ref)
		BattleWinCondition.SURVIVE:
			won = current_round >= survive_rounds
	return Outcome.WON if won else Outcome.UNDECIDED

# emits a push_error with context about which state was expected vs actual
func _state_error(func_name: String, expected: BattleState) -> void:
	push_error("BattleManager: %s called in wrong state. Expected %s, got %s" % [
		func_name,
		BattleState.keys()[expected],
		BattleState.keys()[current_state]
	])
