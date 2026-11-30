class_name Vehicle
extends VehicleBody3D
## Машина: физика VehicleBody3D (лучевые колёса), водитель — игрок или ИИ (езда по дорогам карты),
## повреждения от пуль/взрывов, взрыв и остов. Модель — VehicleModel (tools/flatten_vehicles.gd).
## Пустая машина «спит» (freeze), дальняя ИИ-машина едет по маршруту без физики (кинематически).

const SUSP := 0.22
const LOD_DIST := 40.0  # ближе — кузов + отдельные колёса (по 1 вызову), дальше — один меш с впаянными колёсами
## Дальше этого от игрока ИИ-машина едет без физики.
const FAR_SIM := 230.0

var vid := ""
var def: Dictionary
var model: VehicleModel
var hp := 800.0
var hp_max := 800.0
var dead := false
## Игрок за рулём (null — нет).
var player: Player
## ИИ: маршрут (точки по дороге), команда для высадки (словари как у Level.enemy_spawns).
var ai := false
var route := PackedVector3Array()
var route_i := 0
var route_dir := 1
var crew: Array = []
var ai_state := 0  # 0 — едет, 1 — высадка/стоит
var cruise := 12.0
## Ввод: руль −1..1, газ −1..1 (минус — тормоз/задний ход).
var steer_in := 0.0
var throttle_in := 0.0
var speed := 0.0

var wheels: Array[VehicleWheel3D] = []
var _near: Array[GeometryInstance3D] = []
var _far_mi: MeshInstance3D
var _burn_t := 0.0
var _stuck_t := 0.0
## ИИ: сколько секунд упирается в препятствие на газу и сколько раз подряд пришлось сдавать назад.
var _ai_stuck_t := 0.0
var _ai_stuck_n := 0
var _ai_stuck_win := 0.0
var _prog_t := 0.0
var _prog_pos := Vector3.ZERO
var _rev_stuck_t := 0.0
var _fwd_force_t := 0.0
var _reverse_t := 0.0
var _kin := false
var _see_t := 0.0
var _hit_cool := {}
var _avoid_side := 0.0
var _avoid_t := 0.0
var _route_ang := 0.0
## Удары: порог (м/с мгновенной потери скорости), накопленный за шаг физики удар, падение.
const CRASH_MIN := 4.5     # мельче — толчок, урона нет
const CRASH_K := 5.0       # урон машине = (dv − порог)² × K (dv 12 м/с ≈ 40% корпуса, 20 м/с — уничтожена)
const DRIVER_DV := 9.0     # водитель страдает от ударов сильнее этого dv
var _crash_dv := 0.0       # максимальный dv контакта, пришедший из _integrate_forces
var _crash_pos := Vector3.ZERO
var _crash_cool := 0.0
var _air_t := 0.0
var _air_vy := 0.0
var _was_air := false
## Сеть: номер в Game.vehicles (одинаковый у всех — расстановка по общему сиду).
var net_id := -1
## Сеть, клиент: машина-кукла — физики и ИИ нет, положение из снапшотов хоста (Net._s_veh):
## счисление пути по присланной скорости (+ упреждение на полпинга у своей машины) и плавное гашение ошибки
## за время, зависящее от измеренного интервала пакетов (метки времени хоста).
var net_puppet := false
## Кукла: сесть нельзя (ИИ за рулём или все места заняты) — mission.gd не предлагает «Сесть».
var _n_drive := false
## Кукла: за рулём кто-то есть (звук двигателя, ближний LOD).
var _n_driven := false
var _n_ai := false
var _n_pos := Vector3.ZERO
var _n_rot := Quaternion.IDENTITY
var _n_vel := Vector3.ZERO
var _n_ang := Vector3.ZERO
var _n_rx := 0          # мс (локально), когда пришёл последний снапшот
var _n_host_ms := -1    # метка времени хоста последнего снапшота
var _n_int := 0.05      # средний интервал пакетов (по меткам хоста), с
var _n_off_p := Vector3.ZERO
var _n_off_r := Quaternion.IDENTITY
var _n_got := false
## Места (сеть): peer id по местам (0 — водитель, 1 — справа спереди, 2–3 — сзади), 0 — свободно.
## Решает хост (Net._c_veh_req), рассылает всем (Net._v_seats).
const SEATS := 4
var seats := PackedInt32Array([0, 0, 0, 0])
## Хост: водитель-клиент (peer id, 0 — нет): ввод из его пакетов состояния.
var net_driver := 0
var _n_in_ms := 0
## Ручной тормоз (ввод водителя).
var hand_in := false


