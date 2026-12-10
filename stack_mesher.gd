class_name StackMesher
## Turns sprite-stack slice art (StackModels) into real 3D voxel meshes, and
## looks up drop-in replacement models.
##
## DROP-IN MODELS: put `<model name>.glb` (or .gltf / .tscn) in res://models/
## and every SpriteStack using that model name shows it instead of the voxel
## placeholder. It is auto-scaled to the placeholder's height, stood on the
## ground and turned to face the stack's forward (+X). Model names are the
## ones passed to SpriteStack.set_model / StackModels.get_frames ("zombie",
## "player", "runner", "crate", "tree", ...). Per-model tweaks go in EXTERNAL.

## Metres per 2D world pixel. Every 2D position maps to 3D as (x, 0, y) * WORLD_SCALE.
const WORLD_SCALE := 0.02

const MODEL_DIR := "res://models/"
const MODEL_EXTENSIONS: Array[String] = [".tscn", ".glb", ".gltf"]

## Optional per-model settings for drop-in models:
##   yaw_deg: extra turn if the model does not face +Z (the glTF default)
##   height:  target height in metres (default: the voxel placeholder's height)
##   scale:   multiplier applied after fitting the model to its target height
##   walk / idle: animation names (default: first one containing "walk" / "idle")
##   animations: paths to imported scenes containing the matching animation clips
const EXTERNAL := {
	&"player": {
		walk = "Run",
		idle = "Idle",
		yaw_deg = 180.0,
		scale = 1.0,
		skin = "res://New 3D Characters,Zombies,and animations/Skins/survivorMaleB.png",
		animations = {
			idle = "res://New 3D Characters,Zombies,and animations/Animations/idle.fbx",
			run = "res://New 3D Characters,Zombies,and animations/Animations/run.fbx",
		},
	},
	&"zombie": {
		walk = "Run",
		idle = "Idle",
		yaw_deg = 180.0,
		scale = 1.0,
		animations = {
			idle = "res://New 3D Characters,Zombies,and animations/Animations/idle.fbx",
			run = "res://New 3D Characters,Zombies,and animations/Animations/run.fbx",
		},
	},
}

## Sprite stacks are squat because they were drawn for a top-down camera.
## These stretch the placeholder vertically so it also reads at eye level.
const HEIGHT_SCALE := {
	&"wall": 3.5,
	&"tree": 3.0,
	&"streetlight": 2.6,
	&"car": 1.8,
	&"door_clean": 1.4,
	&"door_dirty": 1.4,
	&"door_ruin": 1.4,
	&"payphone": 1.2,
	&"street_sign": 1.3,
	&"shelf": 1.5,
	&"dumpster": 1.3,
	&"crate": 1.5,
	&"crate_open": 1.5,
}

const SHADER_CODE := """
shader_type spatial;
// Vertex-coloured voxel placeholder art. `tint` multiplies the colour per
// instance (fed zombies, car alarms, the CPU survivor...).
instance uniform vec4 tint : source_color = vec4(1.0);

void vertex() {
	// Vertex colours are authored in sRGB.
	COLOR.rgb = mix(pow((COLOR.rgb + vec3(0.055)) / 1.055, vec3(2.4)),
		COLOR.rgb / 12.92, lessThan(COLOR.rgb, vec3(0.04045)));
}

void fragment() {
	ALBEDO = COLOR.rgb * tint.rgb;
	ROUGHNESS = 0.92;
	METALLIC = 0.0;
}
"""

static var _mesh_cache: Dictionary = {}
static var _tex_cache: Dictionary = {}  # texture instance id -> per-slice data
static var _scene_cache: Dictionary = {}  # model name -> PackedScene or null
static var _material: ShaderMaterial
static var _next_zombie_skin_index: int = 0


static func height_scale(model: StringName) -> float:
	return float(HEIGHT_SCALE.get(model, 1.0))


static func material() -> ShaderMaterial:
	if _material == null:
		var shader := Shader.new()
		shader.code = SHADER_CODE
		_material = ShaderMaterial.new()
		_material.shader = shader
	return _material


## The drop-in scene for `model`, or null when res://models/ has none.
static func external_scene(model: StringName) -> PackedScene:
	if model == &"":
		return null
	var external_model := _external_model_name(model)
	if not _scene_cache.has(external_model):
		var found: PackedScene = null
		for ext in MODEL_EXTENSIONS:
			var path := MODEL_DIR + String(external_model) + ext
			if ResourceLoader.exists(path):
				found = load(path) as PackedScene
				if found != null:
					break
		_scene_cache[external_model] = found
	return _scene_cache[external_model]


