class_name Enemy
extends CharacterBody3D
## Противник: зрение/слух, патруль, бой с укрытиями, процедурная анимация.

enum St { IDLE, PATROL, INVESTIGATE, COMBAT, DEAD }

const HIPS := 0
const SPINE := 1
const CHEST := 2
const HEAD := 3
const L_ARM := 4
const L_FORE := 5
const R_ARM := 6
const R_FORE := 7
const L_THIGH := 8
const L_SHIN := 9
const R_THIGH := 10
const R_SHIN := 11
const GUN := 12

const SIGMA := [0.021, 0.015, 0.0065]
const DAMAGE := [23.0, 26.0, 52.0]
const HEALTH := [100.0, 140.0, 90.0]
const VIEW := [125.0, 135.0, 270.0]
const DIFF_VIEW := [0.8, 1.0, 1.1]
const DIFF_SIGMA := [1.55, 1.0, 0.72]
const DIFF_DMG := [0.6, 1.0, 1.3]
const DIFF_REACT := [1.5, 1.0, 0.7]

var kind := 0
var hp := 100.0
var state: int = St.IDLE
var route := PackedVector3Array()
var route_i := 0
var hold := false
var home := Vector3.ZERO
var home_yaw := 0.0

var skel: Skeleton3D
var pivot: Node3D
var shape: CollisionShape3D
var glint: MeshInstance3D
var on_screen := true
## Дальний солдат рисуется общим MultiMesh (FarCrowd): свой меш скрыт, поза не считается.
var crowd := false
var _posed := false
var _set_done := false   # поза стоящего солдата выставлена и не меняется (см. _pose)
var _set_crouch := -1.0
var shadow_on := true
var _lod_mis: Array[MeshInstance3D] = []

var awareness := 0.0
var alert := false
var sees := false
var see_time := 0.0
var lost_time := 99.0
var last_known := Vector3.ZERO
var think_t := 0.0
var look_t := 0.0
var wait_t := 0.0
var search_t := 0.0
var advance_count := 0

var path := PackedVector3Array()
var path_i := 0
var speed := 1.5
var yaw := 0.0
var target_yaw := 0.0
var aim_pitch := 0.0
var aim_pitch_s := 0.0
var stuck_t := 0.0
var stuck_pos := Vector3.ZERO
var settle := 30

var crouch := 0.0
var want_crouch := false
var cover_i := -1
var cover_t := 0.0
var cover_try_t := 1.0
var peeking := false

var burst := 0
var shot_t := 0.0
var pause_t := 0.4
var mag := 30
var reload_t := 0.0
var react_t := 0.0
var suppress_t := 0.0

var gait := 0.0
var ready_s := 0.0
var flinch := 0.0
var recoil_s := 0.0
var dead_t := 0.0
var fall_sign := 1.0
var fall_roll := 0.0
## Сколько секунд противник ещё отмечен на экране игрока.
var mark_t := 0.0
## Текущая цель (Player или NetAvatar товарища — в сети у хоста).
var tgt = null
## Сеть, клиент: кукла — без ИИ, позиция/поза из снапшотов хоста.
var puppet := false
var _n_from := Vector3.ZERO
var _n_to := Vector3.ZERO
var _n_t := 1.0
var _n_got := false
## Длительность сглаживания — измеренный интервал между снапшотами (на телефоне 30 FPS он плавает).
var _n_dt := 0.1
var _n_ms := 0
## Сеть: номер в Game.enemies (одинаковый у хоста и клиентов), задаёт Main.spawn_enemy.
var net_idx := -1


func setup(sp: Dictionary) -> void:
	kind = int(sp.kind)
	position = sp.pos
	yaw = float(sp.yaw)
	target_yaw = yaw
	home = sp.pos
	home_yaw = yaw
	route = sp.route
	hold = bool(sp.hold)
	hp = HEALTH[kind]
	if Game.difficulty() == 0:
		hp *= 0.85
	if route.size() > 1:
		state = St.PATROL
	think_t = randf() * 0.2
	look_t = randf_range(1.0, 5.0)


func _ready() -> void:
	collision_layer = Game.L_ENEMY
	collision_mask = Game.L_WORLD | Game.L_FENCE
	floor_snap_length = 0.4
	floor_max_angle = deg_to_rad(50.0)
	shape = CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.32
	cap.height = 1.8
	shape.shape = cap
	shape.position.y = 0.9
	add_child(shape)
	pivot = Node3D.new()
	add_child(pivot)
	pivot.rotation.y = yaw
	skel = SoldierRig.make_skeleton()
	pivot.add_child(skel)
	var mat := Mats.soldier(["soldier_a", "soldier_b", "soldier_c"][kind])
	for lod in 2:
		var mi := MeshInstance3D.new()
		mi.mesh = SoldierRig.mesh(kind, lod)
		mi.material_override = mat
		mi.custom_aabb = AABB(Vector3(-1.3, -0.4, -1.3), Vector3(2.6, 2.8, 2.6))
		if lod == 0:
			mi.visibility_range_end = 34.0
			mi.visibility_range_end_margin = 3.0
		else:
			mi.visibility_range_begin = 34.0
			mi.visibility_range_begin_margin = 3.0
			# на большой карте дальние солдаты (за полкилометра — пара пикселей) не стоят вызова отрисовки
			mi.visibility_range_end = 320.0
			# тени рисуются только вблизи, дальнему упрощённому солдату тень не нужна
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		skel.add_child(mi)
		_lod_mis.append(mi)
		# без пути к скелету меш не деформируется (по умолчанию путь пустой) — солдаты стояли «статуями»
		mi.skeleton = NodePath("..")
		mi.skin = SoldierRig.skin(skel)
	var vis := VisibleOnScreenNotifier3D.new()
	vis.aabb = AABB(Vector3(-1.0, 0.0, -1.0), Vector3(2.0, 2.0, 2.0))
	vis.screen_entered.connect(func(): on_screen = true)
	vis.screen_exited.connect(func(): on_screen = false)
	add_child(vis)
	if kind == 2:
		glint = MeshInstance3D.new()
		var q := QuadMesh.new()
		q.size = Vector2(0.7, 0.7)
		glint.mesh = q
		glint.material_override = Mats.sprite("spark", true, true)
		glint.position = Vector3(0, 1.58, 0)
		glint.visible = false
		glint.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(glint)
	_pose(0.0)