func setup(id: String, color_i: int, xf: Transform3D) -> void:
	vid = id
	def = VehDefs.DEFS[id]
	model = load("res://assets/vehicles/%s.res" % id)
	hp_max = float(def.hp)
	hp = hp_max
	global_transform = xf
	color_i = color_i % model.bodies.size()
	var body := MeshInstance3D.new()
	body.mesh = model.bodies[color_i]
	body.visibility_range_end = LOD_DIST
	body.visibility_range_end_margin = 4.0
	add_child(body)
	_near.append(body)
	_far_mi = MeshInstance3D.new()
	_far_mi.mesh = model.bodies_far[color_i]
	_far_mi.visibility_range_begin = LOD_DIST
	_far_mi.visibility_range_begin_margin = 4.0
	_far_mi.visibility_range_end = 450.0
	_far_mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_far_mi)


func _ready() -> void:
	collision_layer = Game.L_WORLD
	collision_mask = Game.L_WORLD | Game.L_FENCE
	set_meta("surf", "metal")
	mass = float(def.mass)
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0, model.wheel_r * 0.7, 0)  # низкий центр масс — иначе машина кувыркается на поворотах
	angular_damp = 0.9
	linear_damp = 0.05
	can_sleep = true
	contact_monitor = true
	max_contacts_reported = 6
	var bb := model.body_aabb
	var clear := model.wheel_r * 1.1
	var cs := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(bb.size.x * 0.96, maxf(0.5, bb.end.y - clear), bb.size.z * 0.98)
	cs.shape = box
	cs.position = Vector3(bb.get_center().x, (clear + bb.end.y) * 0.5, bb.get_center().z)
	add_child(cs)
	var n := model.hubs.size()
	for i in n:
		var hp_pos: Vector3 = model.hubs[i]
		var w := VehicleWheel3D.new()
		w.position = hp_pos + Vector3(0, SUSP, 0)
		w.wheel_radius = model.wheel_r
		w.wheel_rest_length = SUSP
		w.suspension_travel = 0.26
		w.suspension_stiffness = 38.0
		w.damping_compression = 1.9
		w.damping_relaxation = 2.4
		w.suspension_max_force = mass * 14.0
		w.wheel_friction_slip = 2.6 * float(def.offroad) + 0.6
		w.wheel_roll_influence = 0.03
		var front := i < 2
		w.use_as_steering = front
		w.use_as_traction = not front or bool(def.mil)
		var mi := MeshInstance3D.new()
		mi.mesh = model.wheel
		if hp_pos.x < 0.0:
			mi.rotation.y = PI
		mi.visibility_range_end = LOD_DIST
		mi.visibility_range_end_margin = 4.0
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		w.add_child(mi)
		_near.append(mi)
		add_child(w)
		wheels.append(w)
	_park(true)
	if Net.is_client():
		net_puppet = true
		freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
		freeze = true
		_n_pos = global_position
		_n_rot = global_transform.basis.get_rotation_quaternion()


## Отладка ИИ: одна строка состояния (для --vehtest).
func ai_debug() -> String:
	var tgt := route[route_i] if route.size() > 0 else Vector3.ZERO
	return "%s (%.0f,%.0f) v=%.0f км/ч ai=%s st=%d kin=%s точка %d/%d до неё %.0f м газ=%.2f руль=%.2f торм=%.0f застр=%.1f зад=%.1f сила=%.0f к=%d |v|=%.1f" % [vid, global_position.x, global_position.z, speed * 3.6, ai, ai_state, _kin, route_i, route.size(), Vector2(tgt.x - global_position.x, tgt.z - global_position.z).length(), throttle_in, steer_in, brake, _stuck_t, _reverse_t, engine_force, wheels.filter(func(w): return w.is_in_contact()).size(), linear_velocity.length()]


func is_free() -> bool:
	if dead or ai or net_puppet:
		return false
	if Net.in_match:
		return free_seat() >= 0  # сеть: свободно хоть одно место (водителя — первым)
	return player == null


## Сеть: свободное место (0 — водитель, первым), −1 — сесть нельзя (ИИ, уничтожена, всё занято).
func free_seat() -> int:
	if dead or ai or _n_ai:
		return -1
	if seats[0] == 0 and player == null:
		return 0
	for k in range(1, SEATS):
		if seats[k] == 0:
			return k
	return -1


func seat_of(peer: int) -> int:
	for k in SEATS:
		if seats[k] == peer:
			return k
	return -1


## Место k в координатах машины (уровень глаз сидящего).
func seat_local(k: int) -> Vector3:
	var bb := model.body_aabb
	var x := bb.size.x * (-0.2 if k % 2 == 0 else 0.2)
	var z := bb.position.z * 0.25 if k < 2 else bb.end.z * 0.12
	return Vector3(x, bb.end.y * 0.72, z)


func display_name() -> String:
	return String(def.name)


## Стоянка: физика выключена (бесплатно), пока никто не сел и ничто не толкнуло.
func _park(on: bool) -> void:
	# у стоящей машины колёса не крутятся — цельный меш с впаянными колёсами годится ближе (у стоянок техники
	# отдельные колёса давали до 76 вызовов отрисовки в одном виде)
	_set_lod(PARK_LOD_DIST if on else LOD_DIST)
	if on:
		freeze_mode = RigidBody3D.FREEZE_MODE_STATIC
		freeze = true
		engine_force = 0.0
		brake = 40.0
	else:
		freeze = false
		_kin = false
		sleeping = false


