class_name SpriteStack
extends Node2D
## The 3D model of something that lives in the 2D simulation.
##
## The game logic is 2D (positions, physics, AI); this node sits in that 2D
## tree and owns the matching 3D model, keeping it glued to its own 2D
## position: 2D (x, y) px -> 3D (x, 0, y) * StackMesher.WORLD_SCALE metres.
##
## The model is either a drop-in scene from res://models/ (see StackMesher) or
## a voxel mesh built from the old sprite-stack slice art (StackModels).
## Models face +X at stack_rotation 0, so it can be set straight from a
## movement vector's angle().

const HUMAN_ARM_BONES: Array[Dictionary] = [
	{"upper": "LeftArm", "lower": "LeftForeArm", "side": -1.0},
	{"upper": "RightArm", "lower": "RightForeArm", "side": 1.0},
]
const HUMAN_ARM_MAX_SWING := 0.55
const HUMAN_ARM_SIDE_REACH := 0.16

@export var model: StringName = &""
@export var pixel_scale: float = 4.0
## Kept for scene compatibility; real shadows come from the 3D sun.
@export var cast_shadow: bool = true

## Facing, as a 2D angle (radians, 0 = +X, clockwise on the map).
var stack_rotation: float = 0.0:
	set(value):
		stack_rotation = value
		_apply()

## Vertical offset in 2D pixels, negative = up (walk bobbing, floating items).
var bob_offset: float = 0.0:
	set(value):
		bob_offset = value
		_apply()

## Height above the ground in 2D pixels (rooftop markers).
var elevation: float = 0.0:
	set(value):
		elevation = value
		_apply()

## Colour multiplier (fed zombies, car alarm flash, the CPU survivor...).
var tint: Color = Color.WHITE:
	set(value):
		tint = value
		_apply_tint()

## 0 = solid, 1 = invisible. Buildings fade when they cover the player.
var transparency: float = 0.0:
	set(value):
		transparency = value
		if _mesh:
			_mesh.transparency = value

var _frames: Array = []
var _meshes: Array = []  # one ArrayMesh per frame (voxel models only)
var _frame: int = 0
var _walk_time: float = 0.0
var _topple_t: float = 0.0  # 0 = upright, 1 = lying flat toward _topple_dir
var _topple_dir := Vector2.DOWN
var _topple_tween: Tween
var _flatten: float = 1.0  # vertical squash (collapse)

var _node: Node3D  # the 3D holder, positioned in world space
var _mesh: MeshInstance3D  # voxel model
var _external: Node3D  # drop-in model
var _anim: AnimationPlayer
var _human_arm_skeleton: Skeleton3D
var _human_arm_bones: Array[Dictionary] = []
var _zombie_arm_pose := false
var _human_arm_running := false
var _human_arm_speed_scale := 1.0
var _human_arm_phase := 0.0
var _human_arm_blend := 0.0
var _anim_walk := ""
var _anim_idle := ""
var _external_skin: Texture2D
var _clip_walk := StringName()
var _clip_idle := StringName()
var _clip_locked := false
var _overlay: StandardMaterial3D


func _init() -> void:
	set_notify_transform(true)


func _ready() -> void:
	if model != &"" and _frames.is_empty():
		set_model(model)


func _notification(what: int) -> void:
	match what:
		NOTIFICATION_TRANSFORM_CHANGED, NOTIFICATION_ENTER_TREE:
			_apply()
		NOTIFICATION_VISIBILITY_CHANGED:
			if _node:
				_node.visible = is_visible_in_tree()


func _process(delta: float) -> void:
	if _human_arm_skeleton == null:
		return
	# AnimationPlayer updates in the internal process phase before this pose adjustment.
	_update_human_arm_pose(delta)


## Shows the named model: res://models/<name>.* when present, otherwise the
## voxel version of the sprite-stack art with that name.
func set_model(model_name: StringName) -> void:
	build(StackModels.get_frames(model_name), model_name)


