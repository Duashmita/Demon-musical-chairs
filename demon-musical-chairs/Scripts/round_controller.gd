extends Node
class_name RoundController
## Runs one round of musical chairs in a level.
##
## Every level scene in Scenes/Levels/ has a "RoundController" node with this
## script. It finds the level's other nodes by name:
##   Ground    TileMapLayer with the platforms
##   Bridges   node holding one TileMapLayer per bridge (hidden = not there)
##   Chairs    node holding the chair sprites
##   MusicBox  the music box sprite
##   PathPoints  invisible Marker2D reference points (optional):
##     Bridges   two per bridge, where it meets a platform, named after the
##               bridge plus _A / _B (e.g. "Bridge_2_to_3_A")
##     Spawns    where the mannequins start the round
##
## A round goes through these phases:
##   INTRO     1 second of nothing, so the level is on screen first
##   MUSIC     music box spins, chairs are hidden, NPCs wander around.
##             Lasts a random time between music_min_time and music_max_time.
##   SCRAMBLE  music stops. Chairs grow for chair_grow_time seconds, then show
##             their red line; the first mannequin on a chair gets it (ritual
##             circle). Everyone has scramble_time seconds from the music
##             stopping.
##   OVER      anyone without a chair is out. If the player got one, the next
##             level loads; if not, this level restarts.
##
## Kicking: the player (Space) and sometimes NPCs kick. A kicked mannequin
## loses its chair and flies into the blood (see Mannequin.get_kicked).

## Sent when the round ends; `player_won` is true if the player got a chair.
signal round_over(player_won: bool)

enum Phase { INTRO, MUSIC, SCRAMBLE, OVER }

## Level order. Getting a chair loads the next one in this list.
const LEVELS := [
	"res://Scenes/Levels/level1_round1.tscn",
	"res://Scenes/Levels/level1_round2.tscn",
	"res://Scenes/Levels/level1_round3.tscn",
	"res://Scenes/Levels/level2_round1.tscn",
	"res://Scenes/Levels/level2_round2.tscn",
	"res://Scenes/Levels/level2_round3.tscn",
	"res://Scenes/Levels/Victory.tscn",
]

## The 8 mannequin colours, spawned in this order.

## How many mannequins to spawn, the player included.

## Which one the player controls, as a position in MANNEQUIN_SCENES (0 = pink).
@export var player_index := 0
## Seconds before the music starts.
@export var intro_delay := 1.0
## The music plays for a random number of seconds in this range.
@export var music_min_time := 8.0
@export var music_max_time := 15.0
## Seconds the beige circle grows before the red line appears.
@export var chair_grow_time := 2.0
## Seconds everyone has to get a chair, counted from the music stopping.
@export var scramble_time := 10.0
## How close (px) the player's feet must be to a chair's centre to sit on it.
@export var claim_radius := 20.0
## NPCs avoid crowding one chair: each other NPC already heading for a chair
## makes it look this many pixels further away.
@export var rival_penalty := 160.0
## While the music plays, NPCs wander to spots at most this far away (px).
@export var wander_range := 320.0
## A kick lands this far (px) in front of the kicker's feet...
@export var kick_reach := 26.0
## ...and hits whoever's feet are within this distance (px) of that spot.
@export var kick_radius := 24.0
## Chance that an NPC left with no chair goes and kicks someone off theirs.
@export var npc_kick_chance := 0.35
## Seconds the win/lose message shows before the next level loads.
@export var result_delay := 2.5

@export var player: Mannequin = null

var phase := Phase.INTRO
## Seconds left in the current phase.
var phase_time_left := 0.0
## Walkable map + pathfinding.
var grid := NavGrid.new()
var chairs: Array[ChairSlot] = []
var chair_left = chairs.size()
## The NPC mannequins still in the round (not the player).
var npcs: Array[Mannequin] = []

var holding

var ground: TileMapLayer
var bridges: Array[TileMapLayer] = []
var music_box: AnimatedSprite2D
var sound: AudioStreamPlayer2D
## Text at the top of the screen.
var hud: Label
## Level to load once the round is over, and the countdown until then.
var next_scene := ""
var change_scene_in := -1.0