const PARK_LOD_DIST := 20.0


func _set_lod(d: float) -> void:
	for g in _near:
		if is_instance_valid(g) and g.visibility_range_end > 0.0:
			g.visibility_range_end = d
	if is_instance_valid(_far_mi) and _far_mi.visibility_range_begin > 0.0:
		_far_mi.visibility_range_begin = d


func enter(p: Player) -> void:
	player = p
	if net_puppet:
		return  # кукла клиента: физика у хоста, водитель только шлёт ввод
	_park(false)
	brake = 0.0


func leave() -> void:
	player = null
	steer_in = 0.0
	throttle_in = 0.0
	hand_in = false
	if net_puppet:
		return
	engine_force = 0.0
	brake = 30.0


## Хост: за руль сел клиент (peer) / вышел (0). Без водителя машина тормозит (отвал водителя — тоже).
func net_set_driver(peer: int) -> void:
	if peer == net_driver:
		return
	net_driver = peer
	if peer != 0:
		_park(false)
		brake = 0.0
		_n_in_ms = Time.get_ticks_msec()
	else:
		leave()


## Хост: ввод водителя-клиента из его пакета состояния (~20 Гц).
func net_input(st: float, th: float, hb: bool) -> void:
	steer_in = clampf(st, -1.0, 1.0)
	throttle_in = clampf(th, -1.0, 1.0)
	hand_in = hb
	_n_in_ms = Time.get_ticks_msec()
	if sleeping and absf(th) > 0.05:
		sleeping = false


## Точка выхода: слева от водителя, иначе справа/сзади — где свободно.
func exit_point() -> Vector3:
	var bb := model.body_aabb
	var space := get_world_3d().direct_space_state
	for off in [Vector3(-bb.size.x * 0.5 - 0.9, 0, bb.position.z * 0.3), Vector3(bb.size.x * 0.5 + 0.9, 0, bb.position.z * 0.3), Vector3(0, 0, bb.end.z + 1.2)]:
		var p: Vector3 = global_transform * (off as Vector3)
		var q := PhysicsShapeQueryParameters3D.new()
		var sph := SphereShape3D.new()
		sph.radius = 0.4
		q.shape = sph
		q.transform = Transform3D(Basis(), p + Vector3(0, 1.0, 0))
		q.collision_mask = Game.L_WORLD | Game.L_FENCE
		q.exclude = [get_rid()]
		if space.intersect_shape(q, 1).is_empty():
			return p + Vector3(0, 0.3, 0)
	return global_position + Vector3(0, bb.end.y + 0.5, 0)


## Место водителя (для камеры/прицеливания врагов).
func seat_pos() -> Vector3:
	var bb := model.body_aabb
	return global_transform * Vector3(-bb.size.x * 0.2, bb.end.y * 0.72, bb.position.z * 0.25)


## Импульсы контактов кузова (стены, деревья, другие машины): запоминаем сильнейший удар шага, урон — в _physics_process.
func _integrate_forces(state: PhysicsDirectBodyState3D) -> void:
	if dead or freeze:
		return
	var n := state.get_contact_count()
	if n == 0:
		return
	var sum := Vector3.ZERO
	var at := Vector3.ZERO
	for i in n:
		if state.get_contact_collider_object(i) is CharacterBody3D:
			continue  # игрок/солдат (кинематическое тело) — выталкивание даёт огромный «удар»; наезд считает _ram
		var imp := state.get_contact_impulse(i)
		sum += imp
		if imp.length() > at.length():
			at = state.get_contact_collider_position(i)
	var dv := sum.length() / maxf(mass, 1.0)
	if dv > _crash_dv:
		_crash_dv = dv
		_crash_pos = at


## Урон от удара/падения: dv — потеря скорости, м/с. Мелкие толчки (< CRASH_MIN) не считаются.
func crash(dv: float, pos: Vector3) -> void:
	if dead or dv < CRASH_MIN or _crash_cool > 0.0:
		return
	_crash_cool = 0.25  # один удар приходит несколькими шагами подряд
	var x := dv - CRASH_MIN
	var dmg := x * x * CRASH_K
	var snd := "car_crash" if Sfx.streams.has("car_crash") else "hit_metal"
	Sfx.play_at(snd, pos, clampf(-10.0 + dv * 0.8, -10.0, 4.0), randf_range(0.55, 0.8), 12.0, 140.0)
	if dv > 7.0:
		Game.fx.emit("metal", pos, Vector3.UP)
	if player != null:
		player.shake(clampf(dv * 0.05, 0.1, 1.0))
		if dv > DRIVER_DV:
			player.take_damage(minf(60.0, (dv - DRIVER_DV) * 4.5), global_position + global_transform.basis.z * 3.0)
	if dv > DRIVER_DV and Net.in_match:
		Net.veh_crew_damage(self, minf(60.0, (dv - DRIVER_DV) * 4.5), global_position + global_transform.basis.z * 3.0)
	if Game.test_mode():
		print("VEH УДАР dv=", snappedf(dv, 0.1), " урон=", snappedf(dmg, 1.0), " hp=", snappedf(hp, 1.0))
	hp -= dmg
	if hp <= 0.0:
		explode(false)
	elif hp < hp_max * 0.3 and _burn_t <= 0.0:
		_burn()


