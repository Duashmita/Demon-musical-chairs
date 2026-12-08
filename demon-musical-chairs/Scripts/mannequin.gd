extends Node2D
class_name Mannequin
##MANNEQUIN

## NPC behaviour:
##   WANDER -> music playing: walk to random nearby spots, pause, repeat
##   SEEK -> music stopped: freeze a moment, then walk to the best free chair
##           and sit once its red line shows. If no chair is left, sometimes
##           walk up to someone sitting down and kick them off theirs.
##   SEATED -> sitting on a chair
##   OUT -> lost the round, or kicked into the blood

enum State { WANDER, SEEK, SEATED, OUT, PLAYER, FALSE }

## From the node's position down to the feet (feet are on sprite row 61).
const FEET_OFFSET := Vector2(0, 29)
## Kick: 3 frames picked from the 8-frame kick animation in the sprite sheet:
## wind-up, foot out (the frame with the blue impact marks), foot back down.
const KICK_FRAMES := [3, 5, 7]
## How long each of those 3 frames is shown, in seconds.
const KICK_FRAME_TIME := 0.1

## Walking speed in pixels per second (NPCs get +/-15% so they're not equal).
@export var npc_speed := 70.0
@export var player_speed := 85.0

var state := State.WANDER
var controller: RoundController
## The chair this NPC is heading to (or sitting on).
var target_chair: ChairSlot = null
var speed := 70.0
var is_player := false

## Which way we're facing: "forward" (down the screen), "back", "left" or
## "right". Picks the walk/kick animation.
var facing := "forward"
## Points still to walk through, from NavGrid.find_path().
var path := PackedVector2Array()
## Seconds left before doing something else (pausing while wandering, or the
## short freeze when the music stops).
var wait_left := 0.0
## How long the current kick has been going, or -1 when not kicking.
var kick_time := -1.0
## The seated mannequin this NPC is going to kick off its chair (or null).
var kick_target: Mannequin = null
## Whether this NPC already decided (this round) if it will go kick someone.
var decided_to_kick := false

@onready var sprite: AnimatedSprite2D = $AnimatedSprite2D


func _ready() -> void:
	speed = npc_speed * randf_range(0.85, 1.15)
	_stand_still()


## Turn this mannequin into the one the player controls.
func make_player() -> void:
	is_player = true
	state = State.PLAYER
	speed = player_speed


func get_feet() -> Vector2:
	return global_position + FEET_OFFSET


func set_feet(point: Vector2) -> void:
	global_position = point - FEET_OFFSET


func is_seated() -> bool:
	return state == State.SEATED


func is_out() -> bool:
	return state == State.OUT


# --- Called by RoundController ----

## Music started: NPCs wander around.
func start_wandering() -> void:
	if is_player:
		return
	state = State.WANDER
	path.clear()
	wait_left = randf_range(0.0, 0.8)   # don't all set off on the same frame


## Music stopped: NPCs freeze for a moment (reaction time), then go for a chair.
func start_seeking() -> void:
	if is_player:
		return
	state = State.SEEK
	path.clear()
	target_chair = null
	kick_target = null
	decided_to_kick = false
	wait_left = randf_range(0.15, 0.6)
	_stand_still()


## Put this mannequin on `chair` and stop moving.
func sit_on(chair: ChairSlot) -> void:
	target_chair = chair
	if "chair_frames_fake" in target_chair.Name:
		state = State.FALSE 
	else:
		state = State.SEATED
		path.clear()
		set_feet(chair.point())
		facing = "forward"
		_stand_still()


## Round over and no chair: grey out and stop.
func lose() -> void:
	state = State.OUT
	modulate = Color(0.45, 0.45, 0.5)
	_stand_still()


## The bridges changed, so any path we're following may be wrong.
func forget_path() -> void:
	path.clear()


# --- Every frame ---

func _physics_process(delta: float) -> void:
	States(delta)


func States(delta):
	if state == State.OUT or state == State.SEATED:
		return
	# A kick plays out fully before anything else happens.
	if state == State.FALSE:
		_update_False(delta)
	if kick_time >= 0.0:
		_update_kick(delta)
		return
	match state:
		State.PLAYER:
			_update_player(delta)
		State.WANDER:
			_update_wander(delta)
		State.SEEK:
			_update_seek(delta)