func alive() -> bool:
	return state != St.DEAD


func eye_pos() -> Vector3:
	return global_position + Vector3(0, 1.62 - 0.55 * crouch, 0)


# ------------------------------------------------------------------ восприятие
## Видна ли цель: -1 — вне поля зрения (луч не пускали), 0 — закрыта, 1 — видна.
func _can_see(p) -> int:
	var eye := eye_pos()
	var tp: Vector3 = p.aim_point()
	var to := tp - eye
	var dist := to.length()
	if dist >= VIEW[kind] * DIFF_VIEW[Game.difficulty()]:
		return -1
	var fwd := Vector3(-sin(yaw), 0, -cos(yaw))
	var flat := Vector3(to.x, 0, to.z)
	var ang := fwd.angle_to(flat) if flat.length() > 0.01 else 0.0
	var half := deg_to_rad(105.0 if (state == St.COMBAT or alert) else 62.0)
	if ang >= half and dist >= 3.5:
		return -1
	var q := PhysicsRayQueryParameters3D.create(eye, tp, Game.L_WORLD)
	if p.vehicle:
		q.exclude = [p.vehicle.get_rid()]
	return 1 if get_world_3d().direct_space_state.intersect_ray(q).is_empty() else 0


## Выбор цели: одиночка — единственный игрок; в сети — ближайший видимый (не больше двух лучей), иначе прежний/ближайший живой.
func _choose_target():
	var ts: Array = Game.targets
	if ts.size() == 1:
		var p0 = ts[0]
		if not is_instance_valid(p0) or p0.dead:
			return null
		sees = _can_see(p0) == 1
		return p0
	var cand: Array = []
	for t in ts:
		if is_instance_valid(t) and not t.dead:
			cand.append(t)
	if cand.is_empty():
		return null
	var gp := global_position
	cand.sort_custom(func(a, b): return gp.distance_squared_to(a.global_position) < gp.distance_squared_to(b.global_position))
	var rays := 0
	for t in cand:
		var r := _can_see(t)
		if r == 1:
			sees = true
			return t
		if r == 0:
			rays += 1
			if rays >= 2:
				break
	if tgt != null and is_instance_valid(tgt) and not tgt.dead:
		return tgt
	return cand[0]


func _perceive(dt: float) -> void:
	var was := sees
	sees = false
	var p = _choose_target()
	if p == null:
		return
	tgt = p
	var dist: float = (p.aim_point() - eye_pos()).length()
	if sees:
		last_known = p.global_position
		if state == St.COMBAT:
			if not was and lost_time > 1.0:
				react_t = maxf(react_t, _reaction(dist) * 0.6)
			lost_time = 0.0
			awareness = 1.0
		else:
			var rate := 1.0 / clampf(dist / 32.0, 0.25, 5.0)
			if p.crouching:
				rate *= 0.6
			if p.sprinting:
				rate *= 1.5
			if p.fired_recently():
				rate *= 3.0
			if alert:
				rate *= 1.6
			elif dist > 70.0 and not p.fired_recently():
				rate *= 0.35
			awareness += rate * dt
			if awareness >= 1.0:
				_enter_combat(true, dist)
	else:
		lost_time += dt
		if state != St.COMBAT:
			awareness = maxf(0.0, awareness - dt * 0.2)


func _reaction(dist: float) -> float:
	var base := randf_range(0.45, 0.9) + dist / 220.0
	if kind == 2:
		base += 0.5
	return base * DIFF_REACT[Game.difficulty()]


func _enter_combat(shout: bool, dist := 50.0) -> void:
	if state == St.DEAD:
		return
	var was_combat := state == St.COMBAT
	state = St.COMBAT
	alert = true
	awareness = 1.0
	advance_count = 0
	if not was_combat:
		react_t = _reaction(dist)
		pause_t = 0.0
		path = PackedVector3Array()
	if shout:
		for e in Game.enemies:
			if e != self and is_instance_valid(e) and e.alive() and e.global_position.distance_to(global_position) < 30.0:
				e.alerted(last_known)


func alerted(pos: Vector3) -> void:
	if state == St.DEAD or state == St.COMBAT:
		return
	last_known = pos
	lost_time = 1.5
	_enter_combat(false)