## Падение: скорость вертикального приземления колёсами (подвеска гасит часть).
func _crash_check(delta: float) -> void:
	_crash_cool = maxf(0.0, _crash_cool - delta)
	if _crash_dv > 0.0:
		var dv := _crash_dv
		_crash_dv = 0.0
		crash(dv, _crash_pos)
	if freeze:
		_air_t = 0.0
		_was_air = false
		return
	var grounded := false
	for w in wheels:
		if w.is_in_contact():
			grounded = true
			break
	if grounded:
		if _was_air and _air_t > 0.25 and _air_vy < -7.0:
			crash(-_air_vy * 0.75, global_position)
		_air_t = 0.0
		_air_vy = 0.0
		_was_air = false
	else:
		_air_t += delta
		_air_vy = minf(_air_vy, linear_velocity.y)
		if _air_t > 0.1:
			_was_air = true


## Загорелась (меньше 30% корпуса). Хост сообщает клиентам.
func _burn() -> void:
	if _burn_t > 0.0:
		return
	_burn_t = 999.0
	Game.fx.fire(global_transform * Vector3(0, model.body_aabb.end.y * 0.6, model.body_aabb.position.z * 0.6), 0.6)
	if Net.is_host():
		Net.vehicle_event(self, 0)


func net_burn() -> void:
	_burn()


## Снапшот хоста (клиент): положение, поворот, скорости (линейная и угловая, мировые), флаги
## (бит 0 — есть водитель, 1 — уничтожена, 2 — ИИ), корпус 0..1, метка времени хоста (мс).
func net_apply(xf: Transform3D, vel: Vector3, ang: Vector3, f: int, hp_k: float, host_ms: int) -> void:
	if not net_puppet:
		return
	if _n_host_ms >= 0:
		var dt := (host_ms - _n_host_ms) / 1000.0
		if dt <= 0.0:
			return  # старый или повторный пакет
		if dt < 0.5:
			_n_int = lerpf(_n_int, clampf(dt, 0.03, 0.3), 0.2)
	_n_host_ms = host_ms
	var cur := global_transform
	_n_pos = xf.origin
	_n_rot = xf.basis.get_rotation_quaternion()
	_n_vel = vel
	_n_ang = ang
	_n_rx = Time.get_ticks_msec()
	var pred := _predict(_lead())
	if not _n_got or cur.origin.distance_squared_to(pred.origin) > 100.0:
		# первый снапшот или большой разрыв — сразу на место
		_n_off_p = Vector3.ZERO
		_n_off_r = Quaternion.IDENTITY
		global_transform = pred
		reset_physics_interpolation()
	else:
		# ошибка между тем, что видно, и новым прогнозом — гасится плавно (без рывка)
		_n_off_p = cur.origin - pred.origin
		_n_off_r = (cur.basis.get_rotation_quaternion() * pred.basis.get_rotation_quaternion().inverse()).normalized()
	_n_got = true
	speed = vel.dot(-xf.basis.z)
	hp = hp_max * hp_k
	_n_driven = f & 1 != 0
	_n_ai = f & 4 != 0
	_n_drive = free_seat() < 0
	_set_lod(LOD_DIST if _n_driven or vel.length_squared() > 0.1 else PARK_LOD_DIST)


## Кукла: места изменились (Net._v_seats) — пересчитать, можно ли сесть.
func net_seats_changed() -> void:
	if net_puppet:
		_n_drive = free_seat() < 0


## Упреждение: своя машина (я в ней) — на полпинга вперёд (ввод доходит до хоста с задержкой).
func _lead() -> float:
	var gp: Player = Game.player
	if gp != null and gp.vehicle == self:
		return Net.rtt_half()
	return 0.0


## Прогноз положения через age с после снапшота (поворот — по угловой скорости).
func _predict(age: float) -> Transform3D:
	var r := _n_rot
	var w := _n_ang.length()
	if w > 0.0005:
		r = (Quaternion(_n_ang / w, w * age) * _n_rot).normalized()
	return Transform3D(Basis(r), _n_pos + _n_vel * age)