static func external_config(model: StringName) -> Dictionary:
	var external_model := _external_model_name(model)
	return EXTERNAL.get(external_model, {})


static func next_zombie_skin() -> Texture2D:
	var skin_name := "zombieA.png" if _next_zombie_skin_index % 2 == 0 else "zombieC.png"
	_next_zombie_skin_index += 1
	var path := "res://New 3D Characters,Zombies,and animations/Skins/" + skin_name
	var texture := load(path) as Texture2D
	if texture == null:
		push_error("StackMesher: could not load Kenney zombie skin: " + path)
	return texture


static func _external_model_name(model: StringName) -> StringName:
	if model == &"player_shove":
		return &"player"
	if _is_zombie_model(model):
		return &"zombie"
	return model


static func _is_zombie_model(model: StringName) -> bool:
	return model in [&"zombie", &"runner", &"brute", &"screamer", &"screamer_scream"]


## Voxel mesh for one animation frame (an Array of slice textures, bottom
## first). `voxel` is the edge length of one slice pixel in metres; `y_scale`
## stretches the layer height. Meshes are cached and shared between instances.
static func mesh_for(slices: Array, voxel: float, y_scale: float = 1.0) -> ArrayMesh:
	if slices.is_empty():
		return null
	var key: Array = [voxel, y_scale]
	for tex: Texture2D in slices:
		key.append(tex.get_instance_id())
	if _mesh_cache.has(key):
		return _mesh_cache[key]
	var mesh := _build(slices, voxel, voxel * y_scale)
	_mesh_cache[key] = mesh
	return mesh


## Height in metres of the voxel mesh mesh_for() would build.
static func stack_height(slices: Array, voxel: float, y_scale: float = 1.0) -> float:
	return slices.size() * voxel * y_scale


# --- Meshing ------------------------------------------------------------------


## Per-slice data: solid mask, colours and the list of exposed side faces.
static func _info(tex: Texture2D) -> Dictionary:
	var id := tex.get_instance_id()
	if _tex_cache.has(id):
		return _tex_cache[id]
	var img := tex.get_image()
	if img.get_format() != Image.FORMAT_RGBA8:
		img.convert(Image.FORMAT_RGBA8)
	var w := img.get_width()
	var h := img.get_height()
	var data := img.get_data()
	var solid := PackedByteArray()
	solid.resize(w * h)
	var colors := PackedInt32Array()
	colors.resize(w * h)
	for i in w * h:
		var o := i * 4
		if data[o + 3] > 127:
			solid[i] = 1
			colors[i] = data[o] | (data[o + 1] << 8) | (data[o + 2] << 16)
	# Exposed side faces, packed as index * 4 + direction
	# (0 = -X, 1 = +X, 2 = -Z, 3 = +Z).
	var sides := PackedInt32Array()
	for y in h:
		for x in w:
			var i := y * w + x
			if solid[i] == 0:
				continue
			if x == 0 or solid[i - 1] == 0:
				sides.append(i * 4)
			if x == w - 1 or solid[i + 1] == 0:
				sides.append(i * 4 + 1)
			if y == 0 or solid[i - w] == 0:
				sides.append(i * 4 + 2)
			if y == h - 1 or solid[i + w] == 0:
				sides.append(i * 4 + 3)
	var info := {w = w, h = h, solid = solid, colors = colors, sides = sides,
		mask_hash = hash(solid)}
	_tex_cache[id] = info
	return info


static func _build(slices: Array, voxel: float, layer_h: float) -> ArrayMesh:
	var verts := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var first := _info(slices[0])
	var w: int = first.w
	var h: int = first.h
	var ox := -w * 0.5 * voxel
	var oz := -h * 0.5 * voxel
	var count := slices.size()

	# Side faces: runs of the same face and colour across layers become one quad.
	var open: Dictionary = {}  # face key -> [start layer, colour]
	var prev_id := 0
	for layer in count + 1:
		var info: Dictionary = _info(slices[layer]) if layer < count else {}
		var id: int = (slices[layer] as Texture2D).get_instance_id() if layer < count else 0
		if layer < count and id == prev_id:
			continue  # identical slice: every open run simply continues
		var next_open: Dictionary = {}
		if layer < count:
			var side_list: PackedInt32Array = info.sides
			var cols: PackedInt32Array = info.colors
			for face in side_list:
				var c := cols[face >> 2]
				var run = open.get(face)
				if run != null and run[1] == c:
					next_open[face] = run
					open.erase(face)
				else:
					next_open[face] = [layer, c]
		for face in open:
			var run: Array = open[face]
			_side(verts, normals, colors, indices, face, w, ox, oz, voxel,
				run[0] * layer_h, layer * layer_h, run[1])
		open = next_open
		prev_id = id

	# Top and bottom faces, merged along each row.
	for layer in count:
		var info := _info(slices[layer])
		var above: Dictionary = _info(slices[layer + 1]) if layer + 1 < count else {}
		if above.is_empty() or above.mask_hash != info.mask_hash:
			_caps(verts, normals, colors, indices, info, above, w, h, ox, oz, voxel,
				(layer + 1) * layer_h, true)
		if layer > 0:
			var below := _info(slices[layer - 1])
			if below.mask_hash != info.mask_hash:
				_caps(verts, normals, colors, indices, info, below, w, h, ox, oz, voxel,
					layer * layer_h, false)

	var mesh := ArrayMesh.new()
	if verts.is_empty():
		return mesh
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, material())
	return mesh


