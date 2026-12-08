extends RefCounted
class_name ChairSlot
## CHAIR MECHANIC

## A chair goes through these looks:
##   hidden -> while the music plays
##   growing -> music stopped; the beige circle grows for `grow_time` seconds
##   open -> red line showing; the first mannequin standing on it gets it
##   taken -> ritual circle; `occupant` holds the mannequin sitting there

## Frame of the "appear" animation that shows the red line.
const RED_FRAME := 4

## The chair's sprite in the level scene.
var sprite: AnimatedSprite2D 
var Name : PackedStringArray
## The mannequin sitting on this chair, or null if nobody is.
var occupant: Node = null


func _init(chair_sprite: AnimatedSprite2D) -> void:
	sprite = chair_sprite
	Name = sprite.sprite_frames.get_animation_names()

## Where to stand to sit on this chair (the centre of the circle).
func point() -> Vector2:
	return sprite.global_position


## Hide the chair (used while the music is playing).
func hide_chair() -> void:
	sprite.stop()
	sprite.visible = false
	occupant = null


## Start the "appear" animation so the red line shows up exactly
## `grow_time` seconds from now.
func appear(grow_time: float) -> void:
	occupant = null
	sprite.visible = true
	# The red line is RED_FRAME frames into the animation. At the animation's
	# normal speed (frames per second) that takes RED_FRAME / fps seconds, so
	# we scale the playback speed to make it take grow_time seconds instead.
	var fps := sprite.sprite_frames.get_animation_speed(&"appear")
	sprite.speed_scale = RED_FRAME / (grow_time * fps)
	sprite.play(&"appear")


## True when the red line is showing and nobody is sitting on the chair.
func is_open() -> bool:
	return sprite.visible and occupant == null \
		and sprite.animation == &"appear" and sprite.frame == RED_FRAME


## True if `who` could still end up on this chair (it's showing and either
## empty or already theirs). NPCs use this to tell if they should give up.
func is_free_for(who: Node) -> bool:
	return sprite.visible and (occupant == null or occupant == who)


## Try to sit `who` on the chair. Only works once the red line is showing.
## Returns true if `who` is sitting on it after the call.
func try_claim(who: Node) -> bool:
	if occupant == who:
		return true
	if not is_open():
		return false
	occupant = who
	sprite.speed_scale = 1.0
	sprite.play(&"taken")   # turns into the ritual circle
	return true


## `who` was kicked off: the chair goes back to the open red-line circle.
func release(who: Node) -> void:
	if occupant != who:
		return
	occupant = null
	sprite.animation = &"appear"
	sprite.frame = RED_FRAME
	sprite.pause()   # stay on the red-line frame