func hear(pos: Vector3, radius: float, investigate := true) -> void:
	if state == St.DEAD or state == St.COMBAT:
		return
	var d := global_position.distance_to(pos)
	if d > radius:
		return
	alert = true
	awareness = maxf(awareness, 0.55)
	# чем дальше, тем хуже понимают, откуда стреляли
	var err := d * 0.2
	last_known = pos + Vector3(randf_range(-err, err), 0, randf_range(-err, err))
	state = St.INVESTIGATE
	search_t = 0.0
	target_yaw = atan2(-(pos.x - global_position.x), -(pos.z - global_position.z))
	if investigate and not hold and d < 90.0:
		# осторожно, шагом, а не бегом
		_go(last_known, 2.2, true)
	else:
		# остальные — оборона на месте: пригнуться и смотреть в сторону звука
		path = PackedVector3Array()
		want_crouch = kind != 2


func suppressed(from: Vector3) -> void:
	if state == St.DEAD:
		return
	suppress_t = 1.6
	if state != St.COMBAT:
		last_known = from
		lost_time = 1.5
		_enter_combat(true)


func _calm() -> void:
	Game.pushers.erase(self)
	_release_cover()
	state = St.PATROL if route.size() > 1 else St.IDLE
	awareness = 0.3
	want_crouch = false
	if state == St.IDLE and not hold:
		_go(home, 1.6, true)
	target_yaw = home_yaw


func _exit_tree() -> void:
	_release_cover()  # бот убран из мира (мягкий перезапуск) — укрытие свободно


func _release_cover() -> void:
	if cover_i >= 0 and is_instance_valid(Game.level):
		Game.level.cover_claims.erase(cover_i)
		cover_i = -1
	peeking = false


# ------------------------------------------------------------------ решения
func _think(dt: float) -> void:
	match state:
		St.IDLE:
			look_t -= dt
			if look_t <= 0.0:
				look_t = randf_range(3.0, 7.0)
				target_yaw = home_yaw + randf_range(-0.7, 0.7)
		St.PATROL:
			if path.is_empty():
				wait_t -= dt
				if wait_t <= 0.0:
					route_i = (route_i + 1) % route.size()
					_go(route[route_i], 1.5)
					wait_t = randf_range(1.0, 3.5)
		St.INVESTIGATE:
			search_t += dt
			if path.is_empty():
				look_t -= dt
				if look_t <= 0.0:
					look_t = 1.6
					target_yaw += randf_range(-1.5, 1.5)
			if search_t > 16.0:
				_calm()
		St.COMBAT:
			_think_combat(dt)


func _at_cover() -> bool:
	return cover_i >= 0 and path.is_empty()


func _think_combat(dt: float) -> void:
	var p = tgt
	if p == null or not is_instance_valid(p) or p.dead:
		_calm()
		return
	if sees:
		see_time += dt
		if not hold and cover_i < 0:
			cover_try_t -= dt
			if cover_try_t <= 0.0:
				cover_try_t = randf_range(2.0, 4.5)
				if (suppress_t > 0.0 or randf() < 0.65) and _pick_cover() == 1:
					cover_try_t = randf_range(0.5, 1.0)
	else:
		see_time = 0.0
		var hidden := _at_cover() and not peeking
		if not hold and not hidden and lost_time > 2.5 and path.is_empty():
			_release_cover()
			# в атаку идут не больше двух одновременно на каждого игрока; остальные ждут в укрытии и прикрывают
			var pushing: bool = Game.pushers.has(self)
			var free_slot: bool = pushing or Game.pushers_on(tgt) < 2
			if advance_count < 3 and free_slot and global_position.distance_to(last_known) > 4.0:
				if _go(last_known + Vector3(randf_range(-3, 3), 0, randf_range(-3, 3)), 4.2):
					advance_count += 1
					Game.pushers[self] = true
			elif free_slot:
				Game.pushers.erase(self)
				_go(last_known + Vector3(randf_range(-12, 12), 0, randf_range(-12, 12)), 2.6)
			elif cover_i < 0:
				# ждущий без укрытия раньше искал его каждые 0.18 с (до 20 лучей за раз) — теперь раз в 2–4.5 с
				cover_try_t -= dt
				if cover_try_t <= 0.0:
					cover_try_t = randf_range(2.0, 4.5)
					if _pick_cover() == 1:
						cover_try_t = randf_range(0.5, 1.0)
		if lost_time > 30.0:
			_calm()
			return
	if _at_cover():
		cover_t -= dt
		if cover_t <= 0.0:
			peeking = not peeking
			cover_t = randf_range(1.8, 3.2) if peeking else randf_range(0.9, 2.0)
		want_crouch = not peeking
		if lost_time > 9.0:
			_release_cover()
			want_crouch = false
	else:
		want_crouch = suppress_t > 0.0 and path.is_empty() and kind != 2


