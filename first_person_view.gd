extends Node
## Procedural first-person rendering layered over the live 2D simulation.

const WORLD_SCALE := 0.02
const PLAYER_EYE_HEIGHT := 1.58
const LOOK_SENSITIVITY := 0.0025
const ENVIRONMENT_BACKGROUND := Color(0.035, 0.055, 0.075)
const MAX_VIEW_DISTANCE := 4000.0
const CHARACTER_FACING_OFFSET := PI
const CHARACTER_MODEL_PATH := "res://New 3D Characters,Zombies,and animations/Model/characterMedium.fbx"
const CHARACTER_ANIMATION_PATHS := {
	"idle": "res://New 3D Characters,Zombies,and animations/Animations/idle.fbx",
	"run": "res://New 3D Characters,Zombies,and animations/Animations/run.fbx",
}
const CHARACTER_SKIN_PATHS := {
	"survivor_male": "res://New 3D Characters,Zombies,and animations/Skins/survivorMaleB.png",
	"survivor_female": "res://New 3D Characters,Zombies,and animations/Skins/survivorFemaleA.png",
	"zombie_a": "res://New 3D Characters,Zombies,and animations/Skins/zombieA.png",
	"zombie_c": "res://New 3D Characters,Zombies,and animations/Skins/zombieC.png",
}
const BUILDING_COLORS := [
	Color(0.28, 0.32, 0.38), Color(0.36, 0.31, 0.27),
	Color(0.31, 0.36, 0.33), Color(0.38, 0.35, 0.29),
]
const CAR_COLORS := [
	Color(0.42, 0.12, 0.1), Color(0.13, 0.25, 0.34), Color(0.48, 0.38, 0.18),
]

var active: bool = false
var _main: Node2D
var _layer: CanvasLayer
var _viewport: SubViewport
var _camera: Camera3D
var _environment: Environment
var _world_root: Node3D
var _yaw: float = 0.0
var _pitch: float = 0.0
var _swoop_progress: float = 1.0
var _camera_back_distance: float = 3.0
var _entity_refresh: float = 0.0
var _entity_nodes: Dictionary = {}
var _building_nodes: Array[Dictionary] = []
var _character_model_scene: PackedScene
var _character_animations: Dictionary = {}
var _character_animation_root: NodePath
var _character_skins: Dictionary = {}
var _character_skin_materials: Dictionary = {}
var _player_character: Dictionary = {}
var _character_assets_loaded: bool = false


func setup(game: Node2D) -> void:
	_main = game
	process_mode = Node.PROCESS_MODE_ALWAYS
	_create_viewport()
	_build_world()
	_update_vision_range()
	_layer.visible = false


func _create_viewport() -> void:
	_layer = CanvasLayer.new()
	_layer.name = "FirstPersonLayer"
	_layer.layer = 4
	_layer.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_layer)

	var container := SubViewportContainer.new()
	container.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	container.mouse_filter = Control.MOUSE_FILTER_IGNORE
	container.stretch = true
	_layer.add_child(container)

	_viewport = SubViewport.new()
	_viewport.size = Vector2i(1280, 720)
	_viewport.own_world_3d = true
	_viewport.transparent_bg = false
	_viewport.gui_disable_input = true
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	container.add_child(_viewport)

	_world_root = Node3D.new()
	_world_root.name = "ProceduralCity"
	_viewport.add_child(_world_root)

	var environment := Environment.new()
	environment.background_mode = Environment.BG_COLOR
	environment.background_color = ENVIRONMENT_BACKGROUND
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color(0.48, 0.55, 0.66)
	environment.ambient_light_energy = 0.8
	_environment = environment
	var world_environment := WorldEnvironment.new()
	world_environment.environment = environment
	_world_root.add_child(world_environment)

	var sunlight := DirectionalLight3D.new()
	sunlight.rotation_degrees = Vector3(-48.0, -32.0, 0.0)
	sunlight.light_color = Color(1.0, 0.88, 0.72)
	sunlight.light_energy = 1.25
	sunlight.shadow_enabled = true
	_world_root.add_child(sunlight)

	_camera = Camera3D.new()
	_camera.current = true
	_camera.fov = 82.0
	_world_root.add_child(_camera)
	_add_hud()