static func _color(c: int) -> Color:
	return Color8(c & 255, (c >> 8) & 255, (c >> 16) & 255)


static func _side(verts: PackedVector3Array, normals: PackedVector3Array,
		colors: PackedColorArray, indices: PackedInt32Array, face: int, w: int,
		ox: float, oz: float, voxel: float, y0: float, y1: float, c: int) -> void:
	var i := face >> 2
	var x0 := ox + (i % w) * voxel
	var z0 := oz + (i / w) * voxel
	var x1 := x0 + voxel
	var z1 := z0 + voxel
	match face & 3:
		0:
			_quad(verts, normals, colors, indices, Vector3(x0, y0, z0), Vector3(x0, y1, z0),
				Vector3(x0, y1, z1), Vector3(x0, y0, z1), Vector3.LEFT, c)
		1:
			_quad(verts, normals, colors, indices, Vector3(x1, y0, z0), Vector3(x1, y0, z1),
				Vector3(x1, y1, z1), Vector3(x1, y1, z0), Vector3.RIGHT, c)
		2:
			_quad(verts, normals, colors, indices, Vector3(x0, y0, z0), Vector3(x1, y0, z0),
				Vector3(x1, y1, z0), Vector3(x0, y1, z0), Vector3.FORWARD, c)
		3:
			_quad(verts, normals, colors, indices, Vector3(x0, y0, z1), Vector3(x0, y1, z1),
				Vector3(x1, y1, z1), Vector3(x1, y0, z1), Vector3.BACK, c)


## Horizontal faces of `info` wherever `other` (the slice above / below, or {}
## for none) is empty.
static func _caps(verts: PackedVector3Array, normals: PackedVector3Array,
		colors: PackedColorArray, indices: PackedInt32Array, info: Dictionary,
		other: Dictionary, w: int, h: int, ox: float, oz: float, voxel: float,
		y: float, top: bool) -> void:
	var solid: PackedByteArray = info.solid
	var cols: PackedInt32Array = info.colors
	var blocked: PackedByteArray = other.solid if not other.is_empty() else PackedByteArray()
	var has_other := not blocked.is_empty()
	for row in h:
		var run_start := -1
		var run_color := 0
		for x in w + 1:
			var open := false
			var c := 0
			if x < w:
				var i := row * w + x
				if solid[i] == 1 and not (has_other and blocked[i] == 1):
					open = true
					c = cols[i]
			if run_start >= 0 and (not open or c != run_color):
				var x0 := ox + run_start * voxel
				var x1 := ox + x * voxel
				var z0 := oz + row * voxel
				var z1 := z0 + voxel
				if top:
					_quad(verts, normals, colors, indices, Vector3(x0, y, z0),
						Vector3(x1, y, z0), Vector3(x1, y, z1), Vector3(x0, y, z1),
						Vector3.UP, run_color)
				else:
					_quad(verts, normals, colors, indices, Vector3(x0, y, z0),
						Vector3(x0, y, z1), Vector3(x1, y, z1), Vector3(x1, y, z0),
						Vector3.DOWN, run_color)
				run_start = -1
			if open and run_start < 0:
				run_start = x
				run_color = c


## Corners are given clockwise as seen from outside (Godot's front face).
static func _quad(verts: PackedVector3Array, normals: PackedVector3Array,
		colors: PackedColorArray, indices: PackedInt32Array, a: Vector3, b: Vector3,
		c: Vector3, d: Vector3, normal: Vector3, color: int) -> void:
	var base := verts.size()
	verts.append(a)
	verts.append(b)
	verts.append(c)
	verts.append(d)
	var col := _color(color)
	for n in 4:
		normals.append(normal)
		colors.append(col)
	indices.append(base)
	indices.append(base + 1)
	indices.append(base + 2)
	indices.append(base)
	indices.append(base + 2)
	indices.append(base + 3)