## 0 — подходящего укрытия нет (или до него не дойти), 1 — путь не получен (лимит запросов, пауза) — повторить скоро,
## 2 — бот идёт в укрытие.
func _pick_cover() -> int:
	var pts: PackedVector3Array = Game.level.cover_points
	var p = tgt
	if p == null or not is_instance_valid(p):
		return 0
	var eye: Vector3 = p.aim_point()
	var space := get_world_3d().direct_space_state
	var best := -1
	var best_score := -1e9
	var checked := 0
	for i in Game.level.cover_near(global_position, 16.0):
		var c := pts[i]
		var d := c.distance_to(global_position)
		if d > 16.0 or absf(c.y - global_position.y) > 2.0 or Game.level.cover_claims.has(i):
			continue
		var dp: float = c.distance_to(p.global_position)
		if dp < 8.0:
			continue
		checked += 1
		if checked > 10:
			break
		var low := PhysicsRayQueryParameters3D.create(c + Vector3(0, 0.95, 0), eye, Game.L_WORLD)
		if space.intersect_ray(low).is_empty():
			continue
		var score := -d - absf(dp - 35.0) * 0.1
		var high := PhysicsRayQueryParameters3D.create(c + Vector3(0, 1.62, 0), eye, Game.L_WORLD)
		if space.intersect_ray(high).is_empty():
			score += 8.0
		if score > best_score:
			best = i
			best_score = score
	if best < 0:
		return 0
	if not _go(pts[best], 4.4):
		# быстрый повтор — только если упёрлись в лимит запросов за кадр (не в паузу после неудачи/недостижимость)
		return 1 if _go_cool <= 0.0 else 0
	# путь к ближайшей достижимой точке (укрытие за обрывом/стеной с долгим обходом) — не укрытие
	var end := path[path.size() - 1]
	if Vector2(end.x - pts[best].x, end.z - pts[best].z).length() > 1.5 or absf(end.y - pts[best].y) > 1.5:
		path = PackedVector3Array()
		return 0
	Game.pushers.erase(self)
	cover_i = best
	Game.level.cover_claims[best] = true
	peeking = false
	cover_t = 0.8
	return 2


## Запросы пути — главный пожиратель процессора в бою (замер 2.0: до 13 мс/кадр на ПК, одиночный запрос 7–25 мс,
## на телефоне это пики физики 30–40 мс). Поэтому: не больше NAV_PER_TICK запросов на физический кадр на всех,
## после неудачи пауза, а поиск ограничен по числу полигонов и дальности — недостижимая цель (игрок на крыше,
## в машине, за обрывом) больше не перебирает всю сетку карты, а даёт путь к ближайшей достижимой точке.
const NAV_PER_TICK := 2
static var _nav_frame := -1
static var _nav_left := 0
static var _nav_q: NavigationPathQueryParameters3D
static var _nav_r: NavigationPathQueryResult3D
var _go_cool := 0.0


## Путь по сетке навигации (используется и в --navbench). Сервер ищет ближайший полигон к началу и концу пути
## перебором полигонов ВСЕХ включённых регионов (Долина — 134 тыс., ~5 мс на ПК на любой, даже 10-метровый путь),
## поэтому для путей до NAV_NEAR м включаются только регионы (куски по ~80 м, Level.NAV_SPLIT) рядом с отрезком:
## ~0.4 мс. Длинные пути (редкие) — по всей карте, иначе обход (серпантин Перевала) не найти.
## Ограничения path_search_max_polygons/distance не используются: при срабатывании движок пишет ошибку
## «It's not expect to not find the most reachable polygons», а длинному пути они не помогают.
const NAV_NEAR := 120.0


static func nav_path(map: RID, from: Vector3, to: Vector3) -> PackedVector3Array:
	if _nav_q == null:
		_nav_q = NavigationPathQueryParameters3D.new()
		_nav_r = NavigationPathQueryResult3D.new()
		# простые точки без метаданных — меньше работы и памяти
		_nav_q.metadata_flags = NavigationPathQueryParameters3D.PATH_METADATA_INCLUDE_NONE
	_nav_q.map = map
	_nav_q.start_position = from
	_nav_q.target_position = to
	var dist := from.distance_to(to)
	if dist <= NAV_NEAR:
		_nav_q.included_regions = _regions_near(map, from, to, maxf(30.0, dist * 0.5))
	else:
		_nav_q.included_regions = []
	NavigationServer3D.query_path(_nav_q, _nav_r)
	return _nav_r.path


static var _reg_iter := -1
static var _reg_map := RID()
static var _reg_rids: Array[RID] = []
static var _reg_bounds: Array[AABB] = []


static func _regions_near(map: RID, a: Vector3, b: Vector3, margin: float) -> Array[RID]:
	var it := NavigationServer3D.map_get_iteration_id(map)
	if it != _reg_iter or map != _reg_map:
		_reg_iter = it
		_reg_map = map
		_reg_rids.clear()
		_reg_bounds.clear()
		for r in NavigationServer3D.map_get_regions(map):
			_reg_rids.append(r)
			_reg_bounds.append(NavigationServer3D.region_get_bounds(r))
	var box := AABB(a, Vector3.ZERO).expand(b).grow(margin)
	box.position.y = -1.0e5
	box.size.y = 2.0e5
	var out: Array[RID] = []
	for i in _reg_rids.size():
		if _reg_bounds[i].intersects(box):
			out.append(_reg_rids[i])
	return out


func _go(target: Vector3, spd: float, force := false) -> bool:
	if hold or not Game.level.nav_ready:
		return false
	if _go_cool > 0.0 and not force:
		return false
	var f := Engine.get_physics_frames()
	if f != _nav_frame:
		_nav_frame = f
		_nav_left = NAV_PER_TICK
	if _nav_left <= 0 and not force:
		# лимит на этот кадр исчерпан — попробуем при следующем «думании» (через 0.18–0.5 с)
		return false
	_nav_left -= 1
	var map := get_world_3d().navigation_map
	var t0 := Time.get_ticks_usec()
	var pts := nav_path(map, global_position, target)
	Prof.add(Prof.NAV, Time.get_ticks_usec() - t0)
	if pts.size() < 2 or pts[pts.size() - 1].distance_squared_to(global_position) < 0.36:
		path = PackedVector3Array()
		# цель недостижима — не долбить сервер навигации каждые 0.18 с
		_go_cool = randf_range(1.2, 2.2)
		return false
	path = pts
	path_i = 1
	speed = spd
	stuck_t = 0.0
	stuck_pos = global_position
	return true