func _add_hud() -> void:
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_layer.add_child(overlay)

	var reticle := ColorRect.new()
	reticle.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	reticle.position = Vector2(-2.0, -2.0)
	reticle.size = Vector2(4.0, 4.0)
	reticle.color = Color(0.92, 0.96, 0.88, 0.9)
	overlay.add_child(reticle)

	var controls := Label.new()
	controls.anchor_left = 0.0
	controls.anchor_top = 1.0
	controls.anchor_right = 1.0
	controls.anchor_bottom = 1.0
	controls.offset_left = 12.0
	controls.offset_top = -72.0
	controls.offset_right = -12.0
	controls.offset_bottom = -12.0
	controls.text = "WASD move   P pause / view controls\n" \
			+ "Esc toggle mouse capture"
	controls.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	controls.add_theme_color_override("font_color", Color(0.9, 0.94, 1.0))
	controls.add_theme_color_override("font_outline_color", Color(0.02, 0.03, 0.05, 0.95))
	controls.add_theme_constant_override("outline_size", 4)
	overlay.add_child(controls)


func _load_character_assets() -> void:
	_character_model_scene = load(CHARACTER_MODEL_PATH) as PackedScene
	if _character_model_scene == null:
		push_error("Could not load 3D character model: " + CHARACTER_MODEL_PATH)
	for skin_name: String in CHARACTER_SKIN_PATHS:
		var skin_path: String = CHARACTER_SKIN_PATHS[skin_name]
		var skin := load(skin_path) as Texture2D
		if skin == null:
			push_error("Could not load 3D character skin: " + skin_path)
		else:
			_character_skins[skin_name] = skin
	for animation_name: String in CHARACTER_ANIMATION_PATHS:
		_load_character_animation(animation_name, CHARACTER_ANIMATION_PATHS[animation_name])


func _load_character_animation(animation_name: String, path: String) -> void:
	var animation_scene := load(path) as PackedScene
	if animation_scene == null:
		push_error("Could not load 3D character animation scene: " + path)
		return
	var source_root := animation_scene.instantiate()
	var source_player := _find_animation_player(source_root)
	if source_player == null:
		push_error("3D character animation has no AnimationPlayer: " + path)
		source_root.free()
		return
	for source_animation_name: StringName in source_player.get_animation_list():
		if String(source_animation_name).to_lower().contains("reset"):
			continue
		var source_animation := source_player.get_animation(source_animation_name)
		if source_animation == null:
			continue
		var animation := source_animation.duplicate(true) as Animation
		if animation == null:
			continue
		animation.loop_mode = Animation.LOOP_LINEAR
		if _character_animations.is_empty():
			_character_animation_root = source_player.root_node
		elif _character_animation_root != source_player.root_node:
			push_error("Idle and run animations use different animation roots.")
		_character_animations[animation_name] = animation
		break
	if not _character_animations.has(animation_name):
		push_error("No usable animation clip found in: " + path)
	source_root.free()


func _find_animation_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for child: Node in node.get_children():
		var animation_player := _find_animation_player(child)
		if animation_player != null:
			return animation_player
	return null


func _create_player_character() -> void:
	var player: CharacterBody2D = _main.get("player")
	if player == null:
		return
	var skin: Texture2D = _character_skins.get("survivor_male")
	if player.get("is_zombie") == true:
		skin = _character_skins.get("zombie_a")
	_player_character = _create_character_actor(skin, true)
	_update_player_character()


func _create_character_actor(skin: Texture2D, is_player: bool = false) -> Dictionary:
	var marker := Node3D.new()
	marker.name = "Character3D"
	marker.scale = Vector3.ONE * 0.5
	_world_root.add_child(marker)
	if _character_model_scene == null:
		_add_character_placeholder(marker, is_player)
		return {"marker": marker, "character": true}
	var model := _character_model_scene.instantiate() as Node3D
	if model == null:
		push_error("The 3D character scene root is not a Node3D.")
		_add_character_placeholder(marker, is_player)
		return {"marker": marker, "character": true}
	marker.add_child(model)
	var animation_player := _find_animation_player(model)
	if animation_player == null:
		animation_player = AnimationPlayer.new()
		animation_player.root_node = _character_animation_root \
				if not _character_animation_root.is_empty() else NodePath("..")
		model.add_child(animation_player)
	var animation_library: AnimationLibrary
	if animation_player.has_animation_library(&""):
		animation_library = animation_player.get_animation_library(&"")
	else:
		animation_library = AnimationLibrary.new()
		var error := animation_player.add_animation_library(&"", animation_library)
		if error != OK:
			push_error("Could not add the 3D character animation library.")
	for animation_name: String in _character_animations:
		if animation_library.has_animation(animation_name):
			animation_library.remove_animation(animation_name)
		var error := animation_library.add_animation(animation_name,
			_character_animations[animation_name])
		if error != OK:
			push_error("Could not attach the 3D character animation: " + animation_name)
	if skin != null:
		_apply_character_skin(model, skin)
	var actor := {
		"marker": marker,
		"model": model,
		"animation_player": animation_player,
		"skin": skin,
		"is_player": is_player,
		"character": true,
	}
	if is_player:
		_hide_character_head(actor)
	return actor