func _update_False(delta: float) -> void:
	_update_wander(delta) 
	get_tree().create_timer(10.0).timeout
	_update_seek(delta)

## Player: kick on "Kick", otherwise walk with the "Move ..." keys.
func _update_player(delta: float) -> void:
	if Input.is_action_just_pressed(&"Kick"):
		_start_kick()
		return
	var input := Input.get_vector(&"Move left", &"Move Right", &"Move Back", &"Move Front")
	if input == Vector2.ZERO:
		_stand_still()
		return
	# Move the feet, but only onto walkable tiles. X and Y are tried
	# separately so that walking diagonally into an edge slides along it.
	var feet := get_feet()
	var step := input * speed * delta
	if controller.grid.is_walkable_point(feet + Vector2(step.x, 0)):
		feet.x += step.x
	if controller.grid.is_walkable_point(feet + Vector2(0, step.y)):
		feet.y += step.y
	set_feet(feet)
	_play_walk(input)


## NPC while the music plays: walk somewhere nearby, pause, repeat.
func _update_wander(delta: float) -> void:
	if wait_left > 0.0:
		wait_left -= delta
		_stand_still()
		return
	if path.is_empty():
		path = controller.grid.random_path_near(get_feet(), controller.wander_range)
	if _walk_along_path(delta):
		wait_left = randf_range(0.2, 1.2)   # got there; pause a moment


## NPC after the music stops: get a chair (or kick someone off one).
func _update_seek(delta: float) -> void:
	# Short freeze when the music stops.
	if wait_left > 0.0:
		wait_left -= delta
		return

	# Someone else sat on our chair first: forget it and pick another.
	if target_chair != null and not target_chair.is_free_for(self):
		target_chair = null
		path.clear()

	# Pick a chair if we don't have one.
	if target_chair == null:
		target_chair = controller.choose_chair_for(self)
		if target_chair == null:
			_no_chair_left(delta)
			return
		path = controller.grid.find_path(get_feet(), target_chair.point())

	# Walk there. Once on it, try to sit every frame: it only works once
	# the red line is showing, so until then we just stand on it and wait.
	if _walk_along_path(delta):
		_stand_still()
		if target_chair.try_claim(self):
			sit_on(target_chair)


## NPC with no free chair to go to. The first time this happens in a round,
## roll the dice: with chance `npc_kick_chance` go kick someone off their
## chair; otherwise just wander until time runs out.
func _no_chair_left(delta: float) -> void:
	if not decided_to_kick:
		decided_to_kick = true
		if randf() < controller.npc_kick_chance:
			kick_target = controller.nearest_seated(self)
			path.clear()

	if kick_target == null or not is_instance_valid(kick_target) or not kick_target.is_seated():
		kick_target = null
		_update_wander(delta)
		return

	# Walk to the spot right next to them, then face them and kick.
	if path.is_empty():
		var spot := _spot_next_to(kick_target)
		path = controller.grid.find_path(get_feet(), spot)
	if _walk_along_path(delta):
		_face_towards(kick_target.get_feet() - get_feet())
		kick_target = null
		_start_kick()


