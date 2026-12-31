class_name AIBrain
extends Node

# =============================================================================
# AIBrain — drives a full turn for any non-player-controlled unit.
#
# Pipeline per turn (see _take_turn): enumerate every legal action -> filter
# out illegal/pointless ones -> score each with weighted Considerations ->
# pick one according to the acting unit's Intelligence -> play it out through
# the SAME BattleManager state machine a human player uses (so there's no
# separate "AI executes instantly" path to keep in sync with the real one).
# =============================================================================

# --- AUTO-GENERATED CONSIDERATIONS LIST START ---
const CONSIDERATIONS: Array[GDScript] = [
	preload("res://Core/AI/Considerations/DestinationSafety.gd"),
	preload("res://Core/AI/Considerations/DistanceToTarget.gd"),
	preload("res://Core/AI/Considerations/EffectSynergy.gd"),
	preload("res://Core/AI/Considerations/ExpectedDamage.gd"),
	preload("res://Core/AI/Considerations/KillPotential.gd"),
	preload("res://Core/AI/Considerations/ResourceEfficiency.gd"),
	preload("res://Core/AI/Considerations/TargetWeakness.gd"),
	preload("res://Core/AI/Considerations/TravelRisk.gd"),
]
# --- AUTO-GENERATED CONSIDERATIONS LIST END ---

var _considerations: Array[Consideration] = []
var _grid: BattleGrid = null
var _pathfinder: Pathfinder = null
var _turn_queue: TurnQueue = null
var _input_handler: InputHandler = null
var _turn_context: TurnContext = null		# execution context — mirrors battle_scene's, built independently
var _board_context: AIContext = null		# board evaluation context — used by considerations and enumerator
var _action_scorer: ActionScorer = null

# delay inserted between each simulated input step (move select -> hover ->
# confirm, etc) so an AI turn is watchable rather than instant
const DEFAULT_DELAY: float = 1.125
# pause after the last action, before the turn is handed on
const END_TURN_DELAY: float = 3.75

# how likely a decision is to come from the [worst, middle, best] third of the
# ranked actions. Each unit mostly plays to its intelligence, and now and then
# does better or worse
const TIER_ODDS := {
	AIProfile.Intelligence.DUMB: [0.75, 0.2, 0.05],
	AIProfile.Intelligence.NORMAL: [0.2, 0.6, 0.2],
	AIProfile.Intelligence.SMART: [0.05, 0.2, 0.75],
}

# how far (in tiles) a grazing neutral strays from where it started
const GRAZE_RADIUS: int = 3

# =============================================================================
# SETUP
# =============================================================================

func setup(grid: BattleGrid, pathfinder: Pathfinder, turn_queue: TurnQueue, input_handler: InputHandler) -> void:
	_grid = grid
	_pathfinder = pathfinder
	_turn_queue = turn_queue
	_input_handler = input_handler
	_action_scorer = _setup_action_scorer()

	BattleManager.active_unit_changed.connect(_on_active_unit_changed, CONNECT_DEFERRED)

func _setup_action_scorer() -> ActionScorer:
	var scorer = ActionScorer.new()

	for script in CONSIDERATIONS:
		_considerations.append(script.new())
	scorer.considerations = _considerations

	return scorer


# =============================================================================
# TURN FLOW
# =============================================================================

# any unit the player doesn't control gets its turn driven by this brain,
# whichever side it's on (see UnitData.controller)
func _on_active_unit_changed(actor: Unit) -> void:
	if not actor.data.is_player_controlled():
		await _take_turn(actor)

func _take_turn(actor: Unit) -> void:
	# build both contexts independently — no coupling to battle_scene's turn context
	_turn_context = TurnContext.for_unit(actor, _pathfinder)
	_board_context = _build_board_context(actor)

	_simulate_cell_hover(actor.grid_position)

	# 1. enumerate every legal move+ability combination reachable this turn
	var origin: BattleTileData = _grid.get_tile(actor.grid_position)
	var actions: Array[ActionCandidate] = ActionEnumerator.enumerate_actions(actor, origin, _pathfinder, _turn_context)
	actions = _filter_actions(actions)

	if actions.is_empty():
		BattleManager.end_turn()
		return

	# nothing tells one quiet patch of grass from another: break ties at random
	if actor.data.is_grazing():
		actions.shuffle()

	# 2. score every remaining candidate via weighted Considerations
	_score_actions(actions)

	# 3. pick one according to this unit's Intelligence, then actually play it
	#    out through BattleManager like a human player's input would
	var chosen: ActionCandidate = _choose_action(actions, _board_context.profile.intelligence)
	await _execute_action(actor, chosen)