# ------------------------------------------------------------------ стрельба
func _fire_logic(delta: float) -> void:
	if reload_t > 0.0:
		reload_t -= delta
		return
	if not sees or react_t > 0.0:
		return
	shot_t -= delta
	if burst > 0:
		if shot_t <= 0.0:
			_shoot()
			burst -= 1
			shot_t = 0.105
			if burst == 0:
				pause_t = randf_range(2.2, 3.6) if kind == 2 else randf_range(0.6, 1.5)
	else:
		pause_t -= delta
		if pause_t <= 0.0:
			burst = 1 if kind == 2 else randi_range(2, 4)


func muzzle_pos() -> Vector3:
	return skel.global_transform * (skel.get_bone_global_pose(GUN) * SoldierRig.MUZZLE)


func _shoot() -> void:
	var p = tgt
	if p == null or not is_instance_valid(p):
		return
	var muzzle := muzzle_pos()
	var bullet_speed := 820.0 if kind == 2 else 715.0
	var target: Vector3 = p.aim_point()
	var dist := muzzle.distance_to(target)
	var t := dist / bullet_speed
	target += p.velocity * t * 0.7
	target.y += 0.5 * 9.81 * t * t
	var d := Game.difficulty()
	var sigma: float = SIGMA[kind] * DIFF_SIGMA[d]
	sigma *= 1.0 + 1.7 * exp(-see_time / 1.3)
	if suppress_t > 0.0:
		sigma *= 1.6
	if not path.is_empty():
		sigma *= 1.5
	sigma *= 1.0 + clampf(p.velocity.length() / 6.0, 0.0, 1.0) * 0.7
	var dir := (target - muzzle).normalized()
	var side := dir.cross(Vector3.UP).normalized()
	var up := side.cross(dir)
	dir = (dir + side * randfn(0.0, sigma) + up * randfn(0.0, sigma * 0.8)).normalized()
	var tracer := randi() % 3 == 0
	Game.ballistics.fire(muzzle, dir, bullet_speed, DAMAGE[kind] * DIFF_DMG[d], self, false, tracer, muzzle, 0.3)
	Game.fx.flash(muzzle + dir * 0.12)
	Sfx.gunshot("shot_enemy", muzzle, Game.player.global_position, 2.0 if kind == 2 else 0.0)
	if Net.online:
		Net.enemy_shot(self, muzzle, dir, DAMAGE[kind] * DIFF_DMG[d], tracer)
	recoil_s = 1.0
	mark_t = maxf(mark_t, 5.0)
	mag -= 1
	if mag <= 0:
		mag = 5 if kind == 2 else 30
		reload_t = 2.6


# ------------------------------------------------------------------ движение
func _physics_process(delta: float) -> void:
	if state == St.DEAD:
		return
	if puppet:
		_puppet_step(delta)
		return
	var t0 := Time.get_ticks_usec()
	_phys(delta)
	Prof.add(Prof.AI, Time.get_ticks_usec() - t0)


## Прореживание по дистанции (замер 2.0: ~125 ботов Долины — половина времени скриптов в бою):
## дальше KIN_D от игрока бот идёт по пути без move_and_slide (кинематически, высота — по пути/рельефу);
## не в бою дальше THIN_D обновляется раз в 2 физических кадра, дальше 150 м — раз в 4 (накопленный dt).
const KIN_D := 45.0
const THIN_D := 60.0
var _kin := false
var _tick_acc := 0.0


func _phys(delta: float) -> void:
	if Game.player == null:
		return
	var d2 := Game.nearest_target_d2(global_position)
	if state != St.COMBAT and d2 > THIN_D * THIN_D:
		_tick_acc += delta
		var every := 4 if d2 > 22500.0 else 2
		if (Engine.get_physics_frames() + _pose_phase) % every != 0:
			return
		delta = _tick_acc
	_tick_acc = 0.0
	# гистерезис, чтобы бот на границе не переключался туда-сюда
	var kin := d2 > (KIN_D - 3.0) * (KIN_D - 3.0) if _kin else d2 > (KIN_D + 3.0) * (KIN_D + 3.0)
	if kin != _kin:
		_kin = kin
		if not kin:
			# вернулся в зону физики: пусть move_and_slide найдёт пол
			settle = maxi(settle, 6)
			velocity.y = 0.0
	think_t -= delta
	if think_t <= 0.0:
		var far: bool = state != St.COMBAT and d2 > 28900.0  # 170 м
		_far = state != St.COMBAT and d2 > 22500.0
		var interval := 0.5 if far else 0.18
		think_t = interval
		var t0 := Time.get_ticks_usec()
		_perceive(interval)
		Prof.add(Prof.SEE, Time.get_ticks_usec() - t0)
		_think(interval)
	suppress_t = maxf(0.0, suppress_t - delta)
	_go_cool = maxf(0.0, _go_cool - delta)
	react_t = maxf(0.0, react_t - delta)
	if state == St.COMBAT:
		_fire_logic(delta)
	elif _far and path.is_empty() and settle <= 0 and absf(velocity.x) + absf(velocity.z) < 0.02:
		# дальний бот стоит на месте (не в тревоге): без физики движения, только поворот
		_turn(delta)
		return
	_move(delta, tgt)


func _turn(delta: float) -> void:
	if absf(angle_difference(yaw, target_yaw)) < 0.0005:
		return
	yaw = lerp_angle(yaw, target_yaw, minf(1.0, delta * 7.0))
	# поворот узла двигает скелет и оба меша (обновление в сервере отрисовки) — только когда угол изменился
	pivot.rotation.y = yaw