func _puppet_step(delta: float) -> void:
	if _n_got:
		# счисление не дольше ~3 интервалов пакетов (потери) — дальше стоим на последнем прогнозе
		# (короче — меньше «проезд сквозь стену» перед поправкой, когда машина у хоста врезалась)
		var age := minf((Time.get_ticks_msec() - _n_rx) / 1000.0, maxf(0.15, _n_int * 3.0)) + _lead()
		var pred := _predict(age)
		# ошибка гаснет за ~1.5 интервала пакетов: при редких пакетах — мягче, при частых — точнее
		var tau := clampf(_n_int * 1.5, 0.05, 0.3)
		var k := exp(-delta / tau)
		_n_off_p *= k
		_n_off_r = _n_off_r.slerp(Quaternion.IDENTITY, 1.0 - k)
		global_transform = Transform3D(Basis(_n_off_r * pred.basis.get_rotation_quaternion()), pred.origin + _n_off_p)
	if _n_driven and not dead:
		Sfx.engine(get_instance_id(), global_position, clampf(absf(speed) / float(def.vmax), 0.0, 1.0), 0.5, -4.0)


func _physics_process(delta: float) -> void:
	var t0_ := Time.get_ticks_usec()
	_phys_step(delta)
	Prof.add(Prof.VEH, Time.get_ticks_usec() - t0_)


func _phys_step(delta: float) -> void:
	if net_puppet:
		_puppet_step(delta)
		return
	if dead:
		_burn_t -= delta
		return
	_crash_check(delta)
	if dead:
		return
	speed = linear_velocity.dot(-global_transform.basis.z)
	# страховка от физических «выстрелов» (глубокое проникновение при пробуждении/телепорте): скорость не больше 1.6 vmax
	if not freeze and linear_velocity.length() > float(def.vmax) * 1.6:
		if Game.test_mode():
			print("VEH ВЫСТРЕЛ ", ai_debug())
		linear_velocity = linear_velocity.limit_length(float(def.vmax))
		angular_velocity = Vector3.ZERO
	if ai:
		_ai(delta)
	if net_driver != 0 and Time.get_ticks_msec() - _n_in_ms > 600:
		# водитель-клиент молчит (потери, зависание) — бросить газ и тормозить
		throttle_in = 0.0
		hand_in = true
	if freeze and not _kin:
		return
	if player != null or ai or net_driver != 0:
		_drive(delta)
		Sfx.engine(get_instance_id(), global_position, clampf(absf(speed) / float(def.vmax), 0.0, 1.0), clampf(absf(throttle_in), 0.0, 1.0), -4.0)
	_ram(delta)


func _drive(delta: float) -> void:
	var vmax: float = def.vmax
	if ai and ai_state == 1:
		# тревога: плавно встать (тормозом, без тяги — иначе у самой остановки включался задний ход)
		engine_force = 0.0
		brake = float(def.brake)
		steering = move_toward(steering, 0.0, delta * 2.2)
		return
	var k := clampf(absf(speed) / vmax, 0.0, 1.0)
	var max_steer := lerpf(0.55, 0.07, sqrt(k))
	steering = move_toward(steering, steer_in * max_steer, delta * 2.2)
	var power: float = float(def.power) * 1.6
	brake = 0.0
	engine_force = 0.0
	if throttle_in > 0.05:
		if speed < -1.0:
			brake = float(def.brake) * throttle_in
		elif speed < vmax:
			engine_force = -power * throttle_in * (1.0 - k * k * 0.7)  # в VehicleBody3D положительная сила тянет к +Z, а перёд модели — −Z
	elif throttle_in < -0.05:
		if speed > 1.0:
			brake = float(def.brake) * -throttle_in
		elif speed > -vmax * 0.3:
			engine_force = -power * 0.6 * throttle_in
	else:
		brake = 1.5
	if hand_in:
		engine_force = 0.0
		brake = maxf(brake, float(def.brake) * 0.8)
	# в воздухе гасим крен/тангаж, чтобы не приземляться на бок; на земле — прижимная сила от скорости
	var grounded := false
	for w in wheels:
		if w.is_in_contact():
			grounded = true
			break
	if not grounded:
		angular_velocity.x *= 1.0 - minf(1.0, delta * 3.0)
		angular_velocity.z *= 1.0 - minf(1.0, delta * 3.0)
	else:
		apply_central_force(Vector3(0, -absf(speed) * mass * 0.35, 0))
	# переворот: если машина легла на бок и стоит — аккуратно поставить на колёса
	if global_transform.basis.y.y < 0.3 and linear_velocity.length() < 1.0:
		_stuck_t += delta
		if _stuck_t > 2.5:
			_stuck_t = 0.0
			var f := -global_transform.basis.z
			f.y = 0.0
			global_transform = Transform3D(Basis.looking_at(f.normalized(), Vector3.UP), global_position + Vector3(0, 1.2, 0))
			angular_velocity = Vector3.ZERO
	else:
		_stuck_t = 0.0


