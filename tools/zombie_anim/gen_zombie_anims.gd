extends SceneTree
## Bakes procedural in-place Walk, Idle and Scream clips into the extracted
## zombie GLBs. Run against the pre-animation copies in tools/zombie_anim/source
## (see README.md there).

## leg: in-game thigh-to-foot length in metres (measured through SpriteStack's
## auto-fit). pace: gait character on top of leg length (<1 = hurried).
## Cadence and stride both follow leg length: short legs take quicker,
## smaller steps.
const REF_LEG := 0.564
const BASE_CYCLE := 1.2
const MODELS := {
	"zombie_walker": {leg = 0.564, pace = 1.0, thigh = 26.0, knee = 38.0, arm = 10.0, twist = 7.0, bob = 2.2, lean = 6.0},
	"zombie_runner": {leg = 0.526, pace = 0.67, thigh = 38.0, knee = 55.0, arm = 18.0, twist = 10.0, bob = 3.0, lean = 10.0},
	"zombie_brute": {leg = 0.335, pace = 1.1, thigh = 24.0, knee = 34.0, arm = 7.0, twist = 9.0, bob = 2.5, lean = 3.0},
	"zombie_screamer": {leg = 0.294, pace = 1.0, thigh = 24.0, knee = 34.0, arm = 8.0, twist = 6.0, bob = 2.0, lean = 8.0},
}
const SAMPLES := 24
const SCREAM_LENGTH := 1.0  # matches zombie.gd's scream duration

var sk: Skeleton3D
var base_local := {}   # bone idx -> Transform3D (local, at base frame)
var base_global := {}  # bone idx -> Transform3D (skeleton space, at base frame)


func find_bone_like(kept: Dictionary, pattern: String) -> int:
	for name in kept:
		if pattern in name:
			return kept[name]
	return -1


## Local pose for `bone` = base local pose rotated by `rot` (given in world
## space), converted through the parent's base global basis.
func gait_local(bone: int, rot: Basis, world_to_skel: Basis) -> Basis:
	var parent: int = sk.get_bone_parent(bone)
	var parent_basis: Basis = base_global[parent].basis if parent >= 0 else Basis()
	var axis_fix := parent_basis.inverse() * world_to_skel * rot * world_to_skel.inverse() * parent_basis
	return axis_fix * base_local[bone].basis


func _init() -> void:
	await process_frame
	for model_name in MODELS:
		var p: Dictionary = MODELS[model_name]
		var leg_ratio: float = p.leg / REF_LEG
		var cycle: float = BASE_CYCLE * p.pace * pow(leg_ratio, 0.8)
		var stride: float = pow(leg_ratio, 0.3)
		var gait: Dictionary = p.duplicate()
		gait.thigh = p.thigh * stride
		gait.knee = p.knee * stride

		var scene: PackedScene = load("res://models/%s.glb" % model_name)
		var inst := scene.instantiate() as Node3D
		root.add_child(inst)
		var ap: AnimationPlayer = inst.find_children("*", "AnimationPlayer", true, false)[0]
		sk = inst.find_children("*", "Skeleton3D", true, false)[0]

		# this character's bones: the subtree under the one RL_BoneRoot that was
		# not collapsed to near-zero scale during extraction
		var kept := {}
		var char_root := -1
		for b in sk.get_bone_count():
			if sk.get_bone_name(b).begins_with("RL_BoneRoot") \
					and sk.get_bone_global_pose(b).basis.get_scale().x > 0.01:
				char_root = b
		var queue := [char_root]
		while not queue.is_empty():
			var qb: int = queue.pop_back()
			kept[sk.get_bone_name(qb)] = qb
			for c in sk.get_bone_children(qb):
				queue.append(c)
		var lfoot := find_bone_like(kept, "_L_Foot")
		var rfoot := find_bone_like(kept, "_R_Foot")

		# base pose: frame of the pack's clip where the feet pass closest
		var old_clip: String = ap.get_animation_list()[0]
		ap.play(old_clip)
		var best_t := 0.0
		var best_d := 1e9
		for i in 60:
			var t := ap.get_animation(old_clip).length * i / 60.0
			ap.seek(t, true)
			var d: float = sk.get_bone_global_pose(lfoot).origin.distance_to(sk.get_bone_global_pose(rfoot).origin)
			if d < best_d:
				best_d = d
				best_t = t
		ap.seek(best_t, true)
		base_local.clear()
		base_global.clear()
		for name in kept:
			var b: int = kept[name]
			base_local[b] = Transform3D(Basis(sk.get_bone_pose_rotation(b)).scaled(sk.get_bone_pose_scale(b)), sk.get_bone_pose_position(b))
			base_global[b] = sk.get_bone_global_pose(b)

		# character faces +Z in world; world axes expressed in skeleton space
		var world_to_skel: Basis = (inst.global_transform.basis * _rel(inst, sk).basis).inverse()

		var bones := {
			lthigh = find_bone_like(kept, "_L_Thigh"), rthigh = find_bone_like(kept, "_R_Thigh"),
			lcalf = find_bone_like(kept, "_L_Calf"), rcalf = find_bone_like(kept, "_R_Calf"),
			lfoot = lfoot, rfoot = rfoot,
			larm = find_bone_like(kept, "_L_Upperarm"), rarm = find_bone_like(kept, "_R_Upperarm"),
			waist = find_bone_like(kept, "Waist"), spine = find_bone_like(kept, "Spine02"),
			head = find_bone_like(kept, "Head"), hip = find_bone_like(kept, "Hip"),
		}
		var forearms := {
			l = find_bone_like(kept, "_L_Forearm"), r = find_bone_like(kept, "_R_Forearm"),
		}
		var sk_path := String(ap.get_node(ap.root_node).get_path_to(sk))

		var lib := AnimationLibrary.new()
		lib.add_animation(&"Walk", _make_clip(cycle, "walk", bones, forearms, kept, sk_path, gait, world_to_skel))
		lib.add_animation(&"Idle", _make_clip(3.0, "idle", bones, forearms, kept, sk_path, gait, world_to_skel))
		lib.add_animation(&"Scream", _make_clip(SCREAM_LENGTH, "scream", bones, forearms, kept, sk_path, gait, world_to_skel))
		for l in ap.get_animation_library_list():
			ap.remove_animation_library(l)
		ap.add_animation_library(&"", lib)

		var out_doc := GLTFDocument.new()
		var out_state := GLTFState.new()
		out_doc.append_from_scene(inst, out_state)
		var err := out_doc.write_to_filesystem(out_state, "res://models/%s.glb" % model_name)
		print("%s cycle=%.2fs (%.1f steps/s) thigh=%.1f knee=%.1f err=%d" %
			[model_name, cycle, 2.0 / cycle, gait.thigh, gait.knee, err])
		root.remove_child(inst)
		inst.free()
	quit(0)


