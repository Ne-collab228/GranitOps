class_name NetAvatar
extends Enemy
## Товарищ по сети: солдат (тот же скелет, что у противника) в своей форме, имя над головой.
## Позиция/поворот/присед приходят пакетами ~20 Гц и сглаживаются. Тело на слое игрока (L_PLAYER, маска 0):
## в него попадают только пули ботов (у хоста — урон товарищу через Net.damage_peer), пули игроков (маска L_ENEMY)
## проходят насквозь — огонь по своим выключен. Двигаться не мешает никому (маски игрока и ботов без L_PLAYER).
## Для ИИ ботов (на хосте) — цель как Player: aim_point(), dead, crouching, sprinting, fired_recently(), velocity, vehicle.

const TINTS := [Color(0.55, 0.75, 1.0), Color(1.0, 0.85, 0.5), Color(0.7, 1.0, 0.65), Color(1.0, 0.65, 0.85)]

var peer := 0
var pname := ""
var dead := false
var crouching := false
var sprinting := false
var fired_t := 99.0
var vehicle: Vehicle = null
var slot := 0
var hp_net := 100
var steer := 0.0
var throttle := 0.0
var tint_i := 0
var label: Label3D
var _from := Vector3.ZERO
var _to := Vector3.ZERO
var _t := 1.0
var _yaw_to := 0.0
var _got := false
## Длительность сглаживания — измеренный интервал пакетов (20 Гц у отправителя, на телефоне плавает).
var _dt := 0.05
var _ms := 0


func _ready() -> void:
	kind = 0
	hold = true
	super._ready()
	collision_layer = Game.L_PLAYER
	collision_mask = 0
	state = St.COMBAT
	var mat := Mats.soldier("soldier_a").duplicate() as StandardMaterial3D
	mat.albedo_color = TINTS[tint_i % TINTS.size()]
	for mi in _lod_mis:
		mi.material_override = mat
	label = Label3D.new()
	label.text = pname
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.fixed_size = true
	label.pixel_size = 0.0009
	label.font_size = 26
	label.outline_size = 8
	label.no_depth_test = true
	label.modulate = TINTS[tint_i % TINTS.size()]
	label.position = Vector3(0, 2.15, 0)
	label.visible = false  # имя и маркер рисует HUD (Hud._mate_marks): ни одного лишнего вызова отрисовки
	label.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(label)
	_from = global_position
	_to = global_position


func aim_point() -> Vector3:
	if vehicle:
		return vehicle.global_transform * vehicle.seat_local(maxi(0, vehicle.seat_of(peer)))
	return global_position + Vector3(0, (1.07 if crouching else 1.62) - 0.28, 0)


func fired_recently() -> bool:
	return fired_t < 1.0


## Новое состояние из сети (позиция ног, поворот, наклон взгляда, флаги).
func net_state(pos: Vector3, yaw_: float, pitch: float, crouch_: bool, dead_: bool, sprint_: bool, fired: bool, veh: Vehicle, vel: Vector3) -> void:
	if not _got or pos.distance_to(global_position) > 12.0:
		global_position = pos
		_from = pos
		reset_physics_interpolation()
	else:
		_from = global_position
	_got = true
	_to = pos
	_t = 0.0
	var now := Time.get_ticks_msec()
	if _ms > 0:
		_dt = clampf((now - _ms) / 1000.0, 0.03, 0.25)
	_ms = now
	_yaw_to = yaw_
	aim_pitch = clampf(pitch, -1.0, 1.0)
	crouching = crouch_
	want_crouch = crouch_
	sprinting = sprint_
	if fired:
		fired_t = minf(fired_t, 0.5)
	if veh != vehicle:
		if veh != null:
			# в машине: сидит на своём месте, положение — от машины каждый кадр (_seat), без своей интерполяции
			physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		else:
			physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_INHERIT
			global_position = pos
			_from = pos
			_to = pos
			_t = 1.0
			reset_physics_interpolation()
	vehicle = veh
	var off := veh != null or dead_
	if shape.disabled != off:
		shape.disabled = off
	velocity = vel
	if dead_ != dead:
		dead = dead_
		Net.mate_event.emit(peer, "died" if dead else "respawned")  # HUD товарищей
		if dead:
			state = St.DEAD
			dead_t = 0.0
			fall_sign = 1.0
			fall_roll = randf_range(-0.3, 0.3)
			set_process(true)
		else:
			# этап 2: возрождение — вернуть слой (Enemy._die его снимает)
			collision_layer = Game.L_PLAYER
			state = St.COMBAT
			pivot.rotation = Vector3(0, yaw, 0)
			pivot.position = Vector3.ZERO
			_set_done = false
			set_process(true)
			set_physics_process(true)
	if not dead:
		state = St.IDLE if sprinting else St.COMBAT


func shot_fx() -> void:
	recoil_s = 1.0
	fired_t = 0.0


func _physics_process(delta: float) -> void:
	if vehicle != null:
		return
	if _t < 1.0:
		_t = minf(1.0, _t + delta / _dt)
		global_position = _from.lerp(_to, _t)
	target_yaw = _yaw_to
	if not dead:
		_turn(delta)


func _process(delta: float) -> void:
	fired_t += delta
	if vehicle != null:
		_seat()
	_anim(delta)


## Сидит в машине: голова на уровне места (поза — присед), смотрит по ходу машины.
func _seat() -> void:
	if not is_instance_valid(vehicle):
		vehicle = null
		return
	var vxf := vehicle.get_global_transform_interpolated()
	var k := maxi(0, vehicle.seat_of(peer))
	global_position = vxf * vehicle.seat_local(k) - Vector3(0, 1.1, 0)
	var f := -vxf.basis.z
	yaw = atan2(-f.x, -f.z)
	target_yaw = yaw
	pivot.rotation.y = yaw
	want_crouch = true
	velocity = Vector3.ZERO
