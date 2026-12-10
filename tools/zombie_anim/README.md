# Zombie animation generator

`gen_zombie_anims.gd` bakes in-place Walk, Idle and Scream clips into
`models/zombie_{walker,runner,brute,screamer}.glb`. Gait settings (leg length,
pace, thigh/knee swing, arm swing, bob, lean) are in the `MODELS` table.

`source/` holds the un-animated GLBs extracted from Jungle Jim's
"Super Low-Poly Stylized Zombies" pack (CC-BY). It has a `.gdignore`, so Godot
does not import them. Always regenerate from these, never from the animated
models, or the clips get baked on top of each other.

To regenerate (from the project root):

    cp tools/zombie_anim/source/*.glb models/
    /Applications/Godot.app/Contents/MacOS/Godot --headless --path . --import
    /Applications/Godot.app/Contents/MacOS/Godot --headless --path . -s tools/zombie_anim/gen_zombie_anims.gd
    /Applications/Godot.app/Contents/MacOS/Godot --headless --path . --import
