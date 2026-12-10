extends Node3D

func _ready() -> void:
	var ps: PackedScene = load('res://models/zombie_walker.glb')
	var inst := ps.instantiate()
	add_child(inst)
	var sk: Skeleton3D = inst.find_child('Skeleton3D', true, false)
	var ap: AnimationPlayer = inst.find_child('AnimationPlayer', true, false)
	var mi: MeshInstance3D = inst.find_child('Mesh', true, false)
	print('skel=', sk, 'ap=', ap, 'mi=', mi)
	var head := sk.find_bone('CC_Base_Head_09')
	if head < 0:
		for i in range(sk.get_bone_count()):
			print(i, sk.get_bone_name(i))
	else:
		print('head bone idx', head)
	await get_tree().process_frame
	print('REST head world y=', sk.get_bone_global_pose(head).origin)
	var xf: Transform3D = (inst as Node3D).global_transform
	print('REST root xform', xf.origin, xf.basis.get_scale())
	print('REST mesh aabb', mi.global_transform * mi.get_aabb())
	ap.play(&'Walk')
	ap.seek(0.5, true)
	await get_tree().process_frame
	await get_tree().process_frame
	print('PLAY is_playing=', ap.is_playing(), 'time=', ap.current_animation_position)
	print('PLAY head world y=', sk.get_bone_global_pose(head).origin)
	print('PLAY head local pose=', sk.get_bone_pose(head).origin)
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png('/tmp/glb_rest_play.png')
	get_tree().quit()