func _add_character_placeholder(marker: Node3D, is_player: bool) -> void:
	var mesh_instance := MeshInstance3D.new()
	var capsule := CapsuleMesh.new()
	capsule.radius = 0.32 if is_player else 0.28
	capsule.height = 1.7
	mesh_instance.mesh = capsule
	mesh_instance.position.y = 0.85
	mesh_instance.material_override = _material(
		Color(0.35, 0.58, 0.75) if not is_player else Color(0.68, 0.48, 0.34))
	marker.add_child(mesh_instance)


func _apply_character_skin(model: Node3D, skin: Texture2D) -> void:
	if skin == null:
		push_error("3D character skin resource is unavailable.")
		return
	var material: StandardMaterial3D = _character_skin_materials.get(skin)
	if material == null:
		material = StandardMaterial3D.new()
		material.albedo_texture = skin
		material.roughness = 0.82
		_character_skin_materials[skin] = material
	for node: Node in model.find_children("*", "MeshInstance3D", true, false):
		var mesh_instance := node as MeshInstance3D
		mesh_instance.material_override = material


func _set_character_skin(actor: Dictionary, skin: Texture2D) -> void:
	if skin == null or actor.get("skin") == skin:
		return
	var model: Node3D = actor.get("model")
	if model == null:
		return
	_apply_character_skin(model, skin)
	actor["skin"] = skin


func _hide_character_head(actor: Dictionary) -> void:
	var model: Node3D = actor.get("model")
	if model == null:
		return
	for node: Node in model.find_children("*", "Skeleton3D", true, false):
		var skeleton := node as Skeleton3D
		var head_bone := skeleton.find_bone("Head")
		if head_bone >= 0:
			skeleton.set_bone_pose_scale(head_bone, Vector3.ZERO)
			return
	push_warning("The 3D character skeleton has no Head bone; first-person body may obstruct the view.")


func _update_character_actor(actor: Dictionary, source: Node2D) -> void:
	var marker: Node3D = actor.get("marker")
	if marker == null:
		return
	var body := source as CharacterBody2D
	if body == null:
		return
	marker.position = Vector3(source.global_position.x * WORLD_SCALE, 0.0,
		source.global_position.y * WORLD_SCALE)
	marker.visible = source.visible
	var stack: Object = source.get("stack")
	var facing := float(stack.get("stack_rotation")) if stack != null else body.velocity.angle()
	marker.rotation.y = -facing - PI / 2.0 + CHARACTER_FACING_OFFSET
	var animation_player: AnimationPlayer = actor.get("animation_player")
	if animation_player == null:
		return
	var animation_name := "run" if body.velocity.length() > 5.0 else "idle"
	if animation_player.has_animation(animation_name) \
			and (animation_player.current_animation != animation_name \
			or not animation_player.is_playing()):
		animation_player.play(animation_name, 0.15)


func _update_player_character() -> void:
	var player: CharacterBody2D = _main.get("player")
	if player == null or _player_character.is_empty():
		return
	var skin: Texture2D = _character_skins.get(
		"zombie_a" if player.get("is_zombie") == true else "survivor_male")
	_set_character_skin(_player_character, skin)
	_update_character_actor(_player_character, player)


func _build_world() -> void:
	var data: Dictionary = _main.call("first_person_world_data")
	var ground := _material(Color(0.24, 0.27, 0.29))
	var asphalt := _material(Color(0.105, 0.12, 0.14))
	var grass := _material(Color(0.12, 0.23, 0.15))
	var lane_paint := _material(Color(0.83, 0.71, 0.36))
	var wall_material := _material(Color(0.31, 0.34, 0.37))
	var bounds: Rect2 = data.map_rect

	var world_floor := Rect2(-600.0, -1800.0, 9200.0, 4200.0)
	_add_rect(world_floor, -0.12, 0.24, ground)
	for park: Rect2 in data.parks:
		_add_rect(park, -0.015, 0.11, grass)
	for road_x: float in data.vertical_roads:
		_add_rect(Rect2(road_x - data.road_half, bounds.position.y,
			data.road_half * 2.0, bounds.size.y), -0.005, 0.12, asphalt)
		_add_vertical_lane(road_x, bounds, lane_paint)
	for road_y: float in data.horizontal_roads:
		_add_rect(Rect2(bounds.position.x, road_y - data.road_half,
			bounds.size.x, data.road_half * 2.0), -0.003, 0.12, asphalt)
		_add_horizontal_lane(road_y, bounds, lane_paint)

	_add_city_walls(bounds, wall_material)
	_add_buildings(data.buildings)
	_add_cars(data.cars)
	_add_trees(data.trees)
	_add_streetlights(data.vertical_roads, data.horizontal_roads)
	_add_alley(data.alley, wall_material)
	_add_interiors(data.interiors, wall_material)