## Shows a model from slice frames (see StackModels). `model_name` lets a
## drop-in model from res://models/ take over.
func build(frames: Array, model_name: StringName = &"") -> void:
	model = model_name
	_frames = frames
	_frame = 0
	_meshes.clear()
	if _node:
		_node.queue_free()
	_node = null
	_mesh = null
	_external = null
	_anim = null
	_external_skin = null  # drop-in models bring their own atlas; configs reload
	_human_arm_skeleton = null
	_human_arm_bones.clear()
	_zombie_arm_pose = false
	_human_arm_running = false
	_human_arm_speed_scale = 1.0
	_human_arm_phase = 0.0
	_human_arm_blend = 0.0
	set_process(false)
	if frames.is_empty() or frames[0].is_empty():
		return
	_node = Node3D.new()
	add_child(_node)
	var voxel := pixel_scale * StackMesher.WORLD_SCALE
	var y_scale := StackMesher.height_scale(model_name)
	var scene := StackMesher.external_scene(model_name)
	if scene != null:
		_add_external(scene, StackMesher.stack_height(frames[0], voxel, y_scale))
	else:
		for frame: Array in frames:
			_meshes.append(StackMesher.mesh_for(frame, voxel, y_scale))
		_mesh = MeshInstance3D.new()
		_mesh.mesh = _meshes[0]
		_mesh.transparency = transparency
		_node.add_child(_mesh)
	_apply()
	_apply_tint()
	_node.visible = is_visible_in_tree() if is_inside_tree() else visible


func set_frame(index: int) -> void:
	if _frames.size() < 2:
		return
	index = index % _frames.size()
	if index == _frame:
		return
	_frame = index
	if _mesh:
		_mesh.mesh = _meshes[index]


## Replaces the texture on an external character model without affecting the 2D stack.
func set_external_skin(texture: Texture2D) -> void:
	_external_skin = texture
	if texture == null:
		if _external == null:
			return
		for visual in _external.find_children("*", "MeshInstance3D", true, false):
			(visual as MeshInstance3D).material_override = null
		return
	_apply_external_skin()


## Animation clip names for a drop-in model (e.g. the Sketchfab zombie's
## "Walk"/"Run"/"Idle_Attack"). Call before set_model(); if the model is
## already built, the clips are resolved and the idle pose replayed at once.
func set_anim_clips(walk: StringName, idle: StringName = &"") -> void:
	_clip_walk = walk
	_clip_idle = idle if idle != &"" else walk
	if _anim != null:
		var config := StackMesher.external_config(model)
		_anim_walk = _resolve_clip(_clip_walk, config, "walk")
		_anim_idle = _resolve_clip(_clip_idle, config, "idle")
		_clip_locked = false
		_play(_anim_idle, 1.0)


## Plays one clip on a drop-in model and holds it until release_clip() is
## called (e.g. a screamer's attack pose). Returns false for voxel stacks
## or missing clips.
func play_clip(clip: StringName) -> bool:
	if _anim == null:
		return false
	var resolved := _find_animation(String(clip))
	if resolved == "":
		return false
	_clip_locked = true
	_play(resolved, 1.0, false)
	return true


## Hands animation control back to play_walk()/stand() after play_clip().
func release_clip() -> void:
	_clip_locked = false


## Playback multiplier for drop-in models' walk clips, so the legs keep up
## with how fast the model slides across the ground.
const WALK_ANIM_SPEED := 2.0

## Advances the walk cycle; call every frame while moving.
func play_walk(delta: float, fps: float = 9.0) -> void:
	_walk_time += delta * fps
	if _human_arm_skeleton:
		_human_arm_running = true
		_human_arm_speed_scale = fps / 9.0 * WALK_ANIM_SPEED
	if _anim:
		if not _clip_locked:
			_play(_anim_walk, fps / 9.0 * WALK_ANIM_SPEED)
	else:
		set_frame(int(_walk_time))


## Returns to the neutral standing pose.
func stand() -> void:
	_walk_time = 0.0
	if _human_arm_skeleton:
		_human_arm_running = false
	if _anim:
		if not _clip_locked:
			_play(_anim_idle, 1.0)
	else:
		set_frame(1)


## Flattens the model to the ground (death).
func collapse() -> void:
	create_tween().tween_method(_set_flatten, _flatten, 0.08, 0.4).set_ease(Tween.EASE_IN)


## Tips the model over toward 2D `direction` over `duration` seconds
## (knockdowns). Returns the Tween so callers can await it.
func topple(direction: Vector2, duration: float) -> Tween:
	if _topple_tween:
		_topple_tween.kill()
	if direction.length_squared() > 0.0001:
		_topple_dir = direction.normalized()
	_topple_tween = create_tween()
	_topple_tween.tween_method(_set_topple, _topple_t, 1.0, maxf(duration, 0.01))
	return _topple_tween


