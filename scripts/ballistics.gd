class_name Ballistics
extends Node3D
## Пули как снаряды: скорость, гравитация, сопротивление воздуха, пробитие тонких преград.

class Bullet:
	var pos: Vector3
	var vel: Vector3
	var dmg: float
	var shooter: Node
	var from_player: bool
	var origin: Vector3
	var life := 0.0
	var drag := 0.25
	var pen := 1
	var whizzed := false
	## Сеть: копия чужой пули только для вида (трассер, попадания) — урона не наносит.
	var visual := false
	var tracer: MeshInstance3D
	var tracer_off := Vector3.ZERO
	var travelled := 0.0

const GRAVITY := 9.81

var bullets: Array[Bullet] = []
var _tracers: Array[MeshInstance3D] = []
var _query := PhysicsRayQueryParameters3D.new()


func _ready() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_ON
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.035, 0.035, 7.0)
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.78, 0.35)
	mat.blend_mode = BaseMaterial3D.BLEND_MODE_ADD
	mat.disable_receive_shadows = true
	for i in 16:
		var t := MeshInstance3D.new()
		t.mesh = mesh
		t.material_override = mat
		t.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		t.visible = false
		add_child(t)
		_tracers.append(t)


func fire(origin: Vector3, dir: Vector3, speed: float, dmg: float, shooter: Node, from_player: bool,
		tracer := false, visual_origin := Vector3.INF, drag := 0.25, visual := false) -> void:
	var b := Bullet.new()
	b.visual = visual
	b.pos = origin
	b.origin = origin
	b.vel = dir * speed
	b.dmg = dmg
	b.shooter = shooter
	b.from_player = from_player
	b.drag = drag
	if tracer:
		for t in _tracers:
			if not t.visible:
				b.tracer = t
				b.tracer_off = (visual_origin - origin) if visual_origin != Vector3.INF else Vector3.ZERO
				break
	if not _step(b, 1.0 / 60.0):
		bullets.append(b)
		if b.tracer:
			_place_tracer(b)
			b.tracer.visible = true
			b.tracer.reset_physics_interpolation()
	elif b.tracer:
		b.tracer.visible = false


## Мягкий перезапуск: убрать все пули в полёте.
func reset() -> void:
	bullets.clear()
	for t in _tracers:
		t.visible = false
	_ne.clear()
	_np = PackedVector3Array()
	_np_frame = -1


func _physics_process(delta: float) -> void:
	var t0_ := Time.get_ticks_usec()
	_step_all(delta)
	Prof.add(Prof.BAL, Time.get_ticks_usec() - t0_)


## Живые враги и точки «у головы» на этот физический кадр — для проверки свиста пуль игрока
## (раньше на каждую пулю каждый шаг — проход по всем ~125 ботам с обращениями к их полям).
var _ne: Array[Enemy] = []
var _np := PackedVector3Array()
var _np_frame := -1


func _step_all(delta: float) -> void:
	var i := bullets.size() - 1
	while i >= 0:
		var b := bullets[i]
		if _step(b, delta):
			if b.tracer:
				b.tracer.visible = false
			bullets.remove_at(i)
		elif b.tracer:
			_place_tracer(b)
		i -= 1


func _place_tracer(b: Bullet) -> void:
	var dir := b.vel.normalized()
	var k := clampf(1.0 - b.travelled / 30.0, 0.0, 1.0)
	var p := b.pos + b.tracer_off * k - dir * 3.5
	var up := Vector3.UP if absf(dir.y) < 0.99 else Vector3.RIGHT
	b.tracer.global_transform = Transform3D(Basis.looking_at(dir, up), p)


## Продвигает пулю на dt. Возвращает true, если пуля закончила полёт.
func _step(b: Bullet, dt: float) -> bool:
	var space := get_world_3d().direct_space_state
	b.vel.y -= GRAVITY * dt
	b.vel *= maxf(0.0, 1.0 - b.drag * dt)
	var from := b.pos
	var to := from + b.vel * dt
	var dir := b.vel.normalized()
	var guard := 3
	_query.collision_mask = Game.L_WORLD | (Game.L_ENEMY if b.from_player else Game.L_PLAYER)
	while guard > 0:
		guard -= 1
		_query.from = from
		_query.to = to
		var hit := space.intersect_ray(_query)
		if hit.is_empty():
			break
		var col: Object = hit.collider
		var hp: Vector3 = hit.position
		if col is NetAvatar:
			# товарищ по сети (слой игрока — в него попадают только пули ботов): урон считает хост и шлёт ему
			if not b.visual:
				Net.damage_peer((col as NetAvatar).peer, b.dmg, b.origin)
			Game.fx.impact(hp, -dir, "body", dir)
			return true
		if col is Enemy:
			if b.visual:
				Game.fx.impact(hp, -dir, "body", dir)
				return true
			var res: Dictionary = (col as Enemy).take_hit(b.dmg, hp, dir, b.origin)
			if b.from_player and not res.is_empty():
				if b.shooter is NetAvatar:
					Net.hit_confirm((b.shooter as NetAvatar).peer, res, b.origin.distance_to(hp))
				elif Game.player:
					Game.player.on_hit_enemy(res, b.origin.distance_to(hp))
			return true
		if col == Game.player:
			if not b.visual:
				Game.player.take_damage(b.dmg, b.origin)
			return true
		if col is Vehicle and not b.visual:
			(col as Vehicle).take_hit(b.dmg, hp, b.from_player)
		var surf: String = col.get_meta("surf", "concrete")
		Game.fx.impact(hp, hit.normal, surf, dir)
		if (surf == "wood" or surf == "sheet") and b.pen > 0 and b.dmg > 12.0:
			b.pen -= 1
			b.dmg *= 0.55
			from = hp + dir * 0.3
			if (from - b.pos).length() >= (to - b.pos).length():
				to = from + dir * 0.6
			continue
		return true
	_near_miss(b, b.pos, to)
	b.travelled += (to - b.pos).length()
	b.pos = to
	b.life += dt
	return b.life > 3.0 or b.pos.y < -80.0


func _near_miss(b: Bullet, a: Vector3, c: Vector3) -> void:
	if b.whizzed:
		return
	if b.from_player:
		var f := Engine.get_physics_frames()
		if f != _np_frame:
			_np_frame = f
			_ne.clear()
			_np.clear()
			for e in Game.enemies:
				if is_instance_valid(e) and e.alive():
					_ne.append(e)
					_np.append(e.global_position + Vector3(0, 1.2, 0))
		var mid := (a + c) * 0.5
		var rr := a.distance_to(c) * 0.5 + 2.2
		rr *= rr
		for k in _np.size():
			var p := _np[k]
			if p.distance_squared_to(mid) > rr:
				continue
			var q := Geometry3D.get_closest_point_to_segment(p, a, c)
			if q.distance_to(p) < 2.2 and q != a and q != c and is_instance_valid(_ne[k]) and _ne[k].alive():
				_ne[k].suppressed(b.origin)
	elif Game.player and not Game.player.dead:
		var head: Vector3 = Game.player.aim_point()
		var q2 := Geometry3D.get_closest_point_to_segment(head, a, c)
		if q2.distance_to(head) < 2.4 and q2 != c:
			b.whizzed = true
			Sfx.play_at("whizz", q2, 0.0, randf_range(0.9, 1.15), 4.0, 40.0)
			Game.player.suppress(0.35)
