class_name ObjectSpawner
extends Marker2D

@export var fake_object_to_spawn: PackedScene
@export var real_object_to_spawn: PackedScene

var _spawned_obj_real: Node2D = null
var _spawned_obj_fake: Node2D = null

func _ready() -> void:
	spawn_object()

func spawn_object() -> void:
	if fake_object_to_spawn == null and real_object_to_spawn == null:
		return
	if _spawned_obj_real != null:
		return
	_spawned_obj_real = real_object_to_spawn.instantiate()
	add_child(_spawned_obj_real)
	_spawned_obj_fake = fake_object_to_spawn.instantiate()
	add_child(_spawned_obj_real)