func _ready() -> void:
	chairspawn()
	prepare()
	
func chairspawn():
	var level := get_parent()
	for chair_sprite in level.get_node("Chairs").get_children():
		var chair := ChairSlot.new(chair_sprite)
		chair.hide_chair()
		chairs.append(chair)
	
func prepare():
	var level := get_parent()
	ground = level.get_node("Ground")
	music_box = level.get_node("MusicBox")
	sound = level.get_node("CreepyWindUpMusic")
	for bridge in level.get_node("Bridges").get_children():
		bridges.append(bridge)
		# Showing/hiding a bridge changes where you can walk.
		bridge.visibility_changed.connect(_build_grid)
	_build_grid()

	_make_hud()
	phase = Phase.INTRO
	phase_time_left = intro_delay
	# The level is still being set up while this runs, and Godot doesn't
	# allow adding nodes to it until that's done, so spawn a moment later.
	_spawn_mannequins.call_deferred()


## Work out the walkable map. The music box blocks the 2x2 tiles under it.
func _build_grid() -> void:
	var box := music_box.global_position
	var music_box_tiles := [box + Vector2(-16, 0), box + Vector2(16, 0),
		box + Vector2(-16, 24), box + Vector2(16, 24)]
	grid.build(ground, bridges, music_box_tiles, _bridge_end_markers())
	for npc in npcs:
		npc.forget_path()   # old paths may cross a bridge that's gone

## Read the invisible bridge-end markers in PathPoints/Bridges.
## Each bridge has two, named after it with _A and _B on the end
## (e.g. "Bridge_2_to_3_A"). Returns bridge name -> list of world points.
func _bridge_end_markers() -> Dictionary:
	var ends := {}
	var markers := get_parent().get_node_or_null("PathPoints/Bridges")
	if markers == null:
		return ends   # level has no markers; NavGrid falls back on its own
	for marker in markers.get_children():
		# "Bridge_2_to_3_A" -> "Bridge_2_to_3"
		var bridge_name: String = marker.name.left(-2)
		if not ends.has(bridge_name):
			ends[bridge_name] = []
		ends[bridge_name].append(marker.global_position)
	return ends


## Spawn the mannequins, then make one the player.
func _spawn_mannequins() -> void:
	# A node to hold them, with y-sort on so lower ones draw in front.
	var holder := Node2D.new()
	holder.name = "Mannequins"
	holder.y_sort_enabled = true
	get_parent().add_child(holder)

	# Spawn spots come from the invisible markers in PathPoints/Spawns.
	var spots: Array[Vector2] = []
	var markers := get_parent().get_node_or_null("PathPoints/Spawns")
	if markers != null:
		for marker in markers.get_children():
			spots.append(marker.global_position)
	# No markers: use any platform floor you can walk to from the music box
	# (some levels start with bridges hidden), not right on top of a chair.
	if spots.is_empty():
		var reachable := grid.reachable_from(grid.cell_of(music_box.global_position))
		for cell in grid.floor_cells:
			var point := grid.world_of(cell)
			if reachable.has(cell) and _distance_to_nearest_chair(point) > 48.0:
				spots.append(point)
	if spots.is_empty():   # shouldn't happen, but never spawn nowhere
		for cell in grid.floor_cells:
			spots.append(grid.world_of(cell))
	# Mix them up so each colour starts somewhere different every round.
	spots.shuffle()

	for i in Information.MANEQUIN_COUNT:
		var mannequin: Mannequin = load(Information.MANNEQUIN_SCENES[i % Information.MANNEQUIN_SCENES.size()]).instantiate()
		mannequin.controller = self
		holder.add_child(mannequin)
		mannequin.set_feet(spots[i % spots.size()])
		if i == player_index:
			player = mannequin
			player.make_player()
		else:
			npcs.append(mannequin)

	_add_camera()



func _distance_to_nearest_chair(point: Vector2) -> float:
	var nearest := INF
	for chair in chairs:
		nearest = minf(nearest, chair.point().distance_to(point))
	return nearest