## Stands a toppled model back up over `duration` seconds.
func rise(duration: float) -> Tween:
	if _topple_tween:
		_topple_tween.kill()
	_topple_tween = create_tween()
	_topple_tween.tween_method(_set_topple, _topple_t, 0.0, maxf(duration, 0.01))
	return _topple_tween


func _set_topple(t: float) -> void:
	_topple_t = t
	_apply()


func _set_flatten(value: float) -> void:
	_flatten = value
	_apply()


## Pushes the 2D state onto the 3D holder.
func _apply() -> void:
	if _node == null or not is_inside_tree():
		return
	var s := StackMesher.WORLD_SCALE
	var p := global_position
	# Bobbing is ignored while lying down, like the sprite stacks did.
	var lift := (elevation - bob_offset * (1.0 - _topple_t)) * s
	var basis := Basis(Vector3.UP, -stack_rotation)
	if _topple_t > 0.0:
		var axis := Vector3(_topple_dir.y, 0.0, -_topple_dir.x)
		basis = Basis(axis, _topple_t * PI * 0.5) * basis
	if _flatten != 1.0:
		basis = basis * Basis.from_scale(Vector3(1.0, _flatten, 1.0))
	_node.transform = Transform3D(basis, Vector3(p.x * s, lift, p.y * s))


func _apply_tint() -> void:
	if _mesh:
		_mesh.set_instance_shader_parameter(&"tint", tint)
	elif _external:
		# Drop-in models keep their own materials; wash the tint over them.
		var plain := tint.is_equal_approx(Color.WHITE)
		if _overlay == null and not plain:
			_overlay = StandardMaterial3D.new()
			_overlay.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			_overlay.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		if _overlay:
			_overlay.albedo_color = Color(tint.r, tint.g, tint.b, 0.0 if plain else 0.4)
			for visual in _external.find_children("*", "GeometryInstance3D", true, false):
				(visual as GeometryInstance3D).material_overlay = null if plain else _overlay


# --- Drop-in models -------------------------------------------------------------


func _add_external(scene: PackedScene, placeholder_height: float) -> void:
	var instance := scene.instantiate() as Node3D
	if instance == null:
		return
	var config := StackMesher.external_config(model)
	_external = Node3D.new()
	# glTF models face +Z; stacks face +X.
	_external.rotation.y = PI * 0.5 + deg_to_rad(float(config.get("yaw_deg", 0.0)))
	_external.add_child(instance)
	_node.add_child(_external)
	var zombie_model := StackMesher._external_model_name(model) == &"zombie"
	if model in [&"player", &"player_shove"] or zombie_model:
		var skeletons := instance.find_children("*", "Skeleton3D", true, false)
		if skeletons.is_empty():
			push_error("SpriteStack: external character model has no Skeleton3D for arm motion.")
		else:
			var skeleton := skeletons[0] as Skeleton3D
			if _cache_human_arm_bones(skeleton):
				_human_arm_skeleton = skeleton
				_zombie_arm_pose = zombie_model
				set_process(true)

	var animation_player := instance.get_node_or_null("AnimationPlayer") as AnimationPlayer
	if animation_player == null:
		var players := instance.find_children("*", "AnimationPlayer", true, false)
		if not players.is_empty():
			animation_player = players[0] as AnimationPlayer
	if animation_player != null:
		_anim = animation_player
		_anim.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_IDLE
		_load_external_animations(config)
		_clip_locked = false
		_anim_walk = _resolve_clip(_clip_walk, config, "walk")
		_anim_idle = _resolve_clip(_clip_idle, config, "idle")
		_play(_anim_idle, 1.0)
		if _anim_idle != "":
			# Apply the idle pose now so the model is measured as it will
			# stand, not in its bind pose (some exports bind lying down at
			# centimetre scale, which made the fit below explode).
			_anim.seek(0.0, true)

	# Fit the model to the placeholder height and stand it on the ground,
	# measuring the posed skeleton when there is one (a skinned mesh's AABB
	# stays at the bind pose, which exports do not keep sensible).
	var box := _posed_aabb(instance)
	if box.get_center().y < 0.0:
		# The pose hangs below its origin: an export whose bind pose is
		# upside down (flipped about X, so its facing is reversed too).
		# Pitch it upright, which also turns it back around to face +Z.
		instance.rotate_x(PI)
		box = _posed_aabb(instance)
	var target := float(config.get("height", placeholder_height))
	var fit := target / box.size.y if box.size.y > 0.0001 else 1.0
	_external.scale = Vector3.ONE * fit * float(config.get("scale", 1.0))
	var center := box.get_center()
	instance.position -= Vector3(center.x, box.position.y, center.z)

	var skin_path := String(config.get("skin", ""))
	if skin_path != "" and _external_skin == null:
		_external_skin = load(skin_path) as Texture2D
		if _external_skin == null:
			push_error("SpriteStack: could not load external model skin: " + skin_path)
	_apply_external_skin()


