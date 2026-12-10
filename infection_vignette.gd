extends CanvasLayer
## Green infection border around the screen while the player is human. Creeps
## in (rough edges, spatter, cracks) as infection rises, recedes when it
## falls, and clears for good when the player turns.

const SHADER := preload("res://infection_vignette.gdshader")
const FOLLOW_RATE := 4.0  # how fast the overlay catches up to the infection value

var _rect: ColorRect
var _mat: ShaderMaterial
var _target := 0.0
var _shown := 0.0


func _ready() -> void:
	layer = 8  # above the world/retro filter (5), below the HUD (10)
	_mat = ShaderMaterial.new()
	_mat.shader = SHADER
	_mat.set_shader_parameter(&"intensity", 0.0)
	_rect = ColorRect.new()
	_rect.material = _mat
	_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_rect.visible = false
	add_child(_rect)


func setup(player: Node) -> void:
	player.infection_changed.connect(func(v: float) -> void: _target = _ramp(v / 100.0))
	player.turned_zombie.connect(func() -> void:
		_target = 0.0
		_shown = 0.0
		_apply())


## Sinusoidal ease-in-out: barely there at low infection, steepest around
## half, then easing into full strength near 100.
static func _ramp(x: float) -> float:
	return 0.5 - 0.5 * cos(PI * clampf(x, 0.0, 1.0))


func _process(delta: float) -> void:
	if is_equal_approx(_shown, _target):
		return
	_shown = move_toward(_shown, _target, maxf(absf(_target - _shown), 0.02) * FOLLOW_RATE * delta)
	_apply()


func _apply() -> void:
	_mat.set_shader_parameter(&"intensity", _shown)
	_rect.visible = _shown > 0.001