func _rel(root_node: Node3D, descendant: Node3D) -> Transform3D:
	var xform := Transform3D.IDENTITY
	var node: Node = descendant
	while node != null and node != root_node:
		if node is Node3D:
			xform = (node as Node3D).transform * xform
		node = node.get_parent()
	return xform


## World-space rotation that swings `upper`'s bone (pointing at `fore`) to
## point along `target`, scaled by `amount` (0..1).
func _aim(upper: int, fore: int, target: Vector3, amount: float, w2s: Basis) -> Basis:
	var dir: Vector3 = (w2s.inverse() * (base_global[fore].origin - base_global[upper].origin)).normalized()
	var q := Quaternion(dir, target.normalized())
	return Basis(Quaternion.IDENTITY.slerp(q, amount))


func _make_clip(length: float, mode: String, bones: Dictionary, forearms: Dictionary,
		kept: Dictionary, sk_path: String, p: Dictionary, w2s: Basis) -> Animation:
	var anim := Animation.new()
	anim.length = length
	anim.loop_mode = Animation.LOOP_NONE if mode == "scream" else Animation.LOOP_LINEAR
	# constant keys hold every unkeyed bone at the base pose
	var gait_bones := {}
	for key in bones:
		gait_bones[bones[key]] = true
	for name in kept:
		var b: int = kept[name]
		if gait_bones.has(b):
			continue
		var rt := anim.add_track(Animation.TYPE_ROTATION_3D)
		anim.track_set_path(rt, NodePath(sk_path + ":" + name))
		anim.rotation_track_insert_key(rt, 0.0, base_local[b].basis.get_rotation_quaternion())
		var pt := anim.add_track(Animation.TYPE_POSITION_3D)
		anim.track_set_path(pt, NodePath(sk_path + ":" + name))
		anim.position_track_insert_key(pt, 0.0, base_local[b].origin)
	var tracks := {}
	for key in bones:
		var b: int = bones[key]
		var rt := anim.add_track(Animation.TYPE_ROTATION_3D)
		anim.track_set_path(rt, NodePath(sk_path + ":" + sk.get_bone_name(b)))
		tracks[key] = rt
	var hip_pos := anim.add_track(Animation.TYPE_POSITION_3D)
	anim.track_set_path(hip_pos, NodePath(sk_path + ":" + sk.get_bone_name(bones.hip)))

	var leg_len: float = (w2s.inverse() * (base_global[bones.lthigh].origin - base_global[bones.lfoot].origin)).length()
	# which world X side the character's left arm is on
	var side: float = signf((w2s.inverse() * (base_global[bones.larm].origin - base_global[bones.rarm].origin)).x)

	for s in SAMPLES + 1:
		var t := length * s / SAMPLES
		var u := float(s) / SAMPLES
		var phi := TAU * u
		var rots := {}
		var bob := 0.0
		match mode:
			"walk":
				var swing_l := sin(phi)
				var swing_r := sin(phi + PI)
				var knee_l: float = maxf(0.0, sin(phi - 1.1)) * p.knee
				var knee_r: float = maxf(0.0, sin(phi + PI - 1.1)) * p.knee
				rots.lthigh = Basis(Vector3.RIGHT, deg_to_rad(swing_l * p.thigh - p.lean * 0.5))
				rots.rthigh = Basis(Vector3.RIGHT, deg_to_rad(swing_r * p.thigh - p.lean * 0.5))
				rots.lcalf = Basis(Vector3.RIGHT, deg_to_rad(knee_l))
				rots.rcalf = Basis(Vector3.RIGHT, deg_to_rad(knee_r))
				rots.lfoot = Basis(Vector3.RIGHT, deg_to_rad(-(swing_l * p.thigh + knee_l) * 0.7))
				rots.rfoot = Basis(Vector3.RIGHT, deg_to_rad(-(swing_r * p.thigh + knee_r) * 0.7))
				rots.larm = Basis(Vector3.RIGHT, deg_to_rad(swing_r * p.arm))
				rots.rarm = Basis(Vector3.RIGHT, deg_to_rad(swing_l * p.arm))
				rots.waist = Basis(Vector3.UP, deg_to_rad(sin(phi) * p.twist)) * Basis(Vector3.RIGHT, deg_to_rad(p.lean))
				rots.spine = Basis(Vector3.UP, deg_to_rad(-sin(phi) * p.twist * 0.6))
				rots.head = Basis(Vector3.UP, deg_to_rad(-sin(phi) * p.twist * 0.4)) * Basis(Vector3.RIGHT, deg_to_rad(sin(phi * 2.0) * 2.0))
				rots.hip = Basis(Vector3(0, 0, 1), deg_to_rad(sin(phi) * 3.0))
				bob = -p.bob * 0.015 * leg_len * (1.0 - absf(cos(phi)))
			"idle":
				var sway := sin(phi)
				for key in ["lthigh", "rthigh", "lcalf", "rcalf", "lfoot", "rfoot", "hip"]:
					rots[key] = Basis()
				rots.larm = Basis(Vector3.RIGHT, deg_to_rad(sway * 3.0))
				rots.rarm = Basis(Vector3.RIGHT, deg_to_rad(-sway * 3.0))
				rots.waist = Basis(Vector3(0, 0, 1), deg_to_rad(sway * 2.5))
				rots.spine = Basis(Vector3.RIGHT, deg_to_rad(cos(phi) * 2.0))
				rots.head = Basis(Vector3.UP, deg_to_rad(sway * 5.0))
			"scream":
				# fling the arms up overhead in the first ~quarter second, throw
				# the head back, then hold it there trembling
				var e := smoothstep(0.0, 0.22, u)
				var shake := sin(u * TAU * 9.0) * smoothstep(0.15, 0.3, u)
				var up_l := Vector3(0.38 * side, 0.88, 0.28)
				var up_r := Vector3(-0.38 * side, 0.88, 0.28)
				rots.larm = Basis(Vector3.RIGHT, deg_to_rad(shake * 4.0)) * _aim(bones.larm, forearms.l, up_l, e, w2s)
				rots.rarm = Basis(Vector3.RIGHT, deg_to_rad(-shake * 4.0)) * _aim(bones.rarm, forearms.r, up_r, e, w2s)
				rots.head = Basis(Vector3.UP, deg_to_rad(shake * 3.0)) * Basis(Vector3.RIGHT, deg_to_rad(-28.0 * e))
				rots.spine = Basis(Vector3.RIGHT, deg_to_rad(-10.0 * e))
				rots.waist = Basis(Vector3.RIGHT, deg_to_rad(-8.0 * e))
				rots.lthigh = Basis(Vector3.RIGHT, deg_to_rad(-10.0 * e))
				rots.rthigh = Basis(Vector3.RIGHT, deg_to_rad(-10.0 * e))
				rots.lcalf = Basis(Vector3.RIGHT, deg_to_rad(16.0 * e))
				rots.rcalf = Basis(Vector3.RIGHT, deg_to_rad(16.0 * e))
				rots.lfoot = Basis(Vector3.RIGHT, deg_to_rad(-6.0 * e))
				rots.rfoot = Basis(Vector3.RIGHT, deg_to_rad(-6.0 * e))
				rots.hip = Basis()
				bob = -0.04 * leg_len * e  # sink into the crouch
		for key in bones:
			anim.rotation_track_insert_key(tracks[key], t,
				gait_local(bones[key], rots[key], w2s).get_rotation_quaternion())
		var hip_parent: int = sk.get_bone_parent(bones.hip)
		var bob_local: Vector3 = base_global[hip_parent].basis.inverse() * (w2s * Vector3(0, bob, 0)) if base_global.has(hip_parent) else Vector3(0, bob, 0)
		anim.position_track_insert_key(hip_pos, t, base_local[bones.hip].origin + bob_local)
	return anim
