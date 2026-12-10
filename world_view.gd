extends Node
## The 3D renderer. The simulation stays 2D; everything you see is 3D.
##
## * Solid things (characters, buildings, props) are SpriteStack nodes, which
##   own their 3D models. This node owns the rest of the 3D scene: camera,
##   light, sky, ground planes and ground decals.
## * Two camera modes. Top-down (default) looks straight down and is slaved to
##   the player's Camera2D, so it frames exactly what the 2D camera frames.
##   First person (FirstPersonToggle, M) drops down to the player's eyes,
##   then tilts up to look out over the map.
## * What is still drawn in 2D (fog of war, indoor darkness, labels, rings,
##   particle bursts, glows) is a flat overlay on top of the 3D picture. It
##   lines up because of the camera slaving, and fades out in first person,
##   where distance fog and Label3D twins take over.
##
## 2D (x, y) px maps to 3D (x, 0, y) * WORLD_SCALE metres.

const WORLD_SCALE := StackMesher.WORLD_SCALE
## Narrow, so the camera sits high and buildings only lean a little.
const TOP_DOWN_FOV := 14.0
const FIRST_PERSON_FOV := 82.0
const EYE_HEIGHT := 1.2
const HEAD_HEIGHT := 1.3
## Seconds to drop from top-down to eye level, then to tilt up to look ahead.
const DESCEND_TIME := 0.55
const TILT_TIME := 0.225
const SWOOP_TIME := DESCEND_TIME + TILT_TIME
## Share of the swoop spent dropping to eye level; the rest is the tilt up.
const DESCEND_SHARE := DESCEND_TIME / SWOOP_TIME
const LOOK_SENSITIVITY := 0.0025
const SKY_COLOR := Color(0.035, 0.055, 0.075)
const FAR := 400.0
## A building covering the player fades to this much transparency.
const BUILDING_FADE := 0.8
## The fog-of-war volume reaches this high (covers every building).
const FOG_VOLUME_HEIGHT := 24.0
## Extinction density of fully fogged air; opaque after a couple of metres.
const FOG_STRENGTH := 3.0

## Stacking order of flat things on the ground (each is LAYER_STEP higher).
enum Layer { BASE, PARK, ROAD, TINT, STAIN, PUDDLE, FOOTPRINT, MARKING }
const LAYER_STEP := 0.01

const DECAL_SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, shadows_disabled;
uniform sampler2D tex : source_color, filter_nearest, repeat_disable;
uniform float glow = 0.0;
instance uniform vec4 modulate : source_color = vec4(1.0);

void fragment() {
	vec4 c = texture(tex, UV) * modulate;
	ALBEDO = c.rgb;
	EMISSION = c.rgb * glow;
	ALPHA = c.a;
	ROUGHNESS = 1.0;
}
"""

## Black volumetric fog whose density comes from the 2D fog-of-war texture,
## sampled by world position. Where the map is explored the air is clear.
const FOG_VOLUME_SHADER := """
shader_type fog;
uniform sampler2D fog_tex : filter_linear, repeat_disable;
uniform vec2 map_origin;
uniform vec2 map_size;
uniform float strength = 0.0;