# runs ActionScorer and alters the actions array in-place, attaching a score
# generated from the weighted Considerations for this unit's AIProfile
func _score_actions(actions: Array[ActionCandidate]) -> void:
	_action_scorer.score_actions(actions, _board_context)

# =============================================================================
# ACTION SELECTION
#
# Candidates are assumed pre-sorted worst -> best by score (ActionScorer's
# contract). Intelligence doesn't change WHETHER a unit attacks — if any
# ability-attached candidate exists, one is always chosen over a move-only
# candidate. What Intelligence changes is HOW GOOD the chosen action tends to
# be: the sorted pool is split into thirds, each decision rolls which third to
# draw from (TIER_ODDS), and within it a unit picks randomly among the top 3 —
# so same-intelligence units don't all play identically.
# =============================================================================

func _choose_action(actions: Array[ActionCandidate], intelligence: AIProfile.Intelligence) -> ActionCandidate:
	var ability_candidates = actions.filter(func(a): return a.ability != null)
	var move_only_candidates = actions.filter(func(a): return a.ability == null)

	# if attack candidates exist, always pick from those — intelligence determines
	# which attack is chosen, not whether to attack at all
	var pool = ability_candidates if not ability_candidates.is_empty() else move_only_candidates

	# too few candidates to meaningfully split into intelligence-sized buckets —
	# just take the single best (assumes ascending sort: last = best)
	if pool.size() < AIProfile.Intelligence.keys().size() * 2:
		return pool[pool.size() - 1]

	var split = split_array(pool, AIProfile.Intelligence.keys().size())
	var possible = split[_roll_tier(intelligence, randf())].slice(-3)
	return possible[randi_range(0, possible.size() - 1)]

# which third (0 worst, 2 best) a roll of 0..1 lands in
static func _roll_tier(intelligence: AIProfile.Intelligence, roll: float) -> int:
	var odds: Array = TIER_ODDS[intelligence]
	for tier in odds.size() - 1:
		roll -= odds[tier]
		if roll < 0.0:
			return tier
	return odds.size() - 1

# =============================================================================
# EXECUTION — replays the chosen action through BattleManager's real state
# machine (MOVE_SELECT -> confirm_move, ABILITIES_SELECT -> confirm_target),
# the same path a human player's input takes, with DEFAULT_DELAY pauses so
# the turn is watchable instead of instantaneous.
# =============================================================================

func _execute_action(actor: Unit, action: ActionCandidate) -> void:
	if action.acts_first:
		await _execute_ability(actor, action)
		await _execute_move(actor, action)
	else:
		await _execute_move(actor, action)
		await _execute_ability(actor, action)

	# TODO: replace with signal-driven end — listen for move_consumed + ability_consumed
	await get_tree().create_timer(END_TURN_DELAY).timeout
	# a unit that died acting has already had its turn passed on: ending "the
	# turn" now would end someone else's
	if BattleManager.active_unit == actor:
		BattleManager.end_turn()

func _execute_move(actor: Unit, action: ActionCandidate) -> void:
	# staying put is no move at all. And the tile was chosen before anything this
	# turn's ability did (ice, a shove), so it may no longer be a legal one
	if not BattleManager.battle_over and actor.can_move() and _can_still_move_to(actor, action.move_cell):
		await _add_delay(DEFAULT_DELAY)
		BattleManager.change_state(BattleManager.BattleState.MOVE_SELECT)
		await _add_delay(DEFAULT_DELAY)
		_simulate_cell_hover(action.move_cell)
		await _add_delay(DEFAULT_DELAY)
		await BattleManager.confirm_move(action.move_cell)
		_simulate_cell_hover(actor.grid_position)

func _can_still_move_to(actor: Unit, cell: Vector3i) -> bool:
	var reachable := ActionEnumerator.get_reachable_tiles(actor, _grid.get_tile(actor.grid_position), _pathfinder)
	return reachable.get(cell, false)

func _execute_ability(actor: Unit, action: ActionCandidate) -> void:
	if not BattleManager.battle_over and actor.can_act() and action.ability != null:
		# the plan was made before this turn's move, which may have shifted the
		# board (wind carrying off the target): aim again if it no longer holds
		if not _still_worth_casting(actor, action):
			action = _choose_new_cast(actor)
			if action == null:
				return
		await _add_delay(DEFAULT_DELAY)
		BattleManager.change_state(BattleManager.BattleState.ABILITIES_SELECT)
		BattleManager.select_ability(action.ability)
		await _add_delay(DEFAULT_DELAY)
		_simulate_cell_hover(action.target_cell)
		await _add_delay(DEFAULT_DELAY)
		await BattleManager.confirm_target(action.target_cell)
		if action.direction != Direction.NONE:
			await _add_delay(DEFAULT_DELAY)
			await BattleManager.confirm_direction(action.direction)
		_simulate_cell_hover(actor.grid_position)