func _move(delta: float, p) -> void:
	var moving := false
	if not path.is_empty() and not hold:
		var to := path[path_i] - global_position
		to.y = 0.0
		if to.length() < 0.5:
			path_i += 1
			if path_i >= path.size():
				path = PackedVector3Array()
		else:
			var dir := to.normalized()
			velocity.x = move_toward(velocity.x, dir.x * speed, 22.0 * delta)
			velocity.z = move_toward(velocity.z, dir.z * speed, 22.0 * delta)
			moving = true
			if not (state == St.COMBAT and sees):
				target_yaw = atan2(-dir.x, -dir.z)
			if not _kin:
				stuck_t += delta
				if stuck_t > 1.5:
					if global_position.distance_to(stuck_pos) < 0.4:
						path = PackedVector3Array()
					stuck_t = 0.0
					stuck_pos = global_position
	if not moving:
		velocity.x = move_toward(velocity.x, 0.0, 25.0 * delta)
		velocity.z = move_toward(velocity.z, 0.0, 25.0 * delta)
	if _kin:
		if moving:
			_move_kin(delta)
	else:
		if is_on_floor():
			velocity.y = 0.0
		else:
			velocity.y -= 12.0 * delta
		if moving or settle > 0 or not is_on_floor() or absf(velocity.x) + absf(velocity.z) > 0.02:
			var t0 := Time.get_ticks_usec()
			move_and_slide()
			Prof.add(Prof.MOVE, Time.get_ticks_usec() - t0)
			settle -= 1
	aim_pitch = 0.0
	if state == St.COMBAT and sees and p != null and is_instance_valid(p):
		var tp: Vector3 = p.aim_point()
		var d := tp - eye_pos()
		target_yaw = atan2(-d.x, -d.z)
		aim_pitch = atan2(d.y, Vector2(d.x, d.z).length())
	_turn(delta)


## Шаг без физики (дальний бот): путь с сетки навигации уже обходит стены, столкновения вдали не нужны.
## Высота: на открытой земле — по рельефу (Level.ground), на постройках (путь заметно выше рельефа) — по пути.
func _move_kin(delta: float) -> void:
	velocity.y = 0.0
	var np := global_position + Vector3(velocity.x, 0.0, velocity.z) * delta
	var a := path[maxi(0, path_i - 1)]
	var b := path[path_i]
	var ab := Vector2(b.x - a.x, b.z - a.z)
	var t := 0.0
	if ab.length_squared() > 0.0001:
		t = clampf(Vector2(np.x - a.x, np.z - a.z).dot(ab) / ab.length_squared(), 0.0, 1.0)
	var py := lerpf(a.y, b.y, t)
	var gy: float = Game.level.ground(np.x, np.z)
	np.y = gy if py - gy < 1.0 else py
	global_position = np


# ------------------------------------------------------------------ урон
func take_hit(dmg: float, pos: Vector3, dir: Vector3, origin: Vector3) -> Dictionary:
	if state == St.DEAD:
		return {}
	if puppet:
		flinch = 1.0
		Game.fx.impact(pos, -dir, "body", dir)
		return {}
	var head: Vector3 = skel.global_transform * (skel.get_bone_global_pose(HEAD) * Vector3(0, 0.15, 0))
	var rel := head - pos
	var along := rel.dot(dir)
	var miss := (rel - dir * along).length()
	var zone := "body"
	var mult := 1.0
	if miss < 0.15 and along > -0.25 and along < 0.7:
		zone = "head"
		mult = 4.0
	else:
		var h := 1.8 - 0.55 * crouch
		var ry := pos.y - global_position.y
		if ry < h * 0.45:
			zone = "legs"
			mult = 0.6
		elif ry < h * 0.62:
			mult = 0.9
	hp -= dmg * mult
	flinch = 1.0
	mark_t = maxf(mark_t, 8.0)
	Game.fx.impact(pos, -dir, "body", dir)
	var killed := hp <= 0.0
	if killed:
		_die(dir)
	else:
		suppress_t = 1.8
		if state != St.COMBAT:
			last_known = origin
			lost_time = 1.5
			_enter_combat(true)
	return {"zone": zone, "killed": killed}


func take_blast(dmg: float, from: Vector3) -> bool:
	if state == St.DEAD or puppet:
		return false
	hp -= dmg
	if hp <= 0.0:
		_die((global_position - from).normalized())
		return true
	suppressed(from)
	return false


func _die(dir: Vector3) -> void:
	if Net.online and not puppet:
		Net.enemy_died(self, dir)
	state = St.DEAD
	Game.pushers.erase(self)
	_release_cover()
	collision_layer = 0
	shape.set_deferred("disabled", true)
	if glint:
		glint.visible = false
	var local := Basis(Vector3.UP, -yaw) * dir
	fall_sign = 1.0 if local.z > 0.0 else -1.0
	fall_roll = randf_range(-0.35, 0.35)
	dead_t = 0.0
	mark_t = 0.0
	if Game.mission:
		Game.mission.drop_ammo(global_position)
	var cold := Mats.soldier_cold(["soldier_a", "soldier_b", "soldier_c"][kind])
	for n in skel.get_children():
		if n is MeshInstance3D:
			(n as MeshInstance3D).material_override = cold
	Sfx.play_at("hit_body", global_position + Vector3(0, 1, 0), -4.0, randf_range(0.8, 1.0), 6.0, 60.0)