func _cache_human_arm_bones(skeleton: Skeleton3D) -> bool:
	var resolved_bones: Array[Dictionary] = []
	for arm in HUMAN_ARM_BONES:
		var upper_index := skeleton.find_bone(String(arm["upper"]))
		var lower_index := skeleton.find_bone(String(arm["lower"]))
		if upper_index < 0 or lower_index < 0:
			push_error("SpriteStack: expected arm bones were not found in the human rig.")
			return false
		resolved_bones.append({
			"upper": upper_index,
			"lower": lower_index,
			"side": float(arm["side"]),
		})
	_human_arm_bones = resolved_bones
	return true


func _update_human_arm_pose(delta: float) -> void:
	if _human_arm_running:
		_human_arm_phase = fposmod(
			_human_arm_phase + delta * TAU * _human_arm_speed_scale,
			TAU
		)
		_human_arm_blend = move_toward(_human_arm_blend, 1.0, delta * 8.0)
	else:
		_human_arm_blend = move_toward(_human_arm_blend, 0.0, delta * 8.0)

	for arm in _human_arm_bones:
		var upper_index := int(arm["upper"])
		var lower_index := int(arm["lower"])
		var side := float(arm["side"])
		var upper_pose := _human_arm_skeleton.get_bone_global_pose(upper_index)
		var lower_pose := _human_arm_skeleton.get_bone_global_pose(lower_index)
		var arm_direction := lower_pose.origin - upper_pose.origin
		if arm_direction.length_squared() < 0.0001:
			continue

		var side_phase := PI if side < 0.0 else 0.0
		var swing := sin(_human_arm_phase + side_phase) * HUMAN_ARM_MAX_SWING * _human_arm_blend
		var desired_direction: Vector3
		if _zombie_arm_pose:
			var reach_swing := sin(_human_arm_phase + side_phase) * 0.18 * _human_arm_blend
			desired_direction = Vector3(side * 0.12, -0.15 + reach_swing, -0.98).normalized()
		else:
			desired_direction = Vector3(
				side * HUMAN_ARM_SIDE_REACH,
				-cos(swing),
				sin(swing)
			).normalized()
		var correction := Quaternion(arm_direction.normalized(), desired_direction)
		upper_pose.basis = Basis(correction) * upper_pose.basis
		_human_arm_skeleton.set_bone_global_pose(upper_index, upper_pose)


func _load_external_animations(config: Dictionary) -> void:
	var animation_paths: Dictionary = config.get("animations", {})
	var library := AnimationLibrary.new()
	for animation_name in ["Idle", "Run"]:
		var key: String = animation_name.to_lower()
		var path := String(animation_paths.get(key, ""))
		if path == "":
			continue
		var packed := load(path) as PackedScene
		if packed == null:
			push_error("SpriteStack: could not load animation scene: " + path)
			continue
		var source := packed.instantiate()
		var source_player := source as AnimationPlayer
		if source_player == null:
			var players := source.find_children("*", "AnimationPlayer", true, false)
			if not players.is_empty():
				source_player = players[0] as AnimationPlayer
		if source_player == null:
			push_error("SpriteStack: animation scene has no AnimationPlayer: " + path)
			source.free()
			continue

		var source_name := _find_animation_in(source_player, key)
		if source_name == "":
			var available := source_player.get_animation_list()
			for candidate in available:
				if String(candidate).to_lower() != "reset":
					source_name = String(candidate)
					break
		if source_name == "":
			push_error("SpriteStack: no " + key + " animation found in " + path)
			source.free()
			continue
		library.add_animation(animation_name, source_player.get_animation(source_name).duplicate(true))
		source.free()

	if library.get_animation_list().is_empty():
		return
	if _anim.has_animation_library(&""):
		_anim.remove_animation_library(&"")
	_anim.add_animation_library(&"", library)