## A camera that follows the player and stops at the edges of the level.
func _add_camera() -> void:
	var camera := Camera2D.new()
	camera.position_smoothing_enabled = true
	# Edges = the outermost walkable tiles, plus a 96px border.
	var left := INF
	var top := INF
	var right := -INF
	var bottom := -INF
	for cell in grid.walkable:
		var point := grid.world_of(cell)
		left = minf(left, point.x)
		top = minf(top, point.y)
		right = maxf(right, point.x)
		bottom = maxf(bottom, point.y)
	camera.limit_left = int(left) - 96
	camera.limit_top = int(top) - 96
	camera.limit_right = int(right) + 96
	camera.limit_bottom = int(bottom) + 96
	camera.zoom = Vector2(2,2)
	player.add_child(camera)
	camera.make_current()


# --- The round, frame by frame ---------------------------------------------

func _process(delta: float) -> void:
	playernull()
	Phaseover(delta)
	Failchair(delta)
	
func playernull():
	if player == null:
		return   # mannequins not spawned yet

func Failchair(delta):
	if player.is_seated() == false:
		if _all_chairs_taken() == true:
			$"../Return_Death".play()
			await get_tree().create_timer(2.0).timeout 
			$"../Return_Death".stop()
			get_tree().change_scene_to_file("res://Scenes/Levels/Contract.tscn")

func Phaseover(delta):
	# Round over: count down, then load the next level (or this one again).
	if phase == Phase.OVER:
		if change_scene_in > 0.0:
			change_scene_in -= delta
			if change_scene_in <= 0.0:
				get_tree().change_scene_to_file(next_scene)
		return

	phase_time_left -= delta
	match phase:
		Phase.INTRO:
			if phase_time_left <= 0.0:
				start_music()
		Phase.MUSIC:
			if phase_time_left <= 0.0:
				stop_music()
		Phase.SCRAMBLE:
			_let_player_sit()
			# Normally the round runs until time is up. It can end early once
			# the player has a chair and every chair is taken.
			if (player.is_seated()):
				##and _all_chairs_taken()
				_end_round()
	_update_hud()


func start_music() -> void:
	phase = Phase.MUSIC
	phase_time_left = 13
	#randf_range(music_min_time, music_max_time)
	music_box.play(&"spin")
	for npc in npcs:
		npc.start_wandering()
	$"../PopGoesWeasel".play()


## Stop the music now. Also called automatically when the music time runs out.
func stop_music() -> void:
	$"../PopGoesWeasel".stop()
	phase = Phase.SCRAMBLE
	phase_time_left = scramble_time
	music_box.pause()   # the box stops spinning
	for chair in chairs:
		chair.appear(chair_grow_time)
	for npc in npcs:
		npc.start_seeking()


## The player sits on a chair just by standing on it once the red line shows.
func _let_player_sit() -> void:
	if player.is_seated() or player.is_out():
		return
	for chair in chairs:
		if player.get_feet().distance_to(chair.point()) <= claim_radius \
				and chair.try_claim(player):
			player.sit_on(chair)
			return


func _all_chairs_taken() -> bool:
	for chair in chairs:
		if chair.occupant == null:
			chair_left += 1
			return false
	return true
	


func _end_round() -> void:
	phase = Phase.OVER
	for npc in npcs:
		if not npc.is_seated():
			npc.lose()
	var player_won := player.is_seated()
	if not player_won and not player.is_out():
		player.lose()

	# Next level on a win, this level again on a loss.
	var this_level := get_parent().scene_file_path
	var index := LEVELS.find(this_level)
	if not player_won:
		next_scene = this_level
		hud.text = "Kicked into the blood! Try again..." if player.is_out() and not player.visible \
			else "You're out! Try again..."
	elif index + 1 < LEVELS.size():
		next_scene = LEVELS[index + 1]
		hud.text = "You got a chair! Next level..."
		Information.MANNEQUIN_SCENES.remove_at(0)
		Information.MANEQUIN_COUNT -= 1
		Information.MINUS_MAX_CHAIR = Information.MAX_CHAIR_COUNT
		Information.MINUS_MAX_CHAIR -= Information.MINUS
		Information.CHAIR_COUNT = Information.MINUS_MAX_CHAIR
		Information.MINUS += 1
	else:
		next_scene = ""   # last level: stay here
		hud.text = "You got a chair! You beat every level!"
	if next_scene != "":
		change_scene_in = result_delay
	round_over.emit(player_won)