# ------------------------------------------------------------------ анимация
func _process(delta: float) -> void:
	var t0 := Time.get_ticks_usec()
	_anim(delta)
	Prof.add(Prof.POSE, Time.get_ticks_usec() - t0)


func _anim(delta: float) -> void:
	if state == St.DEAD:
		if dead_t < 1.0:
			dead_t += delta
			var k := clampf(dead_t / 0.55, 0.0, 1.0)
			var e := k * k
			pivot.rotation.x = fall_sign * e * 1.5
			pivot.rotation.z = fall_roll * e
			pivot.position.y = e * 0.14
			crouch = move_toward(crouch, 0.0, delta * 3.0)
			_pose(delta, e)
			if dead_t >= 1.0:
				set_process(false)
				set_physics_process(false)
		return
	if _far and state != St.COMBAT:
		# дальше 150 м, не в тревоге: визуальная часть раз в 3 кадра (накопленный dt)
		_far_acc += delta
		if (Engine.get_process_frames() + _pose_phase) % 3 != 0:
			return
		delta = _far_acc
		_far_acc = 0.0
	mark_t = maxf(0.0, mark_t - delta)
	crouch = move_toward(crouch, 1.0 if want_crouch else 0.0, delta * 4.5)
	var cap := shape.shape as CapsuleShape3D
	var hgt := 1.8 - 0.55 * crouch
	if absf(cap.height - hgt) > 0.02:
		cap.height = hgt
		shape.position.y = hgt * 0.5
	if glint:
		glint.visible = state == St.COMBAT and sees and react_t <= 0.4
		if glint.visible:
			var s := 0.6 + 0.4 * sin(Time.get_ticks_msec() * 0.02)
			glint.scale = Vector3(s, s, s)
	if on_screen and not Game.no_pose and not crowd:
		# анимация скелета в GDScript дорогая для слабого процессора: дальних солдат обновляем реже
		_pose_acc += delta
		var step := 1
		var cam := get_viewport().get_camera_3d()
		if cam:
			var d2 := global_position.distance_squared_to(cam.global_position)
			step = 1 if d2 < 900.0 else (2 if d2 < 4900.0 else 4)
		if (Engine.get_process_frames() + _pose_phase) % step == 0:
			_pose(_pose_acc)
			_pose_acc = 0.0


var _pose_acc := 0.0
var _far := false  # дальше 150 м и не в бою: прореженная обработка
var _far_acc := 0.0
var _pose_phase := randi() % 4


func set_crowd(on: bool) -> void:
	crowd = on
	for mi in _lod_mis:
		mi.visible = not on
	if not on:
		_pose_acc = 0.0
		_pose(0.0)