func _add_rect(rect: Rect2, height: float, thickness: float,
		material: StandardMaterial3D) -> void:
	var size := Vector3(rect.size.x * WORLD_SCALE, thickness, rect.size.y * WORLD_SCALE)
	var center := Vector3((rect.position.x + rect.size.x * 0.5) * WORLD_SCALE,
		height - thickness * 0.5, (rect.position.y + rect.size.y * 0.5) * WORLD_SCALE)
	_add_box(size, center, material)


func _add_vertical_lane(x: float, bounds: Rect2, material: StandardMaterial3D) -> void:
	var z := bounds.position.y + 24.0
	while z < bounds.end.y:
		_add_box(Vector3(0.045, 0.012, 0.72),
			Vector3(x * WORLD_SCALE, 0.002, z * WORLD_SCALE), material)
		z += 88.0


func _add_horizontal_lane(y: float, bounds: Rect2, material: StandardMaterial3D) -> void:
	var x := bounds.position.x + 24.0
	while x < bounds.end.x:
		_add_box(Vector3(0.72, 0.012, 0.045),
			Vector3(x * WORLD_SCALE, 0.002, y * WORLD_SCALE), material)
		x += 88.0


func _add_city_walls(bounds: Rect2, material: StandardMaterial3D) -> void:
	var thickness := 48.0 * WORLD_SCALE
	var height := 2.8
	var width := bounds.size.x * WORLD_SCALE
	var depth := bounds.size.y * WORLD_SCALE
	_add_box(Vector3(width + thickness * 2.0, height, thickness),
		Vector3(bounds.get_center().x * WORLD_SCALE, height * 0.5,
			(bounds.position.y - 24.0) * WORLD_SCALE), material)
	_add_box(Vector3(width + thickness * 2.0, height, thickness),
		Vector3(bounds.get_center().x * WORLD_SCALE, height * 0.5,
			(bounds.end.y + 24.0) * WORLD_SCALE), material)
	_add_box(Vector3(thickness, height, depth),
		Vector3((bounds.position.x - 24.0) * WORLD_SCALE, height * 0.5,
			bounds.get_center().y * WORLD_SCALE), material)
	_add_box(Vector3(thickness, height, depth),
		Vector3((bounds.end.x + 24.0) * WORLD_SCALE, height * 0.5,
			bounds.get_center().y * WORLD_SCALE), material)


func _add_buildings(buildings: Array) -> void:
	var window_material := _material(Color(0.64, 0.72, 0.72), 0.35, Color(0.18, 0.22, 0.2))
	for i in range(buildings.size()):
		var building: Dictionary = buildings[i]
		var center: Vector2 = building.center
		var size: Vector2 = building.size
		var height: float = building.height_px * WORLD_SCALE
		var building_root := Node3D.new()
		building_root.position = Vector3(center.x * WORLD_SCALE, 0.0, center.y * WORLD_SCALE)
		_world_root.add_child(building_root)
		var body := MeshInstance3D.new()
		var box := BoxMesh.new()
		box.size = Vector3(size.x * WORLD_SCALE, height, size.y * WORLD_SCALE)
		body.mesh = box
		body.material_override = _material(BUILDING_COLORS[i % BUILDING_COLORS.size()])
		body.position.y = height * 0.5
		building_root.add_child(body)
		_building_nodes.append({"node": building_root, "index": i})

		var floors := maxi(1, int(height / 1.2))
		for floor_index in range(floors):
			var window_y := 0.55 + floor_index * 1.05
			if window_y > height - 0.3:
				break
			for column in range(2):
				var window_x := (float(column) - 0.5) * size.x * WORLD_SCALE * 0.42
				_add_box(Vector3(0.18, 0.22, 0.035),
					Vector3(window_x, window_y, -size.y * WORLD_SCALE * 0.5 - 0.02),
					window_material, building_root)