## Наезд: враги/игрок перед машиной на скорости получают урон.
func _ram(_delta: float) -> void:
	var v := linear_velocity.length()
	if v < 4.0:
		return
	var bb := model.body_aabb
	var reach := bb.size.z * 0.5 + 0.6
	var now := Time.get_ticks_msec()
	# обратное преобразование — одно на кадр, дальние враги отсекаются по расстоянию (было: обращение матрицы на каждого из ~125)
	var inv := global_transform.affine_inverse()
	var gp := global_position
	var r2 := (reach + bb.size.x + 2.0) * (reach + bb.size.x + 2.0)
	for e in Game.enemies:
		if not is_instance_valid(e) or (e as Enemy).global_position.distance_squared_to(gp) > r2 or not e.alive():
			continue
		var rel: Vector3 = inv * (e as Enemy).global_position
		if absf(rel.x) < bb.size.x * 0.5 + 0.4 and absf(rel.z) < reach and rel.y > -1.0 and rel.y < 2.0:
			if int(_hit_cool.get(e, 0)) > now:
				continue
			_hit_cool[e] = now + 600
			var killed: bool = (e as Enemy).take_blast(v * v * 2.2, global_position)
			if killed and player != null:
				player.on_hit_enemy({"zone": "body", "killed": true}, 0.0)
			elif killed and net_driver != 0:
				Net.hit_confirm(net_driver, {"zone": "body", "killed": true}, 0.0)
			Sfx.play_at("hit_body", (e as Enemy).global_position + Vector3(0, 1, 0), 0.0, 0.8, 8.0, 80.0)
	if not ai:
		return
	var p: Player = Game.player
	if p and not p.dead and p.vehicle == null:
		var rp: Vector3 = inv * p.global_position
		if absf(rp.x) < bb.size.x * 0.5 + 0.4 and absf(rp.z) < reach and rp.y > -1.0 and rp.y < 2.0:
			if int(_hit_cool.get(p, 0)) <= now:
				_hit_cool[p] = now + 800
				p.take_damage(v * v * 1.2, global_position)
	if Net.in_match and Net.is_host():
		# товарищи по сети: удар ИИ-машиной — урон шлёт хост
		for id in Net.avatars:
			var av: NetAvatar = Net.avatars[id]
			if not is_instance_valid(av) or av.dead or av.vehicle != null:
				continue
			var ra: Vector3 = inv * av.global_position
			if absf(ra.x) < bb.size.x * 0.5 + 0.4 and absf(ra.z) < reach and ra.y > -1.0 and ra.y < 2.0:
				if int(_hit_cool.get(av, 0)) <= now:
					_hit_cool[av] = now + 800
					Net.damage_peer(int(id), v * v * 1.2, global_position)


# ------------------------------------------------------------------ повреждения
func take_hit(dmg: float, pos: Vector3, from_player: bool) -> void:
	if dead or net_puppet:
		return
	hp -= dmg * 0.8
	if from_player and ai:
		_alarm()
	if hp <= 0.0:
		explode(from_player)
	elif hp < hp_max * 0.3 and _burn_t <= 0.0:
		_burn()


func take_blast(dmg: float, from: Vector3) -> void:
	if dead or net_puppet:
		return
	if freeze and not ai and player == null:
		_park(false)
	apply_central_impulse((global_position - from).normalized() * dmg * 6.0 + Vector3(0, dmg * 4.0, 0))
	take_hit(dmg * 2.5, global_position, true)


func explode(by_player := true) -> void:
	if dead:
		return
	dead = true
	hp = 0.0
	if Net.is_host():
		Net.vehicle_event(self, 1)
	var c := global_transform * Vector3(0, model.body_aabb.end.y * 0.5, 0)
	# свой игрок в машине (водитель или пассажир, у клиента — и в кукле) выбрасывается и попадает под взрыв
	var gp: Player = Game.player
	if gp != null and gp.vehicle == self:
		gp.exit_vehicle(true)
	elif player != null:
		player.exit_vehicle(true)
	if Net.in_match and Net.is_host():
		Net.veh_clear(self)
	Game.fx.explosion(c, 9.0, 260.0)
	Game.fx.fire(c, 1.3)
	var burnt := Mats.flat(Color(0.06, 0.055, 0.05), 0.95)
	for g in _near:
		g.material_override = burnt
	_far_mi.material_override = burnt
	engine_force = 0.0
	brake = 60.0
	ai = false
	# часть экипажа успевает выброситься: раненые, настороже; остальные гибнут вместе с машиной
	if not crew.is_empty():
		call_deferred("_dismount", true)  # взрыв может прийти из физического колбэка — спавн экипажа вне его


# ------------------------------------------------------------------ ИИ-водитель
func start_ai(path: PackedVector3Array, crew_spawns: Array, start_i := 0) -> void:
	ai = true
	route = path
	route_i = clampi(start_i, 0, path.size() - 1)
	crew = crew_spawns
	ai_state = 0
	_prog_pos = global_position
	cruise = randf_range(10.0, 14.0)


var odo := 0.0  # пройденный путь ИИ-машины (для --vehtest)
var _odo_prev := Vector3.INF


