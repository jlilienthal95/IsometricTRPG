class_name EffectRules
extends RefCounted

const ID = EffectId.Id
const TYPE = BattleTileData.TerrainType

# which effects each effect instantly neutralizes on contact
const NEUTRALIZE_MAP: Dictionary = {
	ID.SOAKED: [ID.BURNING],
	ID.FROZEN: [ID.BURNING, ID.ELECTRIFIED],
}

# which terrain types each effect can spread/apply to
const SUSCEPTIBLE_TERRAIN: Dictionary = {
	ID.BURNING: [
		TYPE.WOOD,
		TYPE.DRY_GRASS,
	],
	ID.ELECTRIFIED: [
		TYPE.METAL,
		TYPE.WATER
	],
	ID.ELECTRIFIED_CONDUCTED: [
		TYPE.METAL,
		TYPE.WATER
	],
	# plague creeps through soil and plants; stone, metal, water, ice and lava stop it
	ID.PLAGUED: [
		TYPE.NORMAL,
		TYPE.GRASS,
		TYPE.DRY_GRASS,
		TYPE.ASH,
		TYPE.SAND,
		TYPE.WOOD,
		TYPE.PLAGUE,
	],
	ID.FROZEN: [
		TYPE.NORMAL,
		TYPE.WOOD,
		TYPE.METAL,
		TYPE.STONE,
		TYPE.GRASS,
		TYPE.DRY_GRASS,
		TYPE.ASH,
		TYPE.WATER,
		TYPE.SAND,
		TYPE.PLAGUE,
		TYPE.ICE
	]
}

# rounds an effect lasts before it expires on its own. -1 = permanent: it never
# ticks down and is only removed when acted upon (neutralized/melted).
const DEFAULT_DURATION: Dictionary = {
	ID.BURNING: 3,
	ID.ELECTRIFIED: 2,
	ID.ELECTRIFIED_CONDUCTED: 2,
	ID.FROZEN: -1,	# permanent — ice stays until melted/neutralized
	ID.REDHOT: 2,
	ID.SOAKED: 2,
	ID.SLIPPERY: -1,
	ID.WINDY: 4,
	# statuses / buffs / debuffs (unit effects; see each handler's config)
	ID.FEATHER: 2,
	ID.STAGGERED: 1,
	ID.MAGNETISED: 3,
	ID.INDUCTION: 2,
	ID.SQUISHED: 2,
	ID.DISEASED: 4,
	ID.PLAGUED: 4,
	ID.CONFUSE: 3,
	ID.DISABLE: 3,
	ID.HASTE: 4,
	ID.IMMOBILIZE: 3,
	ID.SLEEP: 3,
	ID.SLOW: 4,
	ID.STOP: 2,
	ID.BERSERK: 3,
	ID.BLIND: 3,
	ID.CHARM: 3,
	ID.DOOM: 3,
	ID.PETRIFY: -1,	# permanent until cured
	ID.POISON: 4,
	ID.SILENCE: 3,
	ID.FLOAT: 4,
	ID.INVISIBLE: 3,
	ID.PROTECT: 4,
	ID.REFLECT: 4,
	ID.REGEN: 4,
	ID.SHELL: 4,
	ID.ATTACK_UP: 3,
	ID.ATTACK_DOWN: 3,
	ID.DEFENSE_UP: 3,
	ID.DEFENSE_DOWN: 3,
	ID.MAGIC_UP: 3,
	ID.MAGIC_DOWN: 3,
	ID.CRIT_UP: 3,
	ID.CRIT_DOWN: 3,
	ID.SPEED_UP: 3,
	ID.SPEED_DOWN: 3,
}

# how many ticks an effect must remain active before triggering its threshold
# consequence (e.g. burning converts contiguous stone to lava after 3 ticks).
# -1 = no threshold: the effect never self-expires or converts on a timer.
const DURATION_THRESHOLD_TICKS: Dictionary = {
	ID.BURNING: 3,
	ID.PLAGUED: 3,	# a tile plagued for 3 ticks turns to PLAGUE terrain
	ID.FROZEN: -1,	# permanent — no threshold expiry (converts instantly instead)
	ID.SOAKED: 2,
	ID.REDHOT: 2,
	ID.SLIPPERY: -1,
}

const LIQUID_TERRAIN: Array[BattleTileData.TerrainType] = [
	TYPE.WATER,
	# add ACID_POOL etc. here as they're implemented
]