func _add_cars(cars: Array) -> void:
	var wheel_material := _material(Color(0.045, 0.05, 0.055))
	for car in cars:
		var position_2d: Vector2 = car[0]
		var rotation_2d: float = car[1]
		var color_index: int = car[2]
		var vehicle := Node3D.new()
		vehicle.position = Vector3(position_2d.x * WORLD_SCALE, 0.0, position_2d.y * WORLD_SCALE)
		vehicle.rotation.y = -rotation_2d
		_world_root.add_child(vehicle)
		_add_box(Vector3(1.42, 0.42, 0.78), Vector3(0.0, 0.36, 0.0),
			_material(CAR_COLORS[color_index % CAR_COLORS.size()]), vehicle)
		_add_box(Vector3(0.78, 0.34, 0.66), Vector3(-0.04, 0.72, 0.0),
			_material(Color(0.17, 0.22, 0.25)), vehicle)
		for x in [-0.48, 0.48]:
			for z in [-0.39, 0.39]:
				_add_box(Vector3(0.25, 0.22, 0.12), Vector3(x, 0.2, z), wheel_material, vehicle)


func _add_trees(trees: Array) -> void:
	for position_2d: Vector2 in trees:
		var tree := Node3D.new()
		tree.position = Vector3(position_2d.x * WORLD_SCALE, 0.0, position_2d.y * WORLD_SCALE)
		_world_root.add_child(tree)
		var trunk := MeshInstance3D.new()
		var trunk_mesh := CylinderMesh.new()
		trunk_mesh.top_radius = 0.09
		trunk_mesh.bottom_radius = 0.14
		trunk_mesh.height = 1.2
		trunk.mesh = trunk_mesh
		trunk.material_override = _material(Color(0.28, 0.19, 0.12))
		trunk.position.y = 0.6
		tree.add_child(trunk)
		var crown := MeshInstance3D.new()
		var crown_mesh := SphereMesh.new()
		crown_mesh.radius = 0.82
		crown_mesh.height = 1.55
		crown.mesh = crown_mesh
		crown.material_override = _material(Color(0.13, 0.28, 0.16))
		crown.position.y = 1.65
		tree.add_child(crown)


func _add_streetlights(vertical_roads: Array, horizontal_roads: Array) -> void:
	var pole_material := _material(Color(0.22, 0.24, 0.25))
	var lamp_material := _material(Color(0.95, 0.78, 0.42), 0.35, Color(0.65, 0.4, 0.12))
	for road_x: float in vertical_roads:
		for road_y: float in horizontal_roads:
			for offset: Vector2 in [
				Vector2(-70.0, -70.0), Vector2(70.0, -70.0),
				Vector2(-70.0, 70.0), Vector2(70.0, 70.0),
			]:
				var point := Vector2(road_x, road_y) + offset
				var pole := Node3D.new()
				pole.position = Vector3(point.x * WORLD_SCALE, 0.0, point.y * WORLD_SCALE)
				_world_root.add_child(pole)
				var stem := MeshInstance3D.new()
				var stem_mesh := CylinderMesh.new()
				stem_mesh.top_radius = 0.025
				stem_mesh.bottom_radius = 0.045
				stem_mesh.height = 2.5
				stem.mesh = stem_mesh
				stem.material_override = pole_material
				stem.position.y = 1.25
				pole.add_child(stem)
				_add_box(Vector3(0.22, 0.08, 0.14), Vector3(0.0, 2.5, 0.0),
					lamp_material, pole)