## The instance clip override when set and available, else the config name.
func _resolve_clip(clip: StringName, config: Dictionary, key: String) -> String:
	if clip != &"":
		var found := _find_animation(String(clip))
		if found != "":
			return found
	return _find_animation(String(config.get(key, key)))


func _find_animation_in(player: AnimationPlayer, wanted: String) -> String:
	for anim_name in player.get_animation_list():
		if String(anim_name).to_lower().contains(wanted):
			return String(anim_name)
	return ""


func _apply_external_skin() -> void:
	if _external == null or _external_skin == null:
		return
	var material := StandardMaterial3D.new()
	material.albedo_texture = _external_skin
	material.roughness = 0.85
	for visual in _external.find_children("*", "MeshInstance3D", true, false):
		(visual as MeshInstance3D).material_override = material


## Bounding box of `instance` in its own space, as currently posed: exact
## CPU-skinned vertex bounds for skinned meshes (a skinned mesh's own AABB
## stays at the bind pose, which exports do not keep sensible), else the
## visuals' static AABBs.
func _posed_aabb(instance: Node3D) -> AABB:
	var box := AABB()
	var first := true
	for node in instance.find_children("*", "MeshInstance3D", true, false):
		var mi := node as MeshInstance3D
		var skeleton := mi.get_node_or_null(mi.skeleton) as Skeleton3D
		if skeleton == null or mi.skin == null or mi.mesh == null:
			continue
		# Skeleton bone pose -> this instance's space (including the scene
		# root's own transform, which some exports scale or rotate).
		var to_instance := instance.transform * _relative_transform(instance, skeleton)
		# Bind index -> posed transform for that joint.
		var skin := mi.skin
		var joints: Array[Transform3D] = []
		for b in skin.get_bind_count():
			var bone := skin.get_bind_bone(b)
			if bone < 0:
				bone = skeleton.find_bone(skin.get_bind_name(b))
			var pose := skeleton.get_bone_global_pose(bone) if bone >= 0 else Transform3D.IDENTITY
			joints.append(to_instance * pose * skin.get_bind_pose(b))
		for surface in mi.mesh.get_surface_count():
			var arrays := mi.mesh.surface_get_arrays(surface)
			var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
			var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
			if bones.is_empty():
				continue
			var influences := bones.size() / verts.size()
			for v in verts.size():
				var p := Vector3.ZERO
				var total := 0.0
				for k in influences:
					var w := weights[v * influences + k]
					if w <= 0.0:
						continue
					p += joints[bones[v * influences + k]] * verts[v] * w
					total += w
				if total <= 0.0:
					continue
				if first:
					box = AABB(p, Vector3.ZERO)
					first = false
				else:
					box = box.expand(p)
	if first or box.size.y <= 0.0001:
		return _visual_aabb(instance, Transform3D.IDENTITY)
	return box


## Transform of `descendant` relative to `root` (neither needs to be in-tree).
func _relative_transform(root: Node3D, descendant: Node3D) -> Transform3D:
	var xform := Transform3D.IDENTITY
	var node: Node = descendant
	while node != null and node != root:
		if node is Node3D:
			xform = (node as Node3D).transform * xform
		node = node.get_parent()
	return xform


## Bounding box of every visual under `node`, in the scene root's space.
func _visual_aabb(node: Node, xform: Transform3D) -> AABB:
	var box := AABB()
	var local := xform
	if node is Node3D:
		local = xform * (node as Node3D).transform
	if node is VisualInstance3D:
		box = local * (node as VisualInstance3D).get_aabb()
	for child in node.get_children():
		var child_box := _visual_aabb(child, local)
		if child_box.size == Vector3.ZERO:
			continue
		box = child_box if box.size == Vector3.ZERO else box.merge(child_box)
	return box


func _find_animation(wanted: String) -> String:
	if _anim.has_animation(wanted):
		return wanted
	for anim_name in _anim.get_animation_list():
		if String(anim_name).to_lower().contains(wanted.to_lower()):
			return anim_name
	return ""


## Walk/idle cycles loop; one-shot clips (play_clip) hold their last frame.
func _play(anim_name: String, speed: float, loop: bool = true) -> void:
	if anim_name == "":
		return
	_anim.speed_scale = speed
	if _anim.current_animation != anim_name:
		_anim.get_animation(anim_name).loop_mode = \
				Animation.LOOP_LINEAR if loop else Animation.LOOP_NONE
		_anim.play(anim_name, 0.15)