func _ai(delta: float) -> void:
	if _odo_prev != Vector3.INF:
		odo += global_position.distance_to(_odo_prev)
	_odo_prev = global_position
	if ai_state == 1 or route.size() < 2:
		steer_in = 0.0
		throttle_in = -signf(speed) if absf(speed) > 0.5 else 0.0  # тормозить в любую сторону (в _drive минус при движении вперёд — тормоз, плюс при заднем ходе — тоже)
		if absf(speed) < 0.6 and not crew.is_empty():
			_dismount()
		return
	var p: Player = Game.player
	var pd := global_position.distance_to(p.global_position) if p else 9999.0
	# заметить игрока: близко и в прямой видимости (раз в 0.4 с)
	_see_t -= delta
	if p and not p.dead and pd < 85.0 and _see_t <= 0.0:
		_see_t = 0.4
		var q := PhysicsRayQueryParameters3D.create(seat_pos() + Vector3(0, 0.3, 0), p.aim_point(), Game.L_WORLD)
		q.exclude = [get_rid()]
		if p.vehicle:
			q.exclude.append(p.vehicle.get_rid())
		if get_world_3d().direct_space_state.intersect_ray(q).is_empty():
			_alarm()
			return
	# дальняя машина — без физики: едет по точкам маршрута с крейсерской скоростью
	var want_kin := pd > FAR_SIM
	# (ИИ-машина стартует «запаркованной» — статичной: при первом же кадре в физической зоне будим её)
	if want_kin != _kin or (not _kin and freeze):
		var was_kin := _kin
		_kin = want_kin
		_set_lod(LOD_DIST)
		if _kin:
			freeze_mode = RigidBody3D.FREEZE_MODE_KINEMATIC
			freeze = true
		else:
			freeze = false
			sleeping = false
			brake = 0.0
			if was_kin:
				linear_velocity = -global_transform.basis.z * cruise * 0.8
	var target := route[route_i]
	var to := target - global_position
	to.y = 0.0
	if to.length() < (6.0 if not _kin else 2.0):
		route_i += route_dir
		if route_i >= route.size() or route_i < 0:
			route_dir = -route_dir
			route_i = clampi(route_i + route_dir * 2, 0, route.size() - 1)
		return
	if _kin:
		var step := minf(cruise * delta, to.length())
		var np := global_position + to.normalized() * step
		np.y = Game.level.ground(np.x, np.z)
		var fwd := to.normalized()
		global_transform = Transform3D(Basis.looking_at(fwd, Vector3.UP), np)
		return
	# точка впереди по маршруту (сглаживает повороты)
	var ahead := target
	var j := route_i + route_dir
	if j >= 0 and j < route.size() and to.length() < 14.0:
		ahead = target.lerp(route[j], 0.5)
	var local := global_transform.affine_inverse() * ahead
	var ang := atan2(-local.x, -local.z)
	if _fwd_force_t > 0.0:
		# задний ход упёрся — выбираемся вперёд, руль в сторону цели
		_fwd_force_t -= delta
		steer_in = signf(ang)
		throttle_in = 0.6
		return
	if (absf(ang) > deg_to_rad(110.0) or _reverse_t > 0.0) and absf(speed) < 0.5 and _reverse_t > 0.0:
		_rev_stuck_t += delta
		if _rev_stuck_t > 2.0:
			_rev_stuck_t = 0.0
			_reverse_t = 0.0
			_fwd_force_t = 2.5
			return
	elif absf(speed) > 1.0:
		_rev_stuck_t = 0.0
	if absf(ang) > deg_to_rad(110.0) or _reverse_t > 0.0:
		# цель сзади: задний ход с обратным рулём (разворот в несколько приёмов)
		_reverse_t = maxf(_reverse_t - delta, 0.0) if absf(ang) < deg_to_rad(60.0) else 1.2
		steer_in = -signf(ang)
		throttle_in = -0.7
		return
	steer_in = clampf(ang * 1.8, -1.0, 1.0)
	var want := cruise * lerpf(1.0, 0.45, clampf(absf(ang) / 0.8, 0.0, 1.0))
	# объезд препятствий: лучи вперёд, руль в свободную сторону, торможение заранее
	_route_ang = ang
	var av := _ai_avoid(delta)
	var urg: float = av.y
	if urg > 0.0:
		steer_in = clampf(lerpf(steer_in, av.x * 0.9, clampf(urg * 1.6, 0.0, 1.0)), -1.0, 1.0)
		want *= lerpf(1.0, 0.45, urg)
	throttle_in = clampf((want - speed) * 0.4, -1.0, 1.0)
	# нет продвижения: за 10 с сдвинулись меньше чем на 9 м (толчёмся перед непроходимым местом) — ехать обратно по маршруту
	_prog_t += delta
	if _prog_t > 10.0:
		if global_position.distance_to(_prog_pos) < 9.0:
			route_dir = -route_dir
			route_i = clampi(route_i + route_dir * 2, 0, route.size() - 1)
			_ai_stuck_n = 0
		_prog_t = 0.0
		_prog_pos = global_position
	# застрял — сдать назад; два раза за 40 с в одном месте — дорога непроходима, развернуться и ехать обратно по маршруту
	_ai_stuck_win = maxf(_ai_stuck_win - delta, 0.0)
	if _ai_stuck_win <= 0.0:
		_ai_stuck_n = 0
	if absf(speed) < 0.7 and throttle_in > 0.3:
		_ai_stuck_t += delta
		if _ai_stuck_t > 1.6:
			_ai_stuck_t = 0.0
			_ai_stuck_n += 1
			_ai_stuck_win = 40.0
			_reverse_t = 1.8
			if _ai_stuck_n >= 2:
				_ai_stuck_n = 0
				route_dir = -route_dir
				route_i = clampi(route_i + route_dir * 2, 0, route.size() - 1)
	elif absf(speed) > 3.0:
		_ai_stuck_t = 0.0