# --- Chairs and kicks (called by Mannequin) ----------------------------------

## The best chair for `npc` to run to, or null if none can be reached.
## "Best" = shortest walk, made a bit random (so NPCs don't all behave the
## same) and longer for every other NPC already going to that chair.
func choose_chair_for(npc: Mannequin) -> ChairSlot:
	var best: ChairSlot = null
	var best_cost := INF
	for chair in chairs:
		if not chair.is_free_for(npc):
			continue
		var path := grid.find_path(npc.get_feet(), chair.point())
		if path.is_empty():
			continue   # can't get there (bridge missing)
		var cost := NavGrid.path_length(npc.get_feet(), path) * randf_range(0.9, 1.1)
		for other in npcs:
			if other != npc and other.target_chair == chair:
				cost += rival_penalty
		if cost < best_cost:
			best_cost = cost
			best = chair
	return best


## The seated mannequin (player included) that `npc` can walk to soonest,
## or null. Used by NPCs that decided to kick someone off a chair.
func nearest_seated(npc: Mannequin) -> Mannequin:
	var best: Mannequin = null
	var best_dist := INF
	for other in npcs + [player]:
		if other == npc or not other.is_seated():
			continue
		var path := grid.find_path(npc.get_feet(), other.get_feet())
		var dist: float = NavGrid.path_length(npc.get_feet(), path)
		if not path.is_empty() and dist < best_dist:
			best_dist = dist
			best = other
	return best


## `kicker` kicks in direction `dir` (a unit vector). The kick hits the
## mannequin whose feet are closest to the spot just in front of the kicker,
## if it's within kick_radius.
func kick(kicker: Mannequin, dir: Vector2) -> void:
	if phase != Phase.MUSIC and phase != Phase.SCRAMBLE:
		return
	var kick_spot := kicker.get_feet() + dir * kick_reach
	var victim: Mannequin = null
	var victim_dist := kick_radius
	for other in npcs + [player]:
		var dist: float = other.get_feet().distance_to(kick_spot)
		if other != kicker and not other.is_out() and dist <= victim_dist:
			victim = other
			victim_dist = dist
	if victim != null:
		victim.get_kicked(dir)


## A mannequin was kicked into the blood: it's no longer in the round.
func on_kicked_out(mannequin: Mannequin) -> void:
	npcs.erase(mannequin)
	


## The player finished sinking into the blood: they lose right away.
func on_player_sank() -> void:
	if phase != Phase.OVER:
		_end_round()


# --- On-screen text ----------------------------------------------------------

func _make_hud() -> void:
	var layer := CanvasLayer.new()   # draws on top of the game, ignores camera
	hud = Label.new()
	hud.set_anchors_and_offsets_preset(Control.PRESET_CENTER_TOP)
	hud.grow_horizontal = Control.GROW_DIRECTION_BOTH   # stay centred
	hud.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	hud.position.y = 12
	hud.add_theme_font_size_override(&"font_size", 22)
	hud.add_theme_constant_override(&"outline_size", 6)
	hud.add_theme_color_override(&"font_outline_color", Color.BLACK)
	layer.add_child(hud)
	add_child(layer)


func _update_hud() -> void:
	match phase:
		Phase.INTRO:
			hud.text = ""
		Phase.MUSIC:
			hud.text = "Music's playing...   (Space to kick)"
		Phase.SCRAMBLE:
			var msg := "You got a chair!" if player.is_seated() else "Find a chair! Chairs left: "
			hud.text = "%s  %.1f" % [msg, Information.CHAIR_COUNT]