func _add_alley(alley: Dictionary, wall_material: StandardMaterial3D) -> void:
	var floor: Rect2 = alley.floor
	_add_rect(floor, -0.01, 0.12, _material(Color(0.28, 0.29, 0.3)))
	_add_rect(Rect2(floor.get_center().x - 72.0, floor.position.y, 144.0, floor.size.y),
		0.0, 0.1, _material(Color(0.11, 0.13, 0.15)))

	var thickness := 48.0 * WORLD_SCALE
	var wall_height := 2.8
	var wall_top := floor.position.y - 24.0
	var door_centers: Array[float] = []
	for door: Dictionary in alley.doors:
		door_centers.append(door.x)
	var segment_start := floor.position.x - 48.0
	for door_x in door_centers:
		var segment_end: float = door_x - 34.0
		_add_alley_wall_segment(segment_start, segment_end, wall_top, thickness, wall_height, wall_material)
		segment_start = door_x + 34.0
	_add_alley_wall_segment(segment_start, floor.end.x + 48.0, wall_top,
		thickness, wall_height, wall_material)

	_add_box(Vector3(floor.size.x * WORLD_SCALE + thickness * 2.0, wall_height, thickness),
		Vector3(floor.get_center().x * WORLD_SCALE, wall_height * 0.5,
			(floor.end.y + 24.0) * WORLD_SCALE), wall_material)
	_add_box(Vector3(thickness, wall_height, floor.size.y * WORLD_SCALE),
		Vector3((floor.position.x - 24.0) * WORLD_SCALE, wall_height * 0.5,
			floor.get_center().y * WORLD_SCALE), wall_material)
	_add_box(Vector3(thickness, wall_height, floor.size.y * WORLD_SCALE),
		Vector3((floor.end.x + 24.0) * WORLD_SCALE, wall_height * 0.5,
			floor.get_center().y * WORLD_SCALE), wall_material)

	for door: Dictionary in alley.doors:
		var door_color := _material(Color(0.28, 0.2, 0.16) if door.diff == 0
			else Color(0.34, 0.23, 0.17) if door.diff == 1 else Color(0.2, 0.19, 0.18))
		_add_box(Vector3(0.95, 2.15, 0.12),
			Vector3(door.x * WORLD_SCALE, 1.08, (floor.position.y + 8.0) * WORLD_SCALE),
			door_color)
		_add_box(Vector3(0.18, 0.18, 0.035),
			Vector3((door.x + 0.3 / WORLD_SCALE) * WORLD_SCALE, 1.0,
				(floor.position.y + 8.0) * WORLD_SCALE - 0.08),
			_material(Color(0.78, 0.66, 0.4)))
		var sign := Label3D.new()
		sign.text = door.title.replace(" - ", "\n") + "\n" + door.flavor
		sign.font_size = 30
		sign.pixel_size = 0.004
		sign.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		sign.modulate = Color(1.0, 0.93, 0.75)
		sign.outline_size = 8
		sign.position = Vector3(door.x * WORLD_SCALE, 3.0,
			(floor.position.y - 28.0) * WORLD_SCALE)
		_world_root.add_child(sign)

	for prop in alley.props:
		var prop_position: Vector2 = prop[1]
		var prop_mesh := BoxMesh.new()
		prop_mesh.size = Vector3(0.9, 0.72, 0.65)
		var prop_node := MeshInstance3D.new()
		prop_node.mesh = prop_mesh
		prop_node.material_override = _material(Color(0.25, 0.28, 0.29))
		prop_node.position = Vector3(prop_position.x * WORLD_SCALE, 0.36,
			prop_position.y * WORLD_SCALE)
		_world_root.add_child(prop_node)


func _add_alley_wall_segment(start_x: float, end_x: float, y: float, thickness: float,
		height: float, material: StandardMaterial3D) -> void:
	if end_x <= start_x:
		return
	_add_box(Vector3((end_x - start_x) * WORLD_SCALE, height, thickness),
		Vector3((start_x + end_x) * 0.5 * WORLD_SCALE, height * 0.5, y * WORLD_SCALE), material)


func _add_interiors(rooms: Array, wall_material: StandardMaterial3D) -> void:
	var floor_colors := [
		Color(0.36, 0.31, 0.24), Color(0.33, 0.35, 0.32), Color(0.34, 0.31, 0.29),
	]
	for room: Dictionary in rooms:
		var rect: Rect2 = room.rect
		var entry: Vector2 = room.entry
		var thickness := 48.0 * WORLD_SCALE
		var wall_height := 2.8
		_add_rect(rect, -0.01, 0.12, _material(floor_colors[room.style % floor_colors.size()]))
		_add_box(Vector3(rect.size.x * WORLD_SCALE + thickness * 2.0, wall_height, thickness),
			Vector3(rect.get_center().x * WORLD_SCALE, wall_height * 0.5,
				(rect.position.y - 24.0) * WORLD_SCALE), wall_material)
		_add_box(Vector3(rect.size.x * WORLD_SCALE + thickness * 2.0, wall_height, thickness),
			Vector3(rect.get_center().x * WORLD_SCALE, wall_height * 0.5,
				(rect.end.y + 24.0) * WORLD_SCALE), wall_material)
		_add_box(Vector3(thickness, wall_height, rect.size.y * WORLD_SCALE),
			Vector3((rect.end.x + 24.0) * WORLD_SCALE, wall_height * 0.5,
				rect.get_center().y * WORLD_SCALE), wall_material)
		var wall_x := (rect.position.x - 24.0) * WORLD_SCALE
		_add_interior_wall_segment(rect.position.y, entry.y - 48.0, wall_x,
			thickness, wall_height, wall_material)
		_add_interior_wall_segment(entry.y + 48.0, rect.end.y, wall_x,
			thickness, wall_height, wall_material)
		_add_box(Vector3(0.12, 2.0, 0.7),
			Vector3((rect.position.x - 5.0) * WORLD_SCALE, 1.0, entry.y * WORLD_SCALE),
			_material(Color(0.035, 0.025, 0.022)))
		for furniture: Dictionary in room.furniture:
			_add_interior_furniture(furniture)