## Лучи вперёд на уровне капота: три параллельных (ширина машины) и веер ±25°/±50°.
## Возвращает Vector2(сторона объезда: + влево, срочность 0..1). Сторона запоминается на 1.5 с (без «виляния»).
func _ai_avoid(delta: float) -> Vector2:
	var fwd := -global_transform.basis.z
	fwd.y = 0.0
	if fwd.length() < 0.1:
		return Vector2.ZERO
	fwd = fwd.normalized()
	var side_v := fwd.cross(Vector3.UP)  # вправо
	var half_w := model.body_aabb.size.x * 0.5 + 0.2
	var reach := 8.0 + maxf(speed, 0.0) * 1.5
	var o := global_position + Vector3(0, 0.9, 0) + fwd * (model.body_aabb.size.z * 0.5 - 0.3)
	var space := get_world_3d().direct_space_state
	var mask := Game.L_WORLD | Game.L_FENCE
	var ray := func(from: Vector3, dir: Vector3, l: float) -> float:
		var q := PhysicsRayQueryParameters3D.create(from, from + dir * l, mask)
		q.exclude = [get_rid()]
		var h := space.intersect_ray(q)
		return l if h.is_empty() else from.distance_to(h.position)
	var dc: float = ray.call(o, fwd, reach)
	var dl: float = ray.call(o - side_v * half_w, fwd, reach)
	var dr: float = ray.call(o + side_v * half_w, fwd, reach)
	var front := minf(dc, minf(dl, dr))
	_avoid_t -= delta
	if front >= reach:
		if _avoid_t < 0.0:
			_avoid_side = 0.0
		return Vector2.ZERO
	# куда свободнее: веер
	var fl := 0.0
	var fr := 0.0
	for a in [25.0, 50.0]:
		fl += ray.call(o, fwd.rotated(Vector3.UP, deg_to_rad(a)), reach)
		fr += ray.call(o, fwd.rotated(Vector3.UP, deg_to_rad(-a)), reach)
	if _avoid_t <= 0.0 or _avoid_side == 0.0:
		# при равных шансах — в сторону цели (знак руля к маршруту)
		var side := 1.0 if fl > fr else -1.0
		if absf(fl - fr) < 2.0:
			side = signf(_route_ang) if absf(_route_ang) > 0.05 else 1.0
		_avoid_side = side
		_avoid_t = 1.5
	var urg := clampf(1.0 - (front - 2.5) / maxf(reach - 2.5, 1.0), 0.0, 1.0)
	return Vector2(_avoid_side, urg)


## Тревога: остановиться и высадить экипаж.
func _alarm() -> void:
	if not ai or ai_state == 1:
		return
	ai_state = 1
	if _kin:
		_kin = false
		freeze = false


func _dismount(blast := false) -> void:
	var p: Player = Game.player
	var sides := [Vector3(-1.4, 0, -0.6), Vector3(1.4, 0, -0.6), Vector3(-1.4, 0, 0.8), Vector3(1.4, 0, 0.8)]
	var bb := model.body_aabb
	for i in crew.size():
		if blast and i % 2 == 1:
			continue  # при взрыве выживает каждый второй
		var sp: Dictionary = (crew[i] as Dictionary).duplicate()
		var off: Vector3 = sides[i % sides.size()]
		off.x *= bb.size.x * 0.5 + 0.5
		var pos: Vector3 = global_transform * off
		pos.y = Game.level.ground(pos.x, pos.z) + 0.1
		sp.pos = pos
		sp.yaw = global_rotation.y
		sp.route = PackedVector3Array()
		sp.hold = false
		var e: Enemy = Game.main.spawn_enemy(sp)
		if blast:
			e.hp = 40.0
		if p:
			e.alerted(p.global_position)
	crew.clear()
	if blast:
		return
	ai = false
	throttle_in = 0.0
	steer_in = 0.0
	engine_force = 0.0
	_park(false)
	brake = 40.0