void fog() {
	vec2 uv = (WORLD_POSITION.xz - map_origin) / map_size;
	DENSITY = texture(fog_tex, uv).a * strength;
	ALBEDO = vec3(0.0);
}
"""

## True while the first-person camera is selected.
var first_person: bool = false

var _main: Node2D
var _root: Node3D
var _camera: Camera3D
var _environment: Environment
var _sun: DirectionalLight3D
var _hands: Node3D
var _hand_pivots: Array[Node3D] = []
var _hand_sides: Array[float] = []
var _sleeve_material: StandardMaterial3D
var _skin_material: StandardMaterial3D
var _hands_zombie := false
var _hand_run_phase := 0.0
var _hand_run_blend := 0.0
var _fp_hud: CanvasLayer
var _location_label: Label
var _location_tween: Tween
var _yaw: float = 0.0
var _pitch: float = 0.0
var _blend: float = 0.0  # 0 = top-down, 1 = first person
var _gloom: bool = false
var _ground_materials: Dictionary = {}
var _decal_materials: Dictionary = {}
var _decal_shader: Shader
var _labels: Array[Dictionary] = []  # {label: Label, twin: Label3D, height: float}
var _last_view := Rect2(0.0, 0.0, 1152.0, 648.0)
var _fog_volume: FogVolume
var _fog_material: ShaderMaterial


func setup(game: Node2D) -> void:
	_main = game
	process_mode = Node.PROCESS_MODE_ALWAYS
	_root = Node3D.new()
	_root.name = "World3D"
	add_child(_root)

	_environment = Environment.new()
	_environment.background_mode = Environment.BG_COLOR
	_environment.background_color = SKY_COLOR
	_environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_environment.fog_mode = Environment.FOG_MODE_DEPTH
	_environment.fog_light_color = Color.BLACK
	_environment.fog_light_energy = 1.0
	_environment.fog_sun_scatter = 0.0
	_environment.fog_depth_curve = 1.0
	_environment.fog_sky_affect = 1.0
	# No global volumetric fog: only the fog-of-war FogVolume contributes.
	_environment.volumetric_fog_density = 0.0
	_environment.volumetric_fog_length = 80.0
	var world_environment := WorldEnvironment.new()
	world_environment.environment = _environment
	_root.add_child(world_environment)

	_sun = DirectionalLight3D.new()
	_sun.rotation_degrees = Vector3(-66.0, -32.0, 0.0)
	_sun.shadow_opacity = 0.65
	_sun.light_color = Color(1.0, 0.9, 0.78)
	_sun.shadow_enabled = true
	_sun.directional_shadow_max_distance = 140.0
	_root.add_child(_sun)
	_apply_light()

	_camera = Camera3D.new()
	_camera.near = 0.05
	_camera.far = FAR
	_camera.fov = TOP_DOWN_FOV
	_root.add_child(_camera)
	_camera.make_current()
	_add_player_hands()
	_add_first_person_hud()

	# Everything beyond the map edge.
	var outside := MeshInstance3D.new()
	var plane := PlaneMesh.new()
	plane.size = Vector2(600.0, 600.0)
	outside.mesh = plane
	var dark := StandardMaterial3D.new()
	dark.albedo_color = Color(0.07, 0.06, 0.09)
	dark.roughness = 1.0
	outside.material_override = dark
	outside.position = Vector3(40.0, -0.03, 0.0)
	_root.add_child(outside)


# --- Ground helpers (all take 2D map coordinates) ------------------------------


## A flat, lit rectangle on the ground. With a texture it tiles every
## texture-size * `texel` px (the old 2D sprites used texel 4).
func ground(rect: Rect2, texture: Texture2D, layer: Layer, texel: float = 4.0,
		color: Color = Color.WHITE) -> MeshInstance3D:
	var key := [texture.get_instance_id() if texture else 0, color]
	if not _ground_materials.has(key):
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 1.0
		if texture:
			material.albedo_texture = texture
			material.texture_filter = BaseMaterial3D.TEXTURE_FILTER_NEAREST_WITH_MIPMAPS
		if color.a < 1.0:
			material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		_ground_materials[key] = material
	var repeat := Vector2.ONE
	if texture:
		repeat = rect.size / (texture.get_size() * texel)
	var instance := _quad(rect.size, repeat)
	instance.material_override = _ground_materials[key]
	instance.position = _at(rect.get_center(), layer * LAYER_STEP)
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_root.add_child(instance)
	return instance


## A textured, alpha-blended quad lying on the ground, centred on `pos`.
## The caller owns the returned node: fade it with set_decal_color(), grow it
## with `scale`, free it when done. `glow` makes it emissive.
func decal(pos: Vector2, size: Vector2, angle: float, texture: Texture2D,
		layer: Layer, color: Color = Color.WHITE, glow: float = 0.0) -> MeshInstance3D:
	var key := [texture.get_instance_id(), glow]
	if not _decal_materials.has(key):
		if _decal_shader == null:
			_decal_shader = Shader.new()
			_decal_shader.code = DECAL_SHADER
		var material := ShaderMaterial.new()
		material.shader = _decal_shader
		material.set_shader_parameter(&"tex", texture)
		material.set_shader_parameter(&"glow", glow)
		_decal_materials[key] = material
	var instance := _quad(size, Vector2.ONE)
	instance.material_override = _decal_materials[key]
	instance.position = _at(pos, layer * LAYER_STEP)
	instance.rotation.y = -angle
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.set_instance_shader_parameter(&"modulate", color)
	_root.add_child(instance)
	return instance


func set_decal_color(instance: MeshInstance3D, color: Color) -> void:
	instance.set_instance_shader_parameter(&"modulate", color)


## A plain coloured box standing on the ground (door openings and the like).
## `rect` is its 2D footprint; `height` and `base` are in metres.
func box(rect: Rect2, height: float, color: Color, base: float = 0.0) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(rect.size.x * WORLD_SCALE, height, rect.size.y * WORLD_SCALE)
	instance.mesh = mesh
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.roughness = 1.0
	instance.material_override = material
	instance.position = _at(rect.get_center(), base + height * 0.5)
	_root.add_child(instance)
	return instance


## Gives a world-space 2D Label a billboard twin for first person, floating
## `height` metres above the label's spot on the map. The twin follows the
## label's text and visibility and is freed with it.
func mirror_label(label: Label, height: float) -> void:
	var twin := Label3D.new()
	twin.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	twin.pixel_size = 0.006
	twin.font_size = 32
	twin.outline_size = 10
	twin.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	twin.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	twin.width = 520.0
	twin.visible = false
	_root.add_child(twin)
	_labels.append({label = label, twin = twin, height = height})


func _quad(size: Vector2, uv_repeat: Vector2) -> MeshInstance3D:
	var half := size * WORLD_SCALE * 0.5
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(-half.x, 0.0, -half.y), Vector3(half.x, 0.0, -half.y),
		Vector3(half.x, 0.0, half.y), Vector3(-half.x, 0.0, half.y)])
	arrays[Mesh.ARRAY_NORMAL] = PackedVector3Array([
		Vector3.UP, Vector3.UP, Vector3.UP, Vector3.UP])
	arrays[Mesh.ARRAY_TEX_UV] = PackedVector2Array([
		Vector2.ZERO, Vector2(uv_repeat.x, 0.0), uv_repeat, Vector2(0.0, uv_repeat.y)])
	arrays[Mesh.ARRAY_INDEX] = PackedInt32Array([0, 1, 2, 0, 2, 3])
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	return instance


func _at(pos: Vector2, height: float = 0.0) -> Vector3:
	return Vector3(pos.x * WORLD_SCALE, height, pos.y * WORLD_SCALE)


## Mirrors the fog of war into 3D for first person on easy/medium: a box of
## black fog over the whole map whose density follows the live fog texture,
## so explored streets stay visible and walking pushes the fog back.
## `rect` is the fog's 2D map rect; `fog_texture` is FogOfWar's ImageTexture.
func setup_fog_of_war(rect: Rect2, fog_texture: Texture2D) -> void:
	var shader := Shader.new()
	shader.code = FOG_VOLUME_SHADER
	_fog_material = ShaderMaterial.new()
	_fog_material.shader = shader
	_fog_material.set_shader_parameter(&"fog_tex", fog_texture)
	_fog_material.set_shader_parameter(&"map_origin", rect.position * WORLD_SCALE)
	_fog_material.set_shader_parameter(&"map_size", rect.size * WORLD_SCALE)
	_fog_volume = FogVolume.new()
	_fog_volume.shape = RenderingServer.FOG_VOLUME_SHAPE_BOX
	_fog_volume.size = Vector3(
		rect.size.x * WORLD_SCALE, FOG_VOLUME_HEIGHT, rect.size.y * WORLD_SCALE)
	_fog_volume.material = _fog_material
	_fog_volume.position = _at(rect.get_center(), FOG_VOLUME_HEIGHT * 0.5)
	_root.add_child(_fog_volume)


# --- Light ----------------------------------------------------------------------


## Rain: a darker, bluer day.
func set_gloom(on: bool) -> void:
	_gloom = on
	_apply_light()


func _apply_light() -> void:
	_environment.ambient_light_color = Color(0.4, 0.46, 0.62) if _gloom else Color(0.5, 0.55, 0.66)
	_environment.ambient_light_energy = 0.6 if _gloom else 0.85
	_sun.light_energy = 0.7 if _gloom else 1.25


# --- First-person extras ----------------------------------------------------------


func _add_player_hands() -> void:
	_hands = Node3D.new()
	_hands.visible = false
	_camera.add_child(_hands)
	_sleeve_material = StandardMaterial3D.new()
	_sleeve_material.albedo_color = Color(0.22, 0.25, 0.29)
	_skin_material = StandardMaterial3D.new()
	_skin_material.albedo_color = Color(0.68, 0.48, 0.34)
	for side in [-1.0, 1.0]:
		var pivot := Node3D.new()
		pivot.position = Vector3(side * 0.38, -0.5, -0.46)
		_hands.add_child(pivot)
		_hand_pivots.append(pivot)
		_hand_sides.append(side)

		var arm := MeshInstance3D.new()
		var sleeve := BoxMesh.new()
		sleeve.size = Vector3(0.17, 0.15, 0.48)
		arm.mesh = sleeve
		arm.material_override = _sleeve_material
		arm.position = Vector3(0.0, 0.0, -0.23)
		pivot.add_child(arm)
		var hand := MeshInstance3D.new()
		var hand_mesh := BoxMesh.new()
		hand_mesh.size = Vector3(0.14, 0.1, 0.13)
		hand.mesh = hand_mesh
		hand.material_override = _skin_material
		hand.position = Vector3(0.0, 0.0, -0.49)
		pivot.add_child(hand)


func _update_player_hands(delta: float) -> void:
	var player = _main.player
	var infected: bool = player.is_zombie
	if infected != _hands_zombie:
		_hands_zombie = infected
		_sleeve_material.albedo_color = Color(0.2, 0.25, 0.2) if infected \
				else Color(0.22, 0.25, 0.29)
		_skin_material.albedo_color = Color(0.42, 0.52, 0.34) if infected \
				else Color(0.68, 0.48, 0.34)

	var moving: bool = not get_tree().paused and player.velocity.length_squared() > 25.0
	if moving:
		_hand_run_phase = fposmod(_hand_run_phase + delta * TAU * 1.2, TAU)
	_hand_run_blend = move_toward(_hand_run_blend, 1.0 if moving else 0.0, delta * 8.0)
	var rest_angle := 0.38 if infected else -0.22
	var swing_amount := 0.24 if infected else 0.5
	for index in _hand_pivots.size():
		var side_phase := PI if _hand_sides[index] < 0.0 else 0.0
		var swing := sin(_hand_run_phase + side_phase) * swing_amount * _hand_run_blend
		var target_angle := rest_angle + swing
		_hand_pivots[index].rotation.x = lerp_angle(
			_hand_pivots[index].rotation.x,
			target_angle,
			minf(delta * 10.0, 1.0)
		)
		_hand_pivots[index].position.z = -0.54 if infected else -0.46


func _add_first_person_hud() -> void:
	_fp_hud = CanvasLayer.new()
	_fp_hud.layer = 6
	_fp_hud.visible = false
	add_child(_fp_hud)
	var overlay := Control.new()
	overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_fp_hud.add_child(overlay)

	var reticle := ColorRect.new()
	reticle.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	reticle.position = Vector2(-2.0, -2.0)
	reticle.size = Vector2(4.0, 4.0)
	reticle.color = Color(0.92, 0.96, 0.88, 0.9)
	reticle.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay.add_child(reticle)

	# District announcements sit along the bottom in first person.
	_location_label = Label.new()
	_location_label.anchor_top = 1.0
	_location_label.anchor_right = 1.0
	_location_label.anchor_bottom = 1.0
	_location_label.offset_left = 12.0
	_location_label.offset_top = -72.0
	_location_label.offset_right = -12.0
	_location_label.offset_bottom = -12.0
	_location_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_location_label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	_location_label.add_theme_font_size_override("font_size", 30)
	_location_label.add_theme_color_override("font_outline_color", Color(0.02, 0.03, 0.05, 0.95))
	_location_label.add_theme_constant_override("outline_size", 6)
	_location_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_location_label.visible = false
	overlay.add_child(_location_label)


## Shows the district name at the bottom of the first-person view, then fades it.
func show_location(text: String, color: Color) -> void:
	if _location_tween:
		_location_tween.kill()
	_location_label.text = text
	_location_label.visible = true
	_location_label.modulate = Color(color, 0.0)
	_location_tween = create_tween()
	_location_tween.tween_property(_location_label, "modulate:a", 1.0, 0.15)
	_location_tween.tween_interval(1.8)
	_location_tween.tween_property(_location_label, "modulate:a", 0.0, 0.5)
	_location_tween.tween_callback(func() -> void: _location_label.visible = false)


# --- Input -----------------------------------------------------------------------


func _input(event: InputEvent) -> void:
	if event.is_action_pressed(&"FirstPersonToggle"):
		if event is InputEventKey and event.echo:
			return
		set_first_person(not first_person)
		get_viewport().set_input_as_handled()
		return
	if not first_person:
		return

	if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
		var motion := event as InputEventMouseMotion
		_yaw -= motion.relative.x * LOOK_SENSITIVITY
		_pitch = clampf(_pitch - motion.relative.y * LOOK_SENSITIVITY, -1.35, 1.0)
		get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and not event.echo \
			and event.keycode == KEY_ESCAPE:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE \
				if Input.mouse_mode == Input.MOUSE_MODE_CAPTURED \
				else Input.MOUSE_MODE_CAPTURED
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.pressed \
			and Input.mouse_mode == Input.MOUSE_MODE_VISIBLE and not get_tree().paused:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		get_viewport().set_input_as_handled()


func set_first_person(enabled: bool) -> void:
	first_person = enabled
	_fp_hud.visible = enabled
	if enabled:
		# Start out looking the way the player model faces.
		var facing: float = _main.player.stack.stack_rotation
		_yaw = atan2(-cos(facing), -sin(facing))
		_pitch = 0.0
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	else:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


## The player's walk direction on the 2D map: screen-relative from above,
## camera-relative in first person.
func movement_direction() -> Vector2:
	var input := Input.get_vector(&"Left", &"Right", &"Up", &"Down")
	if not first_person:
		return input
	var forward := Vector2(-sin(_yaw), -cos(_yaw))
	var right := Vector2(cos(_yaw), -sin(_yaw))
	return (right * input.x - forward * input.y).normalized()


# --- Per frame ----------------------------------------------------------------------


func _process(delta: float) -> void:
	_blend = move_toward(_blend, 1.0 if first_person else 0.0, delta / SWOOP_TIME)
	var blend := smoothstep(0.0, 1.0, _blend)
	_update_camera(_blend)
	_update_vision(blend)
	_update_building_fade(delta, blend)
	_update_labels(blend)
	# The 2D overlay only lines up from above.
	_main.modulate.a = 1.0 - blend
	_hands.visible = blend > 0.97
	_update_player_hands(delta)
	# The player model is never shown in first person, not even during the
	# swoop (and stays hidden on the way back up until the camera is clear).
	_main.player.stack.visible = not first_person \
			and _camera.position.y > HEAD_HEIGHT + 1.0


## Map point at the middle of the screen and the size of the visible map
## area (both in 2D px), read back from the 2D camera.
func _view_2d() -> Rect2:
	var viewport := _main.get_viewport()
	var to_world := viewport.get_canvas_transform().affine_inverse()
	var size := viewport.get_visible_rect().size
	var top_left := to_world * Vector2.ZERO
	var bottom_right := to_world * size
	var view := Rect2(top_left, bottom_right - top_left)
	# A minimized window makes the stretch scale 0, the canvas transform
	# singular and this rect infinite; that would put NaNs in the camera.
	if not view.is_finite() or view.size.y <= 0.0:
		return _last_view
	_last_view = view
	return view


func _top_down_height(view: Rect2) -> float:
	return view.size.y * WORLD_SCALE * 0.5 / tan(deg_to_rad(TOP_DOWN_FOV) * 0.5)


func _eye_position() -> Vector3:
	return _at(_main.player.global_position, EYE_HEIGHT)


func _update_camera(blend: float) -> void:
	var view := _view_2d()
	var above := _at(view.get_center(), _top_down_height(view))
	var down := Basis.from_euler(Vector3(-PI * 0.5, 0.0, 0.0))
	if blend <= 0.0:
		_camera.transform = Transform3D(down, above)
		_camera.fov = TOP_DOWN_FOV
		return
	# Two stages: first drop straight down (still looking down) to the
	# player's eye level, then tilt up to look out over the map. Going back
	# to top-down plays the same path in reverse.
	var descend := smoothstep(0.0, DESCEND_SHARE, blend)
	var tilt := smoothstep(DESCEND_SHARE, 1.0, blend)
	var level := Basis.from_euler(Vector3(_pitch, _yaw, 0.0))
	_camera.transform = Transform3D(
		Basis(down.get_rotation_quaternion().slerp(level.get_rotation_quaternion(), tilt)),
		above.lerp(_eye_position(), descend))
	_camera.fov = lerpf(TOP_DOWN_FOV, FIRST_PERSON_FOV, descend)


## From above the 2D fog overlay hides what the player cannot see. In first
## person distance fog does: it closes in around the player during the swoop.
func _update_vision(blend: float) -> void:
	var vision_range: Vector2 = _main.vision_range()
	var limited := blend > 0.0 and vision_range.y > 0.0
	# Easy/medium outdoors: explored areas stay visible, so the fog-of-war
	# volume replaces the uniform distance fog. Hard mode and interiors keep
	# the plain vision circle.
	var explored_fog: bool = _fog_material != null and _main.fog != null \
			and _main.fog.persistent \
			and not (_main.interiors != null and _main.interiors.is_inside())
	_environment.volumetric_fog_enabled = explored_fog and blend > 0.0
	if _fog_material != null:
		_fog_material.set_shader_parameter(&"strength",
				FOG_STRENGTH * blend if explored_fog else 0.0)
	_environment.fog_enabled = limited and not explored_fog
	_environment.background_color = SKY_COLOR.lerp(Color.BLACK, blend if limited else 0.0)
	_camera.far = FAR
	if not limited or explored_fog:
		return
	var back := _camera.position.distance_to(_eye_position())
	_environment.fog_density = blend
	_environment.fog_depth_begin = vision_range.x * WORLD_SCALE + back
	_environment.fog_depth_end = vision_range.y * WORLD_SCALE + back
	if blend >= 1.0:
		# Fog gives the fade; clipping guarantees nothing shows through it.
		_camera.far = _environment.fog_depth_end + 0.1


## Buildings turn see-through while their roof or walls cover the player from
## the top-down camera (it sees roofs lean outward), or the zombie player is
## walking through them.
func _update_building_fade(delta: float, blend: float) -> void:
	var view := _view_2d()
	var center := view.get_center()
	var cam_height := _top_down_height(view)
	var player_pos: Vector2 = _main.player.global_position
	# Where the player's head lands on the ground plane as seen from above.
	var seen_at := center + (player_pos - center) * cam_height / (cam_height - HEAD_HEIGHT)
	for info: Dictionary in _main.buildings:
		if not info.alive:
			continue
		var rect: Rect2 = info.rect
		var covered := false
		if blend < 1.0:
			var height: float = info.height_px * WORLD_SCALE
			var lean := cam_height / maxf(cam_height - height, 0.5)
			var roof := Rect2(center + (rect.position - center) * lean, rect.size * lean)
			covered = rect.merge(roof).has_point(seen_at) or rect.has_point(player_pos)
		var target := 1.0 if covered else 0.0
		if not is_equal_approx(info.xray, target):
			info.xray = move_toward(info.xray, target, 6.0 * delta)
			info.stack.transparency = info.xray * BUILDING_FADE


func _update_labels(blend: float) -> void:
	var show := blend > 0.5
	for i in range(_labels.size() - 1, -1, -1):
		var entry: Dictionary = _labels[i]
		var twin: Label3D = entry.twin
		if not is_instance_valid(entry.label):
			twin.queue_free()
			_labels.remove_at(i)
			continue
		var label: Label = entry.label
		twin.visible = show and label.is_visible_in_tree() and label.modulate.a > 0.05
		if not twin.visible:
			continue
		if twin.text != label.text:
			twin.text = label.text
		twin.modulate = label.get_theme_color("font_color")
		var rect := label.get_global_rect()
		twin.position = _at(rect.get_center(), entry.height)