func _pose(delta: float, limp := 0.0) -> void:
	_posed = true
	var sp := Vector2(velocity.x, velocity.z).length()
	# Стоящий солдат без изменений (постовые — большинство): поза уже выставлена, не трогаем кости —
	# каждая запись кости заставляет движок пересчитать весь скелет и заново отправить скин.
	var want_r := 1.0 if state == St.COMBAT else (0.4 if state == St.INVESTIGATE else 0.0)
	var settled := limp == 0.0 and delta > 0.0 and sp < 0.02 and flinch <= 0.0 and recoil_s <= 0.0 \
		and absf(crouch - _set_crouch) < 0.002 and absf(aim_pitch_s - aim_pitch) < 0.003 and absf(ready_s - want_r) < 0.003
	if settled and _set_done:
		return
	_set_done = settled
	_set_crouch = crouch
	var mv := clampf(sp / 0.6, 0.0, 1.0) * (1.0 - limp)
	var prev_c := cos(gait)
	var freq := 3.5 + sp * 2.1
	gait += delta * freq * mv
	var s := sin(gait)
	var co := cos(gait)
	# шаг — в момент постановки пятки (нога в крайнем положении)
	if mv > 0.5 and prev_c * co < 0.0 and Game.player and global_position.distance_to(Game.player.global_position) < 28.0:
		var sq := PhysicsRayQueryParameters3D.create(global_position + Vector3(0, 0.3, 0), global_position - Vector3(0, 0.5, 0), Game.L_WORLD)
		var sh := get_world_3d().direct_space_state.intersect_ray(sq)
		var surf: String = str(sh.collider.get_meta("surf", "dirt")) if not sh.is_empty() else "dirt"
		Sfx.step(surf != "dirt", global_position, -12.0, false, surf)
	var run := clampf(sp / 4.4, 0.0, 1.0)
	var c := crouch
	# размах бедра из скорости и частоты: длина шага = скорость / шагов в секунду — ступни не «скользят»
	var step_len := sp / maxf(0.6, freq / TAU * 2.0)
	var amp := clampf(asin(clampf(step_len * 0.5 / 0.88, 0.0, 0.95)), 0.0, 0.8) * mv * (1.0 - 0.3 * c)
	aim_pitch_s = lerpf(aim_pitch_s, aim_pitch, minf(1.0, delta * 8.0))
	var want_ready := 1.0 if state == St.COMBAT else (0.4 if state == St.INVESTIGATE else 0.0)
	ready_s = lerpf(ready_s, want_ready * (1.0 - limp), minf(1.0, delta * 6.0)) if delta > 0.0 else want_ready
	flinch = maxf(0.0, flinch - delta * 5.0)
	recoil_s = maxf(0.0, recoil_s - delta * 12.0)
	var lean := -(0.1 * run + 0.22 * c)
	# таз: подъём в середине опоры, смещение и наклон к опорной ноге, поворот вслед за выносимой ногой
	var bob := (0.016 + 0.026 * run) * absf(co) * mv
	var sway_x := 0.02 * co * (1.0 - 0.6 * run) * mv
	skel.set_bone_pose_position(HIPS, Vector3(sway_x, 0.95 - 0.36 * c + bob - 0.012 * mv, 0))
	skel.set_bone_pose_rotation(HIPS, Quaternion(Vector3.UP, -0.09 * s * mv) * Quaternion(Vector3.BACK, 0.045 * co * mv))
	# корпус компенсирует поворот таза, чтобы оружие не «гуляло»
	skel.set_bone_pose_rotation(SPINE, Quaternion(Vector3.RIGHT, lean + aim_pitch_s * 0.35 - limp * 0.15) * Quaternion(Vector3.UP, 0.07 * s * mv) * Quaternion(Vector3.BACK, -0.04 * co * mv))
	skel.set_bone_pose_rotation(CHEST, Quaternion(Vector3.RIGHT, aim_pitch_s * 0.5 - lean * 0.6) * Quaternion(Vector3.UP, flinch * 0.35 + 0.02 * s * mv))
	skel.set_bone_pose_rotation(HEAD, Quaternion(Vector3.RIGHT, aim_pitch_s * 0.15 - lean * 0.4 + limp * 0.4 - bob * 0.6))
	# бедро: быстрый вынос вперёд, плавный отвод назад
	var asym := 0.12 * sin(2.0 * gait) * amp
	skel.set_bone_pose_rotation(L_THIGH, Quaternion(Vector3.RIGHT, s * amp + asym + 1.15 * c + limp * 0.25))
	skel.set_bone_pose_rotation(R_THIGH, Quaternion(Vector3.RIGHT, -s * amp + asym + 1.15 * c - limp * 0.1))
	# колено: сгибается при переносе ноги вперёд + небольшая амортизация сразу после постановки
	var knee := (0.6 + 0.8 * run) * mv
	var absorb := (0.14 + 0.1 * run) * mv
	var l_knee := knee * pow(maxf(0.0, co), 1.3) + absorb * maxf(0.0, s) * maxf(0.0, -co)
	var r_knee := knee * pow(maxf(0.0, -co), 1.3) + absorb * maxf(0.0, -s) * maxf(0.0, co)
	skel.set_bone_pose_rotation(L_SHIN, Quaternion(Vector3.RIGHT, -l_knee - 1.9 * c - limp * 0.5))
	skel.set_bone_pose_rotation(R_SHIN, Quaternion(Vector3.RIGHT, -r_knee - 1.9 * c - limp * 0.2))
	var gun_pos := Vector3(0.1, -0.02, -0.2).lerp(Vector3(0.13, 0.13, -0.2), ready_s)
	gun_pos.z += recoil_s * 0.03
	gun_pos.y += bob * 0.35
	var gun_rot := Quaternion(Vector3.RIGHT, lerpf(-0.75, 0.0, ready_s) - limp * 0.6) * Quaternion(Vector3.UP, lerpf(0.5, 0.0, ready_s))
	skel.set_bone_pose_position(GUN, gun_pos)
	skel.set_bone_pose_rotation(GUN, gun_rot)
	var rt := gun_pos + gun_rot * Vector3(0.0, -0.06, 0.07)
	var lt := gun_pos + gun_rot * Vector3(0.0, -0.03, -0.24)
	SoldierRig.arm_ik(skel, R_ARM, R_FORE, Vector3(0.21, 0.22, 0), rt, Vector3(0.7, -0.7, 0.3))
	SoldierRig.arm_ik(skel, L_ARM, L_FORE, Vector3(-0.21, 0.22, 0), lt, Vector3(-0.6, -0.8, 0.1))


# ------------------------------------------------------------------ сеть (кукла у клиента)
## Снапшот хоста: позиция, поворот, наклон оружия, флаги (биты 0-1 состояние, 2 присед, 3 блик/видит).
func net_apply(pos: Vector3, yaw_: float, pitch: float, f: int) -> void:
	if state == St.DEAD:
		return
	if not _n_got or pos.distance_squared_to(global_position) > 64.0:
		global_position = pos
		_n_from = pos
		reset_physics_interpolation()
	else:
		_n_from = global_position
	_n_got = true
	_n_to = pos
	_n_t = 0.0
	var now := Time.get_ticks_msec()
	if _n_ms > 0:
		_n_dt = clampf((now - _n_ms) / 1000.0, 0.05, 0.35)
	_n_ms = now
	target_yaw = yaw_
	aim_pitch = pitch
	var st := f & 3
	state = St.COMBAT if st == 2 else (St.INVESTIGATE if st == 1 else St.IDLE)
	want_crouch = f & 4 != 0
	sees = f & 8 != 0
	react_t = 0.0


func _puppet_step(delta: float) -> void:
	if Game.player:
		_far = state != St.COMBAT and global_position.distance_squared_to(Game.player.global_position) > 22500.0
	if _n_t < 1.0:
		_n_t = minf(1.0, _n_t + delta / _n_dt)
		var np := _n_from.lerp(_n_to, _n_t)
		velocity = (np - global_position) / maxf(delta, 0.001)
		global_position = np
	else:
		velocity = Vector3.ZERO
	_turn(delta)


## Смерть по сообщению хоста.
func net_die(dir: Vector3) -> void:
	if state != St.DEAD:
		_die(dir)