# whether the planned cast is still legal and useful from where the unit is now
func _still_worth_casting(actor: Unit, action: ActionCandidate) -> bool:
	_board_context = _build_board_context(actor)
	_turn_context.select_ability(action.ability, _pathfinder)
	if not _turn_context.is_reachable(action.target_cell, true):
		return false
	action.move_cell = actor.grid_position
	action.landing = null	# it has moved: aim from where it really is
	var planned: Array[ActionCandidate] = [action]
	return not _filter_actions(planned).is_empty()

# picks a cast from the unit's current tile against the board as it is now,
# or null if nothing is worth casting
func _choose_new_cast(actor: Unit) -> ActionCandidate:
	var actions: Array[ActionCandidate] = []
	for ability in ActionEnumerator.get_unit_abilities(actor):
		_turn_context.select_ability(ability, _pathfinder)
		for choice in ActionEnumerator._choices(_turn_context):
			var action := ActionEnumerator._generate_action(actor.grid_position, ability, choice["cell"])
			action.direction = choice["direction"]
			actions.append(action)
	actions = _filter_actions(actions)
	if actions.is_empty():
		return null
	_score_actions(actions)
	return _choose_action(actions, _board_context.profile.intelligence)

# =============================================================================
# FILTERING / CONTEXT
# =============================================================================

# drops any ability-attached candidate whose target is dead, is the acting
# unit itself, or is an ally (same Type as the acting unit)
func _filter_actions(actions: Array[ActionCandidate]) -> Array[ActionCandidate]:
	var acting := _board_context.acting_unit
	# grazing: wander near home, use nothing. Hazards are left to scoring, so a
	# dim animal can still blunder into one
	if acting.data.is_grazing():
		if acting.data.graze_home == null:
			acting.data.graze_home = acting.grid_position
		var home := AbilityLine.footprint(acting.data.graze_home)
		return actions.filter(func(a: ActionCandidate) -> bool:
			var step: Vector2i = (AbilityLine.footprint(a.end_cell()) - home).abs()
			return a.ability == null and step.x + step.y <= GRAZE_RADIUS)
	return actions.filter(func(a: ActionCandidate) -> bool:
		if a.ability == null:
			return true
		# a column has no single target: cast it only when it hurts the other
		# side more than our own
		if AbilityLine.is_column_ability(a.ability):
			return ColumnEstimate.net_damage(_grid, _board_context.acting_unit, a) > 0
		var target = _grid.get_actor_at(a.target_cell)
		# target must exist and be alive
		if target == null or target.data.is_dead:
			return false
			
		if a.ability.intent == AbilityData.Intent.OFFENSIVE:
			# cannot target self for offensive
			if target == _board_context.acting_unit:
				return false
			# only opponents (never allies, grazing neutrals or objects)
			return acting.data.is_hostile_to(target.data)
		elif a.ability.intent == AbilityData.Intent.SUPPORT:
			# only itself and allies
			return target == acting or acting.data.is_ally_of(target.data)
		else:
			print("ERROR: Unmatched Ability Intent")
			return true
	)

func _build_board_context(acting_unit: Unit) -> AIContext:
	var context = AIContext.new()
	context.grid = _grid
	context.acting_unit = acting_unit
	context.profile = acting_unit.data.get_ai_profile()
	if context.profile == null:
		context.profile = AIProfile.new()
	context.pathfinder = _pathfinder
	context.player_units = _turn_queue.get_all_player_units()
	context.enemy_units = _turn_queue.get_all_enemy_units()
	context.neutral_units = _turn_queue.get_all_neutral_units()
	return context


# =============================================================================
# UTILITY
# =============================================================================

func _add_delay(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout

func _simulate_cell_hover(cell: Vector3i) -> void:
	_input_handler.emit_signal("cell_hovered", Vector2i(cell.x, cell.y))

# splits arr into `chunks` roughly-equal, order-preserving slices (last slice
# may be shorter). Used to bucket sorted action candidates by intelligence
# rank — see _choose_action.
func split_array(arr: Array, chunks: int) -> Array:
	var size := arr.size()
	var chunk_size := int(ceil(float(size) / chunks))
	var result := []

	for i in range(chunks):
		var start := i * chunk_size
		var end: int = min(start + chunk_size, size)
		if start >= size:
			result.append([])  # empty chunk rather than breaking
		else:
			result.append(arr.slice(start, end))

	return result