func _add_interior_wall_segment(start_y: float, end_y: float, x: float,
		thickness: float, height: float, material: StandardMaterial3D) -> void:
	if end_y <= start_y:
		return
	_add_box(Vector3(thickness, height, (end_y - start_y) * WORLD_SCALE),
		Vector3(x, height * 0.5, (start_y + end_y) * 0.5 * WORLD_SCALE), material)


func _add_interior_furniture(furniture: Dictionary) -> void:
	var point: Vector2 = furniture.position
	var model: StringName = furniture.model
	var size := Vector3(0.9, 0.7, 0.75)
	var color := Color(0.36, 0.25, 0.16)
	match model:
		&"bed", &"hospital_bed":
			size = Vector3(1.45, 0.48, 0.78)
			color = Color(0.67, 0.68, 0.63) if model == &"hospital_bed" else Color(0.39, 0.31, 0.26)
		&"shelf":
			size = Vector3(0.82, 1.25, 0.45)
			color = Color(0.28, 0.2, 0.14)
		&"table":
			size = Vector3(1.0, 0.78, 0.86)
			color = Color(0.4, 0.29, 0.19)
	var furniture_root := Node3D.new()
	furniture_root.position = Vector3(point.x * WORLD_SCALE, 0.0, point.y * WORLD_SCALE)
	furniture_root.rotation.y = -float(furniture.rotation)
	_world_root.add_child(furniture_root)
	_add_box(size, Vector3(0.0, size.y * 0.5, 0.0), _material(color), furniture_root)
	if model == &"shelf":
		for shelf_y in [0.35, 0.72, 1.08]:
			_add_box(Vector3(size.x * 0.88, 0.04, size.z * 0.9),
				Vector3(0.0, shelf_y, 0.0), _material(Color(0.49, 0.36, 0.22)),
				furniture_root)


func _add_box(size: Vector3, center: Vector3, material: StandardMaterial3D,
		parent: Node3D = null) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	instance.mesh = box
	instance.material_override = material
	instance.position = center
	(parent if parent != null else _world_root).add_child(instance)
	return instance


func _material(color: Color, roughness: float = 0.9,
		emission: Color = Color.BLACK) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = roughness
	if emission != Color.BLACK:
		material.emission_enabled = true
		material.emission = emission
	return material


func _input(event: InputEvent) -> void:
	if event.is_action_pressed(&"FirstPersonToggle"):
		if event is InputEventKey and event.echo:
			return
		_set_active(not active)
		get_viewport().set_input_as_handled()
		return
	if not active:
		return

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var motion := event as InputEventMouseMotion
		_yaw -= motion.relative.x * LOOK_SENSITIVITY
		_pitch = clampf(_pitch - motion.relative.y * LOOK_SENSITIVITY, -1.35, 0.28)
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not event.echo \
			and event.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE \
				if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED \
				else Input.MOUSE_MODE_CAPTURED
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.pressed \
			and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		get_viewport().set_input_as_handled()


func _set_active(enabled: bool) -> void:
	active = enabled
	_layer.visible = active
	if active:
		if not _character_assets_loaded:
			_load_character_assets()
			_character_assets_loaded = true
		if _player_character.is_empty():
			_create_player_character()
		_swoop_progress = 0.0
		_entity_refresh = 0.0
		_refresh_entities()
		_camera_back_distance = 3.0
		_update_vision_range()
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func movement_direction() -> Vector2:
	var input := Input.get_vector(&"Left", &"Right", &"Up", &"Down")
	var forward := Vector2(-sin(_yaw), -cos(_yaw))
	var right := Vector2(cos(_yaw), -sin(_yaw))
	return (right * input.x - forward * input.y).normalized()


func _process(delta: float) -> void:
	if not active:
		return
	_swoop_progress = minf(_swoop_progress + delta / 1.15, 1.0)
	_update_camera()
	_update_player_character()
	_update_vision_range()
	_entity_refresh -= delta
	if _entity_refresh <= 0.0:
		_entity_refresh = 0.12
		_refresh_entities()
		_update_building_visibility()