## A walkable point one kick-length beside `other` (the nearest such side).
func _spot_next_to(other: Mannequin) -> Vector2:
	var best := other.get_feet() + Vector2.LEFT * controller.kick_reach
	for side in [Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
		var spot: Vector2 = other.get_feet() + side * controller.kick_reach
		if controller.grid.is_walkable_point(spot) \
				and spot.distance_to(get_feet()) < best.distance_to(get_feet()):
			best = spot
	return best


# --- Kicking ---

func _start_kick() -> void:
	kick_time = 0.0
	# The sheet's kick animations are "kick front/back/left/right".
	var kick_name := "kick front" if facing == "forward" else "kick " + facing
	sprite.animation = kick_name
	sprite.stop()   # we pick the frames ourselves
	sprite.frame = KICK_FRAMES[0]


## Show the right kick frame for the time so far. The kick lands when the
## foot-out frame starts; after the last frame we're back to standing.
func _update_kick(delta: float) -> void:
	var frame_before := int(kick_time / KICK_FRAME_TIME)
	kick_time += delta
	var frame_now := int(kick_time / KICK_FRAME_TIME)
	if frame_now >= KICK_FRAMES.size():
		kick_time = -1.0
		_stand_still()
		return
	sprite.frame = KICK_FRAMES[frame_now]
	if frame_before == 0 and frame_now == 1:
		controller.kick(self, facing_direction())


## The way we're facing, as a unit vector.
func facing_direction() -> Vector2:
	match facing:
		"right": return Vector2.RIGHT
		"left": return Vector2.LEFT
		"back": return Vector2.UP
	return Vector2.DOWN


## We got kicked in direction `dir`: leave our chair, fly off the platform
## into the blood, sink, and disappear.
func get_kicked(dir: Vector2) -> void:
	if state == State.OUT:
		return
	if target_chair != null:
		target_chair.release(self)   # chair goes back to open (if we were on it)
	state = State.OUT
	kick_time = -1.0
	path.clear()
	controller.on_kicked_out(self)

	# Find where we land: keep going in the kick direction until we're off
	# the floor. If we fly onto a bridge, fall off its side instead of
	# sliding down its whole length.
	var grid := controller.grid
	var land := get_feet()
	var turned := false   # only turn off a bridge once
	while grid.is_walkable_point(land):
		land += dir * 8.0
		if not turned and grid.bridge_cells.has(grid.cell_of(land)):
			dir = _quickest_way_off(land, Vector2(dir.y, -dir.x))   # sideways
			turned = true
	land += dir * 20.0   # a little further, so we're properly in the blood

	# Animate: fly there tipping over, then turn red, shrink and fade out.
	_face_towards(-dir)   # look back at whoever kicked us
	_stand_still()
	z_index = 1           # draw above the floor while flying
	var fly_time := clampf(get_feet().distance_to(land) / 420.0, 0.15, 0.8)
	var tween := create_tween()
	tween.tween_property(self, "global_position", land - FEET_OFFSET, fly_time) \
		.set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_QUAD)
	tween.parallel().tween_property(self, "rotation", PI / 2 * signf(dir.x + 0.01), fly_time)
	tween.tween_property(self, "modulate", Color(0.8, 0.05, 0.05, 0.0), 0.7)
	tween.parallel().tween_property(self, "scale", Vector2(0.6, 0.6), 0.7)
	tween.tween_callback(_vanish)


## Which of `side` or -`side` leaves the floor sooner from `point`.
func _quickest_way_off(point: Vector2, side: Vector2) -> Vector2:
	for i in range(1, 40):
		if not controller.grid.is_walkable_point(point + side * 8.0 * i):
			return side
		if not controller.grid.is_walkable_point(point - side * 8.0 * i):
			return -side
	return side


## End of the sink animation.
func _vanish() -> void:
	visible = false
	if is_player:
		controller.on_player_sank()   # player lost; the level restarts
	else:
		queue_free()


# --- Walking and animation ---

## Move the feet along `path` at `speed`. Returns true once the end of the
## path is reached (or if there is no path).
func _walk_along_path(delta: float) -> bool:
	var step := speed * delta
	while not path.is_empty():
		var to_next := path[0] - get_feet()
		if to_next.length() <= step:
			# Reach this point and spend the rest of the step on the next one.
			set_feet(path[0])
			step -= to_next.length()
			path.remove_at(0)
		else:
			set_feet(get_feet() + to_next.normalized() * step)
			_play_walk(to_next)
			return false
	return true


## Set `facing` from a direction (whichever of x / y is bigger wins).
func _face_towards(dir: Vector2) -> void:
	if absf(dir.x) > absf(dir.y):
		facing = "right" if dir.x > 0 else "left"
	else:
		facing = "forward" if dir.y > 0 else "back"


## Play the walk animation for direction `dir`.
func _play_walk(dir: Vector2) -> void:
	_face_towards(dir)
	sprite.speed_scale = speed / 40.0   # faster walkers move their legs faster
	sprite.play("walk " + facing)


## Show the standing pose: first frame of the walk animation, not moving.
func _stand_still() -> void:
	sprite.animation = "walk " + facing
	sprite.stop()
	sprite.frame = 0
