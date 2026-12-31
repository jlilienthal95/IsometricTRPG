class_name TurnQueue
extends Node

var _queue: Array = []
var _player_units: Array[BattleActor] = []
var _enemy_units: Array[BattleActor] = []
var _neutral_units: Array[BattleActor] = []

func setup(player_units: Array[BattleActor], enemy_units: Array[BattleActor], neutral_units: Array[BattleActor] = []) -> void:
	_neutral_units = neutral_units
	_player_units = player_units
	_enemy_units = enemy_units
	_queue = determine_turn_order()
	
	BattleManager.turn_ended.connect(_on_turn_ended)
	BattleEvents.unit_attacked.connect(_on_unit_attacked)

func reset() -> void:
	_queue.clear()
	_player_units.clear()
	_enemy_units.clear()
	_neutral_units.clear()

# Speed-rank ordering: all FAST units act before all NORMAL units, which act
# before all SLOW units. Order within a rank is randomized each battle.
# The terrain sentinel always goes last so terrain effects resolve after every
# unit has taken its turn in the round.
func determine_turn_order() -> Array:
	var buckets: Dictionary = {
		JobData.SpeedRank.FAST: [],
		JobData.SpeedRank.NORMAL: [],
		JobData.SpeedRank.SLOW: [],
	}
	for unit in _player_units + _enemy_units + _neutral_units:
		buckets[unit.data.speed].append(unit)

	var turn_queue: Array = []
	for rank in [JobData.SpeedRank.FAST, JobData.SpeedRank.NORMAL, JobData.SpeedRank.SLOW]:
		var bucket: Array = buckets[rank]
		bucket.shuffle()
		turn_queue.append_array(bucket)

	turn_queue.push_back(TerrainTurnParticipant.new())
	return turn_queue
	
func _on_turn_ended() -> void:
	start_next_turn()

# advances to the next living participant's turn.
# Dead units stay in the queue (their bodies stay on the field) but are
# skipped here — the terrain sentinel guarantees the loop always terminates.
func start_next_turn() -> void:
	var participant = get_next_participant()
	while participant is Unit and participant.data.is_dead:
		participant = get_next_participant()
	if participant is Unit:
		DebugLog.battle_state("active unit -> %s" % participant.data.name)
	else:
		DebugLog.battle_state("active participant -> terrain turn")
	BattleManager.set_active_unit(participant)

# pops the front participant and cycles it to the back. MUTATES the queue —
# never call this to "peek"; use get_all_units for non-mutating inspection.
func get_next_participant():
	var participant = _queue.pop_front()
	_queue.push_back(participant)
	return participant

func get_all_living_units() -> Array[Unit]:
	var living_units: Array[Unit] = []
	for unit in _queue:
		if unit is Unit and not unit.data.is_dead:
			living_units.append(unit)
	return living_units
	
func get_all_living_players() -> Array[Unit]:
	var living_players: Array[Unit] = []
	for unit in _queue:
		if not (unit is Unit):
			continue
		if unit.data.is_dead:
			continue
		for player in _player_units:
			if player == unit:
				living_players.append(unit)
				break
	return living_players

# who must fall to win: the enemy side, plus any neutral gone berserk (a
# grazing one is no one's enemy)
func get_all_living_enemies() -> Array[Unit]:
	var living_enemies: Array[Unit] = []
	for unit in get_all_living_units():
		if _enemy_units.has(unit) or unit.data.enraged:
			living_enemies.append(unit)
	return living_enemies

func get_all_units() -> Array[Unit]:
	var units: Array[Unit] = []
	for participant in _queue:
		if participant is Unit:
			units.append(participant)
	return units
	
func get_all_player_units() -> Array[BattleActor]:
	return _player_units

func get_all_enemy_units() -> Array[BattleActor]:
	return _enemy_units

func get_all_neutral_units() -> Array[BattleActor]:
	return _neutral_units

# =============================================================================
# ALIGNMENT
# =============================================================================

# puts a unit on a side (or back to neutral). The hook for anything that wins a
# unit over: provocation below, and later, taming-style support abilities.
func change_alignment(unit: Unit, side: BattleActorData.Type) -> void:
	unit.data.join_side(side)
	_move_to_list(unit)

func enrage(unit: Unit) -> void:
	unit.data.enrage()
	_move_to_list(unit)

# a grazing neutral sides against whoever attacks it; a unit won over that way
# turns on everyone if its own side attacks it
func _on_unit_attacked(target: Unit, attacker: Unit) -> void:
	if target == attacker or target.data.is_dead:
		return
	if target.data.is_grazing():
		match attacker.data.type:
			BattleActorData.Type.PLAYER:
				change_alignment(target, BattleActorData.Type.ENEMY)
			BattleActorData.Type.ENEMY:
				change_alignment(target, BattleActorData.Type.PLAYER)
	elif target.data.turned_from_neutral and target.data.is_ally_of(attacker.data):
		enrage(target)

func _move_to_list(unit: Unit) -> void:
	for list in [_player_units, _enemy_units, _neutral_units]:
		list.erase(unit)
	match unit.data.type:
		BattleActorData.Type.PLAYER:
			_player_units.append(unit)
		BattleActorData.Type.ENEMY:
			_enemy_units.append(unit)
		BattleActorData.Type.NEUTRAL:
			_neutral_units.append(unit)
	DebugLog.battle_state("%s is now %s%s" % [unit.data.name, BattleActorData.Type.keys()[unit.data.type], " (enraged)" if unit.data.enraged else ""])
	BattleEvents.alignment_changed.emit(unit)