func _update_vision_range() -> void:
	var vision_range: Vector2 = _main.call("first_person_vision_range")
	var limited := vision_range.y > 0.0
	_environment.fog_enabled = limited
	if not limited:
		_environment.background_color = ENVIRONMENT_BACKGROUND
		_camera.far = MAX_VIEW_DISTANCE
		return

	var fog_start := vision_range.x * WORLD_SCALE + _camera_back_distance
	var fog_end := vision_range.y * WORLD_SCALE + _camera_back_distance
	_environment.background_color = Color.BLACK
	_environment.fog_mode = Environment.FOG_MODE_DEPTH
	_environment.fog_light_color = Color.BLACK
	_environment.fog_light_energy = 1.0
	_environment.fog_sun_scatter = 0.0
	_environment.fog_depth_begin = fog_start
	_environment.fog_depth_end = fog_end
	_environment.fog_depth_curve = 1.0
	_environment.fog_sky_affect = 1.0
	# Fog provides the fade; clipping guarantees distant geometry cannot show through.
	_camera.far = fog_end + 0.1


func _update_camera() -> void:
	var player: CharacterBody2D = _main.get("player")
	var player_position: Vector2 = player.global_position
	var target := Vector3(player_position.x * WORLD_SCALE, 0.0, player_position.y * WORLD_SCALE)
	var forward := Vector3(-sin(_yaw), 0.0, -cos(_yaw))
	var blend := smoothstep(0.0, 1.0, _swoop_progress)
	var height := lerpf(5.5, PLAYER_EYE_HEIGHT, blend)
	var distance_back := lerpf(3.0, 0.0, blend)
	_camera_back_distance = distance_back
	_camera.position = target + Vector3.UP * height - forward * distance_back
	_camera.rotation = Vector3(lerpf(-0.78, _pitch, blend), _yaw, 0.0)


func _refresh_entities() -> void:
	var seen: Dictionary = {}
	for group: StringName in [&"zombies", &"survivors", &"herbs", &"crates"]:
		for candidate in _main.get_tree().get_nodes_in_group(group):
			if not candidate is Node2D or candidate == _main.get("player"):
				continue
			var source := candidate as Node2D
			var id: int = source.get_instance_id()
			seen[id] = true
			if not _entity_nodes.has(id):
				var actor: Dictionary = _create_entity_marker(group, source)
				actor["source"] = source
				_entity_nodes[id] = actor
			var entity: Dictionary = _entity_nodes[id]
			if entity.get("character", false):
				_update_character_actor(entity, source)
			else:
				var marker: Node3D = entity.marker
				marker.position = Vector3(source.global_position.x * WORLD_SCALE, 0.0,
					source.global_position.y * WORLD_SCALE)
				marker.visible = source.visible

	for id in _entity_nodes.keys():
		if seen.has(id):
			continue
		var marker: Node3D = _entity_nodes[id].marker
		if is_instance_valid(marker):
			marker.queue_free()
		_entity_nodes.erase(id)


func _create_entity_marker(group: StringName, source: Node2D) -> Dictionary:
	var skin_name: String
	if group == &"zombies":
		skin_name = "zombie_a" if source.get_instance_id() % 2 == 0 else "zombie_c"
		return _create_character_actor(_character_skins.get(skin_name))
	if group == &"survivors":
		skin_name = "survivor_male" if source.get_instance_id() % 2 == 0 \
				else "survivor_female"
		return _create_character_actor(_character_skins.get(skin_name))
	var marker := Node3D.new()
	_world_root.add_child(marker)
	var mesh_instance := MeshInstance3D.new()
	if group == &"herbs":
		var herb := CylinderMesh.new()
		herb.top_radius = 0.09
		herb.bottom_radius = 0.12
		herb.height = 0.28
		mesh_instance.mesh = herb
		mesh_instance.position.y = 0.15
		mesh_instance.material_override = _material(Color(0.35, 0.82, 0.36), 0.6,
			Color(0.08, 0.18, 0.04))
	else:
		var crate := BoxMesh.new()
		crate.size = Vector3(0.55, 0.48, 0.55)
		mesh_instance.mesh = crate
		mesh_instance.position.y = 0.24
		mesh_instance.material_override = _material(Color(0.42, 0.28, 0.16))
	marker.add_child(mesh_instance)
	return {"marker": marker}


func _update_building_visibility() -> void:
	var buildings: Array = _main.get("buildings")
	for item in _building_nodes:
		var source: Dictionary = buildings[item.index]
		var building: Node3D = item.node
		building.visible = source.get("alive", true)
