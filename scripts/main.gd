extends Node
## Главная сцена: загрузка уровня, меню, запуск и завершение операции.

var world: Node3D
var level: Level
var menu: Menu
var hud: Hud
var menu_cam: Camera3D
var cam_t := 0.0
var paused := false
var ended := false
## Карта, построенная в этом Main (Settings.data.map другой — нужна полная перезагрузка сцены).
var map_id := 0
var _built := false
var _restarting := false
var _queued_restart := -1


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	# корневой вьюпорт переживает reload_current_scene: снять заморозку прошлой сцены
	get_viewport().disable_3d = false
	# прерванный тест памяти (рестарт сцены обрывает его корутину) мог оставить FXAA выключенным
	# или MSAA 2x — тот самый «течущий» режим; вернуть сглаживание из настроек
	Settings.aa_test_off = false
	Settings.apply()
	Engine.max_fps = int(Settings.data.fps_cap)
	if Mats.thermal_on:
		Mats.set_thermal(false)
	get_tree().paused = false
	Game.main = self
	Game.playing = false
	Game.enemies.clear()
	Game.vehicles.clear()
	Game.player = null
	Game.hud = null
	Game.mission = null
	Game.pickups.clear()
	Game.targets.clear()
	var args := OS.get_cmdline_user_args()
	# сетевой автотест: узел в корне дерева переживает перезагрузку сцены при старте матча
	if Game.arg_prefix("--nettest") and get_tree().root.get_node_or_null("NetTest") == null:
		get_tree().root.add_child.call_deferred(NetTest.new())
	map_id = int(Settings.data.map)
	# --map=N действует только при первом запуске: выбор в меню (перезагрузка сцены) его перекрывает
	for a in args:
		if a.begins_with("--map=") and not Engine.has_meta("map_arg_done"):
			map_id = int(a.get_slice("=", 1))
			Settings.data.map = map_id
	Engine.set_meta("map_arg_done", true)
	menu = Menu.new()
	add_child(menu)
	menu.start_pressed.connect(start_mission)
	menu.resume_pressed.connect(toggle_pause)
	menu.restart_pressed.connect(restart.bind(true))
	menu.menu_pressed.connect(restart.bind(false))
	world = Node3D.new()
	world.process_mode = Node.PROCESS_MODE_PAUSABLE
	add_child(world)
	level = Level.create(map_id)
	world.add_child(level)
	Game.level = level
	level.progress.connect(menu.set_loading)
	await get_tree().process_frame
	await level.build("--bake" in args)
	menu.set_briefing(level.briefing())
	if "--bake" in args:
		level.bake_map_image()
		await level.bake_light_maps()
		get_tree().quit()
		return
	if "--bakelight" in args:
		# только карты света/цвета рельефа (навигацию и кэш рельефа не трогает): -- --bakelight [--tintonly]
		await level.bake_light_maps("--tintonly" in args)
		get_tree().quit()
		return
	if "--navsplit" in args:
		# -- --navsplit --map=N: старые куски навигации разрезаны и пересохранены в Level._setup_navigation
		get_tree().quit()
		return
	if "--navbench" in args:
		await level.nav_bench()
		get_tree().quit()
		return
	Game.fx = Fx.new()
	world.add_child(Game.fx)
	Game.ballistics = Ballistics.new()
	world.add_child(Game.ballistics)
	# дальние солдаты — общий MultiMesh на вид (вызовы отрисовки)
	world.add_child(FarCrowd.new())
	menu_cam = Camera3D.new()
	menu_cam.far = 2600.0
	menu_cam.fov = 60.0
	world.add_child(menu_cam)
	menu_cam.make_current()
	_orbit(0.0)
	Sfx.set_map(map_id)
	Sfx.loop("wind", true, -9.0)
	_built = true
	if Engine.has_meta("rt_hard"):
		# --restarttest: замер полной перезагрузки сцены (старт отсчёта — в _restarttest)
		print("RESTARTTEST: полная перезагрузка до меню %d мс" % (Time.get_ticks_msec() - int(Engine.get_meta("rt_hard"))))
		Engine.remove_meta("rt_hard")
		get_tree().quit()
		return
	if Game.arg_prefix("--walkshot"):
		_walkshot()
		return
	if Game.arg_prefix("--armshot"):
		_armshot()
		return
	if "--novsync" in args:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		Settings.data.fps_cap = 0
		Engine.max_fps = 0
	if Net.match_pending and Net.online:
		# сетевой матч (Net.start_match → перезагрузка сцены): ждём всех, общий мир от хоста
		Game.autostart = false
		_net_start()
	elif Game.autostart or "--play" in args or "--test" in args or "--touchtest" in args or (Game.test_mode() and not Game.arg_prefix("--nettest")) or "--leaktest" in args or "--restarttest" in args or "--vehtest" in args or "--roadcheck" in args:
		Game.autostart = false
		start_mission()
		if "--test" in args:
			_selftest()
		elif _soak_arg() > 0:
			_soak()
		elif "--touchtest" in args:
			_touchtest()
		elif "--restarttest" in args:
			_restarttest()
		elif Game.leaktest or "--leaktest" in args:
			Game.leaktest = false
			_leaktest()
		elif Game.arg_prefix("--gunshots"):
			_gunshots()
		elif "--bench" in args:
			_bench()
		elif "--vehtest" in args:
			_vehtest()
		elif "--roadcheck" in args:
			await _roadcheck()
	else:
		if not Game.arg_prefix("--nettest"):  # в headless frame_post_draw не приходит — снимок кадра зависает
			await freeze_3d(true)
		menu.show_panel("main")
		if Game.arg_prefix("--nettest"):
			Engine.set_meta("nettest_menu", true)  # NetTest ждёт готового меню, иначе перезагрузка сцены оборвёт загрузку
		if "--layouttest" in args:
			# редактор кнопок: открыть, перетащить «Огонь», уменьшить, проверить сохранение и вид в бою
			await _frames(40)
			Settings.data.btn_layout = {}
			menu.open_settings("main")
			menu.open_layout_editor()
			await _frames(20)
			await _shot("layout_0")
			var ed: TouchLayoutEditor = menu.layout_editor
			print("LAYOUT размеры: редактор=", ed.size, " панель=", (ed.get_parent() as Control).size, " корень=", menu.root.size, " видим=", ed.is_visible_in_tree())
			var from: Vector2 = ed._center_of("fire")
			var ev := InputEventMouseButton.new()
			ev.button_index = MOUSE_BUTTON_LEFT
			ev.pressed = true
			ev.position = from
			ed._gui_input(ev)
			for k in 10:
				var mv := InputEventMouseMotion.new()
				mv.position = from + Vector2(-30.0, -18.0) * (k + 1)
				ed._gui_input(mv)
			ev = ev.duplicate()
			ev.pressed = false
			ed._gui_input(ev)
			ed.size_slider.value = 0.8
			await _frames(10)
			await _shot("layout_1")
			print("LAYOUT fire=", Settings.data.btn_layout.get("fire"), " было=", from, " стало=", ed._center_of("fire"))
			ed._finish()
			Game.autostart = true
			restart(true)
			return
		if "--pickmap" in args and not Engine.has_meta("pickmap_done"):
			# автотест выбора карты в меню: переключить на вторую карту (сцена перезагрузится)
			Engine.set_meta("pickmap_done", true)
			await _frames(5)
			menu._pick_map(1)
			return
		if "--menushot" in args:
			await _frames(90)
			await _shot("menu")
			menu.open_settings("main")
			await _frames(30)
			await _shot("settings")
			menu.show_panel("main")
			for gid in ["akm", "ar"]:
				menu.open_arsenal()
				menu.arsenal_ui.lo.slots[0] = gid
				menu.arsenal_ui.refresh_all()
				await _frames(40)
				await _shot("arsenal_" + gid)
			menu.arsenal_ui.sel_slot = "optic"
			menu.arsenal_ui.refresh_all()
			await _frames(30)
			await _shot("arsenal_optic")
			menu.arsenal_ui.slot_i = 2
			menu.arsenal_ui.refresh_all()
			await _frames(30)
			await _shot("arsenal_pistol")
			get_tree().quit()


func _orbit(delta: float) -> void:
	cam_t += delta
	var a := cam_t * 0.045 + 2.2
	var oc: Vector3 = level.orbit_center
	menu_cam.look_at_from_position(oc + Vector3(cos(a) * level.orbit_radius, level.orbit_height - oc.y, sin(a) * level.orbit_radius), oc, Vector3.UP)


var _dbg_t := 0.0


func _process(delta: float) -> void:
	if menu_cam and menu_cam.current and not Game.playing and not _frozen:
		_orbit(delta)
	_still_anim(delta)
	if "--perf" in OS.get_cmdline_user_args() and Game.playing:
		_dbg_t += delta
		if _dbg_t > 1.0:
			_dbg_t = 0.0
			var combat := 0
			var moving := 0
			for e in Game.enemies:
				if e.state == Enemy.St.COMBAT:
					combat += 1
				if not e.path.is_empty():
					moving += 1
			print("fps=%d proc=%.1fms phys=%.1fms nodes=%d bullets=%d combat=%d moving=%d draw=%d prim=%d hp=%d" % [
				Engine.get_frames_per_second(), Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
				Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0,
				Performance.get_monitor(Performance.OBJECT_NODE_COUNT), Game.ballistics.bullets.size(), combat, moving,
				Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
				Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME), Game.player.hp])


## Создать противника по описанию (как в Level.enemy_spawns) — и при старте, и при высадке из машины.
## Сеть: у клиента — кукла (без ИИ); хост во время матча сообщает клиентам о новом (высадка экипажа).
func spawn_enemy(sp: Dictionary) -> Enemy:
	var e := Enemy.new()
	e.puppet = Net.is_client()
	e.net_idx = Game.enemies.size()
	e.setup(sp)
	world.add_child(e)
	Game.enemies.append(e)
	if Net.in_match and Net.is_host():
		Net.enemy_spawned(e)
	return e


## Сеть, клиент: противник, появившийся у хоста посреди боя (порядок совпадает с Game.enemies хоста).
func spawn_puppet(kind: int, pos: Vector3, yaw: float) -> Enemy:
	return spawn_enemy({"kind": kind, "pos": pos, "yaw": yaw, "route": PackedVector3Array(), "hold": false})


## Сеть: хост ждёт загрузки карты у всех и рассылает мир (сид, точка появления), клиент ждёт мир.
func _net_start() -> void:
	var w: Dictionary = {}
	if Net.is_host():
		await Net.host_wait_loaded()
		if not is_inside_tree() or not Net.online:
			return
		var sp: Array = level.random_spawn() if not Game.test_mode() else [level.spawn_point, 0.0]
		w = {"seed": randi() % 2000000000 + 1, "spawn": sp[0], "yaw": float(sp[1]), "fixed": Game.test_mode()}
		if Game.arg_prefix("--nettest"):
			w["test_car"] = true  # сетевой тест: свободная машина у точки отряда на любой карте (Level.spawn_vehicles)
		Net.send_world(w)
	else:
		Net.client_loaded()
		var t := 0.0
		while Net.world.is_empty():
			await get_tree().process_frame
			if not is_inside_tree():
				return
			t += get_process_delta_time()
			if not Net.online or not Net.match_pending:
				return  # отвал хоста: лобби само покажет сообщение и вернёт в меню
			if t > 150.0:
				Net.leave()
				restart(false)
				return
		w = Net.world
	start_mission(w)
	Net.begin()
	if _soak_arg() > 0:
		_soak()  # проверка сети: бессмертный боец сам ходит и стреляет (-- --netjoin=IP --soak=N)


## world — сеть: {seed, spawn, yaw} от хоста (общая расстановка ботов/машин и точка появления отряда); пусто — одиночка.
func start_mission(world_info := {}) -> void:
	Blackbox.event("старт миссии")
	Blackbox.note(Settings.summary())
	freeze_3d(false)
	Game.reset_stats()
	ended = false
	var p := Player.new()
	var spawn: Array = []
	var seed_ := int(world_info.get("seed", 0))
	var r := RandomNumberGenerator.new()
	if seed_ != 0:
		r.seed = seed_
		var sp_pos: Vector3 = world_info.spawn
		var sp_yaw := float(world_info.yaw)
		spawn = [_squad_pos(sp_pos, sp_yaw, Net.index_of(Net.my_id())), sp_yaw]
	else:
		r.randomize()
		spawn = level.random_spawn() if not Game.test_mode() else [level.spawn_point, 0.0]
	level.world_seed = seed_
	p.position = spawn[0]
	p.yaw = spawn[1]
	world.add_child(p)
	Game.player = p
	Game.targets = [p]
	var fixed := bool(world_info.get("fixed", Game.test_mode()))
	for sp0 in level.enemy_spawns:
		var sp: Dictionary = (sp0 as Dictionary).duplicate()
		var route: PackedVector3Array = sp.route
		if not fixed:
			# каждый раз немного другая расстановка: часть постовых отсутствует, патрули начинают с разных точек
			# (ГСЧ с сидом хоста в сети — у всех одинаково, номера ботов совпадают)
			if not bool(sp.hold) and int(sp.kind) != 2 and route.size() < 2 and r.randf() < 0.15:
				continue
			if route.size() > 1:
				sp.pos = route[r.randi() % route.size()] + Vector3(0, 0.05, 0)
		spawn_enemy(sp)
	level.spawn_vehicles(world)
	var m := Mission.new()
	world.add_child(m)
	m.setup(level)
	Game.mission = m
	hud = Hud.new()
	hud.process_mode = Node.PROCESS_MODE_PAUSABLE
	add_child(hud)
	Game.hud = hud
	menu.show_panel("")
	Game.playing = true
	if not Settings.touch_ui:
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	hud.show_message("Операция началась. Цели отмечены на компасе", 5.0)
	Sfx.play("radio", -4.0)


## Место бойца отряда: строем в шеренгу поперёк взгляда (0 — в точке, 1 — справа, 2 — слева, 3 — правее).
func _squad_pos(base: Vector3, yaw: float, idx: int) -> Vector3:
	if idx <= 0:
		return base
	var right := Vector3(cos(yaw), 0.0, -sin(yaw))
	var k := float((idx + 1) / 2) * (1.0 if idx % 2 == 1 else -1.0)
	var pos := base + right * 1.7 * k
	pos.y = base.y + level.ground(pos.x, pos.z) - level.ground(base.x, base.z)
	return pos


func toggle_pause() -> void:
	if not Game.playing or ended:
		return
	paused = not paused
	# в сетевой игре мир не останавливается: меню поверх, ввод блокируется Game.ui_lock
	Game.ui_lock = paused and Net.online
	get_tree().paused = paused and not Net.online
	_thermal_off()
	if paused and Net.online:
		pass
	elif paused:
		await freeze_3d(true)
		if not paused:
			return
	else:
		freeze_3d(false)
	menu.show_panel("pause" if paused else "")
	if not Settings.touch_ui:
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE if paused else Input.MOUSE_MODE_CAPTURED


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause"):
		_back()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		_back()
	elif what == NOTIFICATION_APPLICATION_PAUSED or what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		if Game.playing and not paused and not ended and Settings.is_mobile:
			toggle_pause()


func _back() -> void:
	if menu.current == "settings":
		Settings.save()
		menu.show_panel(menu.back_to)
	elif menu.current == "layout":
		menu.layout_editor._finish()
	elif menu.current.begins_with("lobby_"):
		menu.lobby.back()
	elif menu.current == "arsenal":
		Arsenal.store(menu.arsenal_ui.lo)
		menu._update_loadout_label()
		menu.show_panel("main")
	else:
		toggle_pause()


## Перезапуск: та же карта — «мягко» (мир не перестраивается, без экрана загрузки), иначе перезагрузка сцены.
func restart(autostart: bool) -> void:
	if not is_inside_tree():
		return  # сцена уже перезагружается (старый Main вне дерева) — новый Main сам пойдёт по Net.match_pending
	if _restarting:
		_queued_restart = 1 if autostart else 0  # выполнить сразу после текущего (последний запрос побеждает)
		return
	if autostart and Net.online and Net.in_match:
		# сеть: «Заново» у хоста — новый матч для всех; у клиента — выход в меню (сессия закроется).
		# (Net._match сам перезагружает сцену при in_match = false — сюда не попадает)
		if Net.is_host():
			Net.start_match(int(Settings.data.map))
			return
		autostart = false
	# мягкий путь только для той же карты; тест памяти и отладка --hardrestart идут через полную перезагрузку
	if _built and int(Settings.data.map) == map_id and not Game.leaktest and not "--hardrestart" in OS.get_cmdline_user_args():
		await _soft_restart(autostart)
		return
	_hard_restart(autostart)


func _hard_restart(autostart: bool) -> void:
	Game.autostart = autostart
	Game.playing = false
	Sfx.stop_all()
	get_tree().paused = false
	Game.ui_lock = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	get_tree().reload_current_scene()


## Снять бой, не трогая карту: игрок, боты, машины, пули, гранаты, подсумки, эффекты, миссия, интерфейс, цели в уровне.
func _soft_restart(autostart: bool) -> void:
	_restarting = true
	_queued_restart = -1
	var t0 := Time.get_ticks_msec()
	if Net.online and not autostart:
		Net.leave()  # вернулись в меню (не старт матча) — сетевую сессию закрыть, как Menu._ready при перезагрузке
	Net._mission_reset()
	Game.playing = false
	paused = false
	ended = false
	Sfx.stop_all()
	get_tree().paused = false
	Game.ui_lock = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_thermal_off()
	# всё, что бой добавил в мир (игрок, боты, машины, экипаж, гранаты, миссия, подсумки, аватары товарищей…)
	var keep: Array = [level, Game.fx, Game.ballistics, menu_cam]
	for c in world.get_children():
		if c in keep or c is FarCrowd:
			continue
		_drop_node(c)
	if hud != null and is_instance_valid(hud):
		_drop_node(hud)
	hud = null
	Game.player = null
	Game.hud = null
	Game.mission = null
	Game.enemies.clear()
	Game.vehicles.clear()
	Game.pickups.clear()
	Game.targets.clear()
	Game.reset_stats()
	Game.fx.reset()
	Game.ballistics.reset()
	level.reset_objectives()
	level.cover_claims.clear()
	level.world_seed = 0
	menu_cam.make_current()
	cam_t = 0.0
	_orbit(0.0)
	freeze_3d(false)
	menu.show_panel("")
	await get_tree().process_frame
	await get_tree().process_frame
	# мёртвые аватары из реестра сети (Net._match чистит словарь сам, Net.leave — тоже; на всякий случай)
	for id in Net.avatars.keys():
		if not is_instance_valid(Net.avatars[id]) or not (Net.avatars[id] as Node).is_inside_tree():
			Net.avatars.erase(id)
	Sfx.set_map(map_id)
	Sfx.loop("wind", true, -9.0)
	Settings.apply()
	Engine.max_fps = int(Settings.data.fps_cap)
	_restarting = false
	if _queued_restart >= 0:
		var q := _queued_restart == 1
		_queued_restart = -1
		await restart(q)
		return
	if Net.match_pending and Net.online:
		menu.set_loading("ожидание игроков")
		menu.show_panel("loading")
		_net_start()
	elif autostart:
		start_mission()
		if _soak_arg() > 0:
			_soak()
	else:
		if not Game.arg_prefix("--nettest"):
			await freeze_3d(true)
		menu.show_panel("main")
		if Game.arg_prefix("--nettest"):
			Engine.set_meta("nettest_menu", true)
	_last_restart_ms = Time.get_ticks_msec() - t0
	if "--restarttest" in OS.get_cmdline_user_args() or "--perf" in OS.get_cmdline_user_args():
		print("RESTART: мягкий, %d мс (%s)" % [_last_restart_ms, "в бой" if autostart else "в меню"])


var _last_restart_ms := 0


## Убрать узел сразу (не ждать конца кадра), освободить в конце кадра.
func _drop_node(n: Node) -> void:
	n.process_mode = Node.PROCESS_MODE_DISABLED
	n.get_parent().remove_child(n)
	n.queue_free()


func on_player_dead() -> void:
	Blackbox.event("смерть")
	if Net.in_match:
		# кооператив: бой идёт дальше, конец — когда погибли все (решает хост, Net._host_rules);
		# живой товарищ есть — возрождение рядом с ним через 10 с (Net.player_died)
		Net.player_died()
		return
	ended = true
	var pl := Game.player
	await get_tree().create_timer(2.2).timeout
	if Game.player != pl or not is_inside_tree():
		return  # за это время бой закрыт (мягкий перезапуск)
	finish(false)


func finish(success: bool, reason := "", extra: Array = []) -> void:
	ended = true
	_thermal_off()
	Game.playing = false
	Sfx.loop("heartbeat", false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	if success:
		Sfx.play("radio")
	get_tree().paused = true
	await freeze_3d(true)
	if reason == "":
		reason = "Группа эвакуирована." if success else "Вы погибли."
	menu.show_debrief(success, reason, extra)


# ------------------------------------------------------------------ автотест (--test)
func _frames(n: int) -> void:
	for i in n:
		await get_tree().process_frame


func _shot(shot_name: String) -> void:
	await RenderingServer.frame_post_draw
	# -- --shottag=X: имена test_X_<снимок>.png (несколько прогонов параллельно не затирают друг друга)
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--shottag="):
			shot_name = a.substr(10) + "_" + shot_name
	get_viewport().get_texture().get_image().save_png("user://test_%s.png" % shot_name)


func _aim(p: Player, target: Vector3) -> void:
	var d := target - p.cam.global_position
	p.yaw = atan2(-d.x, -d.z)
	p.pitch = atan2(d.y, Vector2(d.x, d.z).length())


func _selftest() -> void:
	var p: Player = Game.player
	p.hp = 100000.0
	await _frames(40)
	await _shot("0_spawn")
	p.t_ads = true
	await _frames(30)
	await _shot("1_ads_ar")
	p.t_ads = false
	var e: Enemy = Game.enemies[0]
	p.global_position = e.global_position + Vector3(1.5, 0.2, 24.0)
	await _frames(20)
	_aim(p, e.global_position + Vector3(0, 1.2, 0))
	await _frames(3)
	await _shot("2_enemy")
	p.t_fire = true
	for i in 70:
		if e.alive():
			_aim(p, e.global_position + Vector3(0, 1.15, 0))
		await get_tree().process_frame
		if i == 4:
			await _shot("3_firing")
	p.t_fire = false
	print("after AR burst: ", Game.stats, " enemy0 alive=", e.alive(), " hp=", p.hp)
	await _frames(30)
	await _shot("4_after")
	p.act("reload")
	await _frames(60)
	await _shot("5_reload")
	await _frames(120)
	p.act("weapon2")
	await _frames(50)
	await _shot("6_sniper")
	var e2: Enemy = Game.enemies[1]
	p.t_ads = true
	for i in 40:
		_aim(p, e2.global_position + Vector3(0, 1.2, 0))
		await get_tree().process_frame
	await _shot("7_scope")
	p.t_fire = true
	await _frames(2)
	p.t_fire = false
	await _frames(20)
	await _shot("8_bolt")
	await _frames(70)
	p.t_ads = false
	print("after sniper: ", Game.stats, " enemy1 alive=", e2.alive())
	p.act("weapon3")
	await _frames(50)
	await _shot("9_pistol")
	for i in 4:
		p.t_fire = true
		await _frames(2)
		p.t_fire = false
		await _frames(10)
	p.act("grenade")
	await _frames(230)
	await _shot("10_grenade")
	p.act("crouch")
	await _frames(20)
	p.act("jump")
	await _frames(20)
	p.act("heal")
	await _frames(150)
	p.act("weapon1")
	await _frames(40)
	# миссия: заряд на РЛС
	var rp: Vector3 = level.objectives.radar
	p.global_position = rp + Vector3(0.4, 0.2, 1.6)
	await _frames(10)
	_aim(p, rp)
	await _shot("11_radar")
	p.t_interact = true
	await _frames(200)
	p.t_interact = false
	p.global_position = rp + Vector3(6, 2.0, 34)
	await _frames(20)
	_aim(p, rp + Vector3(0, 2, 0))
	await get_tree().create_timer(8.6).timeout
	await _shot("12_explosion")
	await _frames(120)
	await _shot("13_burning")
	print("objectives: ", Game.mission.objectives.map(func(o): return [o.id, o.done]))
	print("enemy states: ", Game.enemies.map(func(en): return en.state))
	print("SELFTEST DONE ", Game.stats, " fps=", Engine.get_frames_per_second())
	get_tree().quit()


# ------------------------------------------------------------------ тест касаний (--touchtest)
var _k := Vector2.ONE


func _touch(i: int, canvas_pos: Vector2, pressed: bool) -> void:
	var ev := InputEventScreenTouch.new()
	ev.index = i
	ev.position = canvas_pos * _k
	ev.pressed = pressed
	Input.parse_input_event(ev)


func _swipe(i: int, canvas_pos: Vector2, rel: Vector2) -> void:
	var ev := InputEventScreenDrag.new()
	ev.index = i
	ev.position = canvas_pos * _k
	ev.relative = rel * _k
	Input.parse_input_event(ev)


func _tap(canvas_pos: Vector2) -> void:
	_touch(5, canvas_pos, true)
	await _frames(3)
	_touch(5, canvas_pos, false)
	await _frames(3)


func _touchtest() -> void:
	var p: Player = Game.player
	p.hp = 100000.0
	await _frames(40)
	var vs := get_viewport().get_visible_rect().size
	_k = Vector2(DisplayServer.window_get_size()) / vs
	print("canvas=", vs, " window=", DisplayServer.window_get_size())
	var fire := Vector2(vs.x - 172.0, vs.y - 186.0)
	_touch(0, fire, true)
	await _frames(12)
	print("fire: held=", p.t_fire, " ammo=", p.weapons.ammo[0], " (was 30)")
	var yaw0 := p.yaw
	_swipe(0, fire + Vector2(-50, 0), Vector2(-50, 0))
	await _frames(3)
	print("aim while firing: yaw delta=", snappedf(p.yaw - yaw0, 0.001))
	_touch(0, fire, false)
	await _frames(3)
	print("fire released=", not p.t_fire)
	var js := Vector2(200.0, vs.y - 200.0)
	var pos0 := p.global_position
	_touch(1, js, true)
	_swipe(1, js + Vector2(0, -60), Vector2(0, -60))
	await _frames(40)
	print("stick walk: move=", p.t_move, " sprint=", p.t_sprint, " moved=", snappedf(p.global_position.distance_to(pos0), 0.01))
	_swipe(1, js + Vector2(0, -110), Vector2(0, -50))
	await _frames(40)
	print("stick sprint: move=", p.t_move, " sprint=", p.t_sprint, " sprinting=", p.sprinting, " speed=", snappedf(p.velocity.length(), 0.1))
	_touch(1, js, false)
	await _frames(5)
	print("stick released: move=", p.t_move)
	var lk := Vector2(vs.x * 0.62, vs.y * 0.35)
	yaw0 = p.yaw
	var pitch0 := p.pitch
	_touch(2, lk, true)
	_swipe(2, lk + Vector2(60, 25), Vector2(60, 25))
	await _frames(3)
	_touch(2, lk, false)
	print("look swipe: yaw delta=", snappedf(p.yaw - yaw0, 0.001), " pitch delta=", snappedf(p.pitch - pitch0, 0.001))
	await _tap(Vector2(vs.x - 64.0, vs.y - 266.0))
	print("ads toggled=", p.t_ads)
	await _frames(20)
	await _tap(Vector2(vs.x - 64.0, vs.y - 266.0))
	await _tap(Vector2(vs.x - 178.0, vs.y - 62.0))
	await _frames(10)
	print("crouching=", p.crouching)
	await _tap(Vector2(vs.x - 302.0, vs.y - 232.0))
	await _frames(40)
	print("weapon after switch=", p.weapons.cur)
	await _tap(Vector2(vs.x - 298.0, vs.y - 128.0))
	await _frames(5)
	print("reload started=", p.weapons.reload_t > 0.0, " (sniper full -> expected false)")
	await _tap(Vector2(vs.x - 216.0, vs.y - 322.0))
	await _frames(5)
	print("grenades left=", p.weapons.grenades)
	await _tap(Vector2(vs.x - 46.0, 46.0))
	await _frames(5)
	print("paused=", paused, " menu=", menu.current)
	await _shot("touch_pause")
	toggle_pause()
	await _frames(5)
	print("resumed=", not paused)
	menu.open_settings("main")
	await _frames(5)
	await _shot("touch_settings")
	menu.open_arsenal()
	var ui: ArsenalUI = menu.arsenal_ui
	for id in Arsenal.LONG + Arsenal.SIDE:
		ui.lo.slots[0 if id != "pistol" else 2] = id
		if ui.lo.slots[1] == id:
			ui.lo.slots[1] = "ar"
		ui.slot_i = 0 if id != "pistol" else 2
		ui.refresh_all()
		await _frames(9)
		await _shot("ars_" + id)
	print("TOUCHTEST DONE")
	get_tree().quit()


# ------------------------------------------------------------------ проверка мягкого перезапуска (--restarttest)
func _rt_stats() -> Dictionary:
	return {"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)), "obj": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		"res": int(Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT)), "orph": int(Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT)),
		"mem": Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0}


func _rt_print(tag: String, st: Dictionary) -> void:
	print("RESTARTTEST: %s nodes=%d obj=%d res=%d orphans=%d mem=%.1fMB" % [tag, st.nodes, st.obj, st.res, st.orph, st.mem])


## Бой на секунды: бессмертный игрок гоняется за ботами, стреляет, бросает гранаты, подрывает цель.
func _rt_combat(sec: float) -> void:
	var p: Player = Game.player
	var t_end := Time.get_ticks_msec() + int(sec * 1000.0)
	var f := 0
	var blown := false
	while Time.get_ticks_msec() < t_end:
		await get_tree().process_frame
		if not is_instance_valid(p) or Game.player != p:
			return
		f += 1
		p.hp = 100000.0
		var live: Array = Game.enemies.filter(func(x): return is_instance_valid(x) and x.alive())
		if live.is_empty():
			continue
		var e: Enemy = live[(f / 120) % live.size()]
		if f % 120 == 1:
			p.global_position = _test_hop(e.global_position + Vector3(randf_range(-6, 6), 0.0, randf_range(10, 16)))
		_aim(p, e.global_position + Vector3(0, 1.2, 0))
		p.t_fire = (f % 40) < 25
		if f % 300 == 0:
			p.weapons.refill()
		if f % 150 == 100:
			p.weapons.throw_grenade()
		if not blown and f > 60:
			blown = true
			for o in Game.mission.objectives:
				if String(o.id) != "lz":
					Game.mission._explode(String(o.id), o.pos)
					o.done = true
					break
	p.t_fire = false


## Остатки боя, которых после перезапуска быть не должно (пусто — порядок).
func _rt_leftovers(menu_state: bool) -> String:
	var out: Array = []
	if not Net.grenades.is_empty():
		out.append("Net.grenades")
	if not level.cover_claims.is_empty():
		out.append("cover_claims=%d" % level.cover_claims.size())
	if menu_state and not Game.pickups.is_empty():  # в бое новая миссия сама могла получить подсумок
		out.append("pickups")
	if Mission.pending_timers != 0:
		out.append("таймеры взрывов=%d" % Mission.pending_timers)
	return ", ".join(out)


func _restarttest() -> void:
	var fails: Array = []
	var base: Dictionary = {}
	var soft_ms: Array = []
	for cyc in 6:
		await _rt_combat(10.0)
		if not is_instance_valid(Game.player):
			fails.append("игрок исчез в цикле %d" % cyc)
			break
		var last := cyc == 5
		await restart(not last)
		await _frames(30)
		soft_ms.append(_last_restart_ms)
		var st := _rt_stats()
		_rt_print("цикл %d (%s)" % [cyc, "меню" if last else "в бой"], st)
		var lo := _rt_leftovers(last)
		if lo != "":
			fails.append("остатки: %s (цикл %d)" % [lo, cyc])
		if not level.objectives_pristine():
			fails.append("цель миссии не вернулась в исходное состояние (цикл %d)" % cyc)
		if st.orph > 0:
			fails.append("orphans=%d (цикл %d)" % [st.orph, cyc])
		if cyc == 0:
			base = st
		elif cyc < 5:
			if st.nodes > base.nodes * 1.02 + 2:
				fails.append("узлы %d > %d (+2%%) в цикле %d" % [st.nodes, base.nodes, cyc])
			if st.obj > base.obj * 1.02 + 20:
				fails.append("объекты %d > %d (+2%%) в цикле %d" % [st.obj, base.obj, cyc])
	print("RESTARTTEST: мягкий перезапуск, мс: ", soft_ms)
	print("RESTARTTEST: ", "PASS" if fails.is_empty() else "FAIL " + "; ".join(fails))
	if "--hardcmp" in OS.get_cmdline_user_args():
		Engine.set_meta("rt_hard", Time.get_ticks_msec())
		_hard_restart(false)
		return
	get_tree().quit()


# ------------------------------------------------------------------ долгий прогон (--soak=<сек>)
func _soak_arg() -> int:
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--soak="):
			return int(a.get_slice("=", 1))
	return 0


func _soak_log(tag: String) -> void:
	if "--drawdump" in OS.get_cmdline_user_args():
		draw_dump(tag)
	print("SOAK t=%d %s mem=%.1fMB peak=%.1fMB vmem=%.1fMB obj=%d res=%d nodes=%d orphans=%d bullets=%d fps=%d" % [
		Time.get_ticks_msec() / 1000, tag,
		Performance.get_monitor(Performance.MEMORY_STATIC) / 1048576.0,
		Performance.get_monitor(Performance.MEMORY_STATIC_MAX) / 1048576.0,
		Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		Performance.get_monitor(Performance.OBJECT_COUNT),
		Performance.get_monitor(Performance.OBJECT_RESOURCE_COUNT),
		Performance.get_monitor(Performance.OBJECT_NODE_COUNT),
		Performance.get_monitor(Performance.OBJECT_ORPHAN_NODE_COUNT),
		Game.ballistics.bullets.size(), Engine.get_frames_per_second()])


func _soak() -> void:
	var limit := _soak_arg() * 1000
	# --det (замер процессора: --headless --fixed-fps 30): время — игровое (по кадрам), расстановка и ГСЧ фиксированы
	var det := "--det" in OS.get_cmdline_user_args()
	if det:
		seed(1234)
		limit = Time.get_ticks_msec() + limit
	var p: Player = Game.player
	var log_t := 0
	var hop_t := 0
	var idx := 0
	var f := 0
	while (Time.get_ticks_msec() if not det else limit - _soak_arg() * 1000 + int(f * 1000.0 / 30.0)) < limit:
		await get_tree().process_frame
		if not is_instance_valid(p) or Game.player != p:
			return
		f += 1
		p.hp = 100000.0
		var now := Time.get_ticks_msec()
		if det:
			now = limit - _soak_arg() * 1000 + int(f * 1000.0 / 30.0)
		if now - log_t > 5000:
			log_t = now
			_soak_log("run")
		var live: Array = Game.enemies.filter(func(x): return is_instance_valid(x) and x.alive())
		if live.is_empty():
			_soak_log("restart")
			await restart(true)  # мягкий перезапуск; новый _soak запускается из него
			return
		var e: Enemy = live[idx % live.size()]
		if now - hop_t > 15000:
			hop_t = now
			idx += 1
			e = live[idx % live.size()]
			p.global_position = _test_hop(e.global_position + Vector3(randf_range(-6, 6), 0.0, randf_range(12, 20)))
		_aim(p, e.global_position + Vector3(0, 1.2, 0))
		p.t_fire = (f % 40) < 25
		if f % 600 == 0:
			p.weapons.refill()
		if f % 900 == 300:
			p.weapons.throw_grenade()
	_soak_log("end")
	get_tree().quit()


# ------------------------------------------------------------------ «заморозка» 3D
# В меню, на паузе и на экране итогов 3D-сцена не меняется, но телефон всё равно рисовал её
# каждый кадр (500+ вызовов отрисовки, 15–18 FPS в меню по отчёту) и грелся. Теперь снимаем
# один кадр без интерфейса, показываем его картинкой и отключаем 3D-рендер.
var _still_layer: CanvasLayer
var _still: TextureRect
var _frozen := false
var _still_t := 0.0


func freeze_3d(on: bool) -> void:
	if on == _frozen:
		return
	_frozen = on
	var vp := get_viewport()
	if not on:
		vp.disable_3d = false
		if _still_layer:
			_still_layer.visible = false
		Engine.max_fps = int(Settings.data.fps_cap)
		return
	if DisplayServer.get_name() == "headless":
		# без окна frame_post_draw не приходит — снимок кадра ждал бы вечно (сетевые проверки, --nethost/--netjoin)
		vp.disable_3d = true
		return
	if _still_layer == null:
		_still_layer = CanvasLayer.new()
		_still_layer.layer = -10
		add_child(_still_layer)
		_still = TextureRect.new()
		_still.set_anchors_preset(Control.PRESET_FULL_RECT)
		_still.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		_still.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
		_still_layer.add_child(_still)
	var menu_vis: bool = menu.root.visible
	var hud_vis := hud != null and is_instance_valid(hud) and hud.visible
	menu.root.visible = false
	if hud_vis:
		hud.visible = false
	await RenderingServer.frame_post_draw
	await RenderingServer.frame_post_draw
	if _frozen:
		_still.texture = ImageTexture.create_from_image(vp.get_texture().get_image())
		_still.pivot_offset = vp.get_visible_rect().size * 0.5
		_still.scale = Vector2.ONE
		_still_t = 0.0
		_still_layer.visible = true
		vp.disable_3d = true
		Engine.max_fps = 30
	menu.root.visible = menu_vis
	if hud_vis and is_instance_valid(hud):
		hud.visible = true


func _still_anim(delta: float) -> void:
	# едва заметный наезд камеры, чтобы фон меню не выглядел застывшим (2D — почти бесплатно)
	if _frozen and _still and not Game.playing:
		_still_t += delta
		var k := 1.0 + 0.06 * (0.5 - 0.5 * cos(_still_t * 0.08))
		_still.scale = Vector2(k, k)


# ------------------------------------------------------------------ отладка: что рисуется (--drawdump)
## Печатает, какие объекты попадают в кадр и сколько вызовов отрисовки/треугольников они дают
## (оценка: поверхности × экземпляры; тени не учитываются). Только для разработки.
func draw_dump(tag: String) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return
	if "--shadowdump" in OS.get_cmdline_user_args():
		_shadow_dump(cam)
	var planes := cam.get_frustum()
	var cp := cam.global_position
	var groups := {}
	var stack: Array[Node] = [self]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for ch in n.get_children():
			stack.append(ch)
		if not (n is GeometryInstance3D) or not (n as GeometryInstance3D).is_visible_in_tree():
			continue
		var gi := n as GeometryInstance3D
		if gi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue
		var aabb: AABB = gi.global_transform * gi.get_aabb()
		var dist := aabb.get_center().distance_to(cp)
		if gi.visibility_range_end > 0.0 and dist > gi.visibility_range_end + gi.visibility_range_end_margin:
			continue
		var inside := true
		for pl in planes:
			var c := aabb.get_center()
			var e := aabb.size * 0.5
			var r := absf(pl.normal.x) * e.x + absf(pl.normal.y) * e.y + absf(pl.normal.z) * e.z
			if pl.distance_to(c) > r:
				inside = false
				break
		if not inside:
			continue
		var draws := 0
		var tris := 0
		var mesh: Mesh = null
		var inst := 1
		if gi is MeshInstance3D:
			mesh = (gi as MeshInstance3D).mesh
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh:
			mesh = (gi as MultiMeshInstance3D).multimesh.mesh
			inst = (gi as MultiMeshInstance3D).multimesh.visible_instance_count
			if inst < 0:
				inst = (gi as MultiMeshInstance3D).multimesh.instance_count
		if mesh:
			draws = mesh.get_surface_count()
			for si in mesh.get_surface_count():
				var arr := mesh.surface_get_arrays(si)
				var idx = arr[Mesh.ARRAY_INDEX]
				var cnt: int = (idx as PackedInt32Array).size() if idx != null else (arr[Mesh.ARRAY_VERTEX] as PackedVector3Array).size()
				tris += cnt / 3 * inst
		var psc: Script = gi.get_parent().get_script()
		var key := String(gi.name).rstrip("0123456789_@").left(24) + " <" + (psc.resource_path.get_file() if psc else String(gi.get_parent().name).left(14)) + ">"
		if "--drawdump2" in OS.get_cmdline_user_args():
			# подробнее: текстура первого материала (чтобы различать безымянные узлы)
			var m0: Material = gi.material_override
			if m0 == null and mesh and mesh.get_surface_count() > 0:
				m0 = mesh.surface_get_material(0)
			var tx := ""
			if m0 is BaseMaterial3D and (m0 as BaseMaterial3D).albedo_texture:
				tx = (m0 as BaseMaterial3D).albedo_texture.resource_path.get_file().left(18)
			elif m0 is ShaderMaterial:
				tx = "shader"
			key += " [" + tx + "]"
		if not groups.has(key):
			groups[key] = [0, 0, 0, gi.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF]
		groups[key][0] += 1
		groups[key][1] += draws
		groups[key][2] += tris
	var keys := groups.keys()
	keys.sort_custom(func(a, b): return groups[a][1] > groups[b][1])
	var td := 0
	var tt := 0
	for k in keys:
		td += groups[k][1]
		tt += groups[k][2]
	print("=== DRAWDUMP %s: оценка draw=%d tris=%dk (движок: draw=%d prim=%dk)" % [tag, td, tt / 1000,
		Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME),
		Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME) / 1000])
	for k in keys.slice(0, 30):
		print("  %-66s узлов=%4d draw=%4d tris=%6dk тень=%s" % [k, groups[k][0], groups[k][1], groups[k][2] / 1000, groups[k][3]])


# ------------------------------------------------------------------ отладка: снимки оружия (--gunshots)
## Для каждого ствола: от бедра и в прицеле, без обвеса и с обвесом. Скриншоты gun_*.png в user://.
func _gunshots() -> void:
	var p: Player = Game.player
	var w: Weapons = p.weapons
	for e in Game.enemies:
		e.process_mode = Node.PROCESS_MODE_DISABLED
	p.hp = 100000.0
	var only := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--gunshots="):
			only = a.get_slice("=", 1)
	var sets := [["base", {}], ["kit", {"optic": "holo", "muzzle": "supp", "grip": "vert", "laser": "laser", "mag": "ext"}]]
	if "--scopes" in OS.get_cmdline_user_args():
		sets = [["therm", {"optic": "thermal"}], ["x10", {"optic": "x10"}], ["x6", {"optic": "x6"}]]
	for id in Arsenal.LONG + ["pistol"]:
		if only != "" and id != only:
			continue
		for st in sets:
			var att := Arsenal.default_att(id)
			for k in st[1]:
				if k in Arsenal.WEAPONS[id].slots:
					var ok := false
					for it in Arsenal.items_for(id, k):
						if it[0] == st[1][k]:
							ok = true
					if ok:
						att[k] = st[1][k]
			var m := GunModels.build(id, att)
			(w.models[w.cur].root as Node3D).queue_free()
			w.models[w.cur] = m
			w.defs[w.cur] = Arsenal.effective(id, att)
			w.add_child(m.root)
			(m.root as Node3D).position = m.hip
			p.t_ads = false
			await _frames(40)
			await _shot("gun_%s_%s_hip" % [id, st[0]])
			p.t_ads = true
			await _frames(70)
			await _shot("gun_%s_%s_ads" % [id, st[0]])
	get_tree().quit()


func _thermal_off() -> void:
	if Mats.thermal_on:
		Mats.set_thermal(false)
		if level:
			level.set_thermal(false)


# ------------------------------------------------------------------ отладка: руки крупно (--armshot)
func _armshot() -> void:
	Mats.vm_enabled = false
	menu.show_panel("")
	var root := Node3D.new()
	root.position = Vector3(0, 400, 0)
	world.add_child(root)
	for grip in [0, 1, 2]:
		for ch in root.get_children():
			ch.queue_free()
		var cm := BoxMesh.new()
		var mi := MeshInstance3D.new()
		mi.mesh = cm
		if grip == 1:
			cm.size = Vector3(0.05, 0.05, 0.3)
			mi.position = Vector3(0, 0.0, 0)
		else:
			cm.size = Vector3(0.03, 0.11, 0.05)
			mi.rotation.x = -0.28 if grip == 0 else 0.0
		root.add_child(mi)
		if grip == 1:
			FPArms.build(root, Vector3(-0.2, -0.29, 0.27), Vector3(-0.034, -0.075, 0.055), Vector3(-0.004, -0.055, 0), 1, true)
		else:
			FPArms.build(root, Vector3(0.17 * (1 if grip == 0 else -1), -0.22, 0.27), Vector3(0.016, -0.1, 0.045), Vector3(0.003, -0.0, 0.012), grip, grip == 2)
		var cam := Camera3D.new()
		cam.fov = 40.0
		cam.near = 0.01
		root.add_child(cam)
		cam.current = true
		for v in [["side", Vector3(0.45, 0.02, 0.05)], ["front", Vector3(0.05, 0.05, -0.45)], ["fp", Vector3(0.04, 0.2, 0.42)]]:
			cam.look_at_from_position(root.position + v[1], root.position + Vector3(0, -0.04, 0.04), Vector3.UP)
			await _frames(4)
			await _shot("arms_g%d_%s" % [grip, v[0]])
	get_tree().quit()


# ------------------------------------------------------------------ отладка: цикл ходьбы бота (--walkshot)
func _walkshot() -> void:
	menu.show_panel("")
	var base := Vector3(0, 400, 0)
	var floor_mi := MeshInstance3D.new()
	var pm := PlaneMesh.new()
	pm.size = Vector2(10, 10)
	floor_mi.mesh = pm
	floor_mi.position = base
	world.add_child(floor_mi)
	var e := Enemy.new()
	e.setup({"pos": base, "yaw": 0.0, "kind": 0, "route": PackedVector3Array(), "hold": true})
	world.add_child(e)
	await _frames(2)
	e.set_physics_process(false)
	var cam := Camera3D.new()
	cam.fov = 35.0
	world.add_child(cam)
	cam.current = true
	for sp in [1.6, 4.4]:
		e.velocity = Vector3(0, 0, -sp)
		await _frames(30)
		for k in 6:
			await _frames(3)
			cam.look_at_from_position(base + Vector3(3.2, 1.0, k * 0.05), base + Vector3(0, 0.9, 0), Vector3.UP)
			await _frames(2)
			await _shot("walk_%d_%d" % [int(sp * 10), k])
	get_tree().quit()


## Точка переноса бессмертного игрока в тестах: раньше бралась высота врага + 0.5 м, и на склоне
## (земля выше врага) игрок оказывался под рельефом. Теперь луч сверху вниз — на верх земли/крыши.
func _test_hop(at: Vector3) -> Vector3:
	var top := Vector3(at.x, maxf(at.y, level.ground(at.x, at.z)) + 40.0, at.z)
	var q := PhysicsRayQueryParameters3D.create(top, Vector3(at.x, -100.0, at.z), 1)
	var hit := get_viewport().world_3d.direct_space_state.intersect_ray(q)
	if hit:
		return (hit.position as Vector3) + Vector3(0, 0.3, 0)
	return Vector3(at.x, level.ground(at.x, at.z) + 0.3, at.z)


# ------------------------------------------------------------------ тест машин (--vehtest)
## Сценарий: 1) игрок садится в ближайшую свободную машину и ездит (клавиатура W/S/A/D через Input.action_press,
## затем «сенсорный» ввод t_move), печатает скорость/смещение/наклон/высоту над землёй, выходит;
## 2) патрули ИИ: едут ли, не застревают ли, не улетают ли (вдали — кинематика, вблизи — физика);
## 3) стрельба по машине до взрыва и высадка экипажа. Снимки test_veh_*.png. Аргументы: --map=N.
func _veh_nearest_free(from: Vector3) -> Vehicle:
	var best: Vehicle = null
	for v in Game.vehicles:
		if v.is_free() and (best == null or v.global_position.distance_to(from) < best.global_position.distance_to(from)):
			best = v
	return best


func _phys_secs(sec: float) -> void:
	var f0 := Engine.get_physics_frames()
	while Engine.get_physics_frames() - f0 < int(sec * Engine.physics_ticks_per_second):
		await get_tree().process_frame


func _veh_state(v: Vehicle) -> String:
	var gy := level.ground(v.global_position.x, v.global_position.z)
	return "%s (%.0f, %.0f) v=%.1f км/ч up=%.2f над землёй %.2f к=%d/%d газ=%.1f/%.0f торм=%.0f курс=%.0f" % [v.vid, v.global_position.x, v.global_position.z, v.speed * 3.6, v.global_transform.basis.y.y, v.global_position.y - gy, v.wheels.filter(func(w): return w.is_in_contact()).size(), v.wheels.size(), v.throttle_in, v.engine_force, v.brake, rad_to_deg(atan2(v.global_transform.basis.z.x, v.global_transform.basis.z.z))]


func _veh_drive(p: Player, best: Vehicle, label: String, kb: bool) -> void:
	var phases := [["газ", Vector2(0, 1), 4.0], ["газ+вправо", Vector2(0.7, 1), 2.5], ["газ+влево", Vector2(-0.7, 1), 2.5], ["тормоз", Vector2(0, -1), 2.0], ["назад", Vector2(0, -1), 2.5]]
	var k := 1
	for ph in phases:
		var mv: Vector2 = ph[1]
		if kb:
			Input.action_release("move_forward")
			Input.action_release("move_back")
			Input.action_release("move_left")
			Input.action_release("move_right")
			if mv.y > 0.0:
				Input.action_press("move_forward")
			elif mv.y < 0.0:
				Input.action_press("move_back")
			if mv.x > 0.0:
				Input.action_press("move_right")
			elif mv.x < 0.0:
				Input.action_press("move_left")
		else:
			p.t_move = mv
		var pf0 := Engine.get_physics_frames()
		var pos0 := best.global_position
		# время — в тиках физики (под программным GL кадры редкие, настенные часы врут)
		while Engine.get_physics_frames() - pf0 < int(float(ph[2]) * Engine.physics_ticks_per_second):
			p.hp = 100000.0
			await get_tree().process_frame
		print("VEH %s %-11s %s смещение %.1f м руль %.2f" % [label, ph[0], _veh_state(best), best.global_position.distance_to(pos0), best.steering])
		if not kb:
			await _shot("veh_%s_%d" % [label, k])
		k += 1
	for a in ["move_forward", "move_back", "move_left", "move_right"]:
		Input.action_release(a)
	p.t_move = Vector2.ZERO


## Сколько вызовов отрисовки добавляет одна машина: кадр с ней и с скрытой, вблизи (10 м) и вдали (120 м).
func _veh_draws() -> void:
	var p: Player = Game.player
	# точки обзора: двор базы (много машин рядом), поле (машины вдали)
	for vp in [[Vector3(-8, 0, 12), Vector3(1, 0, -0.2)], [Vector3(-8, 0, 12), Vector3(-1, 0, 0.3)], [Vector3(60, 0, 40), Vector3(1, 0, 0)], [Vector3(150, 0, 20), Vector3(-1, 0, 0)]]:
		p.global_position = _test_hop(vp[0])
		await _frames(6)
		var dirv: Vector3 = vp[1]
		_aim(p, p.cam.global_position + dirv * 50.0)
		var nn := 0
		var nf := 0
		for v in Game.vehicles:
			var rel: Vector3 = v.global_position - p.cam.global_position
			var d := rel.length()
			if d < 450.0 and rel.normalized().dot(dirv) > 0.55:
				if d < 55.0:
					nn += 1
				else:
					nf += 1
		var res := []
		for vis in [true, false]:
			for v in Game.vehicles:
				v.visible = vis
			await _frames(6)
			_aim(p, p.cam.global_position + dirv * 50.0)
			await _frames(2)
			var tot := 0.0
			for i in 8:
				await RenderingServer.frame_post_draw
				tot += float(RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME))
			res.append(tot / 8.0)
			if vis:
				await _shot("veh_draw_%d_%d" % [int(vp[0].x), int(dirv.x)])
		for v in Game.vehicles:
			v.visible = true
		print("VEH вызовы: из точки ", vp[0], " машин вблизи (<55 м) ", nn, ", вдали ", nf, ": с машинами ", res[0], ", без ", res[1], ", разница ", res[0] - res[1])
	get_tree().quit()


func _vehtest() -> void:
	var p: Player = Game.player
	p.hp = 100000.0
	await _frames(30)
	if "--vehdraw" in OS.get_cmdline_user_args():
		await _veh_draws()
		return
	print("VEH карта: ", level.get_class(), "  машин: ", Game.vehicles.size(), " (ИИ: ", Game.vehicles.filter(func(v): return v.ai).size(), ")")
	var best := _veh_nearest_free(p.global_position)
	if best == null:
		print("VEH нет свободной машины")
		get_tree().quit()
		return
	print("VEH садимся: ", best.vid, " в ", best.global_position.distance_to(p.global_position), " м")
	p.global_position = best.exit_point()
	await _frames(5)
	await _shot("veh_00_out")
	p.enter_vehicle(best)
	await _frames(20)
	await _shot("veh_01_in")
	if not "--vehai" in OS.get_cmdline_user_args():
		await _veh_drive(p, best, "kb", true)
		await _veh_drive(p, best, "touch", false)
	if "--vehquick" in OS.get_cmdline_user_args():
		get_tree().quit()
		return
	p.t_interact = true
	await _frames(3)
	p.t_interact = false
	await _frames(10)
	print("VEH вышли: в машине=", p.vehicle != null, " поз. игрока ", p.global_position, " расст. до машины ", p.global_position.distance_to(best.global_position))
	# --- ИИ-патрули: сначала игрок далеко (кинематика), затем рядом (физика)
	var ais: Array = Game.vehicles.filter(func(v): return v.ai)
	for v in ais:
		print("VEH ИИ старт: ", v.ai_debug())
	# игрок — в точку, наиболее удалённую от ИИ-машин (чтобы они не заметили и не высадились сразу)
	var far_pt := Vector3.ZERO
	var far_d := -1.0
	for cand in [Vector3(0, 0, 0), Vector3(0, 0, 300), Vector3(-300, 0, 300), Vector3(300, 0, 300), Vector3(0, 0, -300), Vector3(-300, 0, -300), Vector3(300, 0, 300)]:
		var md := 1e9
		for v in ais:
			md = minf(md, v.global_position.distance_to(cand))
		if md > far_d and absf(cand.x) < level.play_half - 20.0 and absf(cand.z) < level.play_half - 20.0:
			far_d = md
			far_pt = cand
	p.global_position = _test_hop(far_pt)
	print("VEH игрок ушёл в ", far_pt, " (до ближайшей ИИ-машины ", snappedf(far_d, 1.0), " м)")
	var start := {}
	for v in ais:
		start[v] = v.global_position
		v.odo = 0.0
	var maxfly := 0.0
	for i in 6:
		await _phys_secs(10.0)
		p.hp = 100000.0
		for v in ais:
			if is_instance_valid(v) and not v.dead:
				maxfly = maxf(maxfly, v.global_position.y - level.ground(v.global_position.x, v.global_position.z))
		if i % 2 == 1:
			for v in ais:
				print("VEH ИИ(вдали) ", v.ai_debug())
	for v in ais:
		print("VEH ИИ ", v.vid, " проехал ", snappedf(v.global_position.distance_to(start[v]), 0.1), " м (по прямой), пробег ", snappedf(v.odo, 1.0), " м, кин=", v._kin, " состояние=", v.ai_state)
	print("VEH ИИ макс. высота над землёй (кинематика): ", snappedf(maxfly, 0.01))
	# --- ближайший патруль вблизи (физика): игрок стоит в стороне от дороги
	var near: Vehicle = null
	for v in ais:
		if v.ai and v.ai_state == 0 and not v.dead:
			near = v
			break
	if near != null:
		# --vehspot=x,z: поставить ИИ-машину в точку (для проверки застреваний), ехать к ближайшей точке маршрута по ходу -x
		for a in OS.get_cmdline_user_args():
			if a.begins_with("--vehspot="):
				var xz := a.substr(10).split(",")
				var sp := Vector3(float(xz[0]), 0, float(xz[1]))
				sp.y = level.ground(sp.x, sp.z) + 0.8
				var bi := 0
				var bd := 1e9
				for k in near.route.size():
					var dd := Vector2(near.route[k].x - sp.x, near.route[k].z - sp.z).length()
					if dd < bd:
						bd = dd
						bi = k
				near.route_dir = -1
				near.route_i = clampi(bi - 1, 0, near.route.size() - 1)
				var tgt0: Vector3 = near.route[near.route_i]
				near.global_transform = Transform3D(Basis.looking_at(Vector3(tgt0.x - sp.x, 0, tgt0.z - sp.z).normalized(), Vector3.UP), sp)
				near.linear_velocity = Vector3.ZERO
				near.angular_velocity = Vector3.ZERO
				near._kin = false
				near.freeze = false
		var side := (-near.global_transform.basis.z).cross(Vector3.UP).normalized()
		p.global_position = _test_hop(near.global_position + side * 120.0 + (-near.global_transform.basis.z) * 40.0)
		maxfly = 0.0
		var pos0 := near.global_position
		for i in 12:
			await _phys_secs(2.0)
			p.hp = 100000.0
			maxfly = maxf(maxfly, near.global_position.y - level.ground(near.global_position.x, near.global_position.z))
			print("VEH ИИ(рядом) ", near.ai_debug())
			if i == 3:
				await _shot("veh_ai_road")
			if i == 11 and near.global_position.distance_to(pos0) < 200.0:
				var sd := (-near.global_transform.basis.z).cross(Vector3.UP).normalized()
				p.global_position = _test_hop(near.global_position + sd * 14.0)
				await _frames(5)
				_aim(p, near.global_position + Vector3(0, 1, 0))
				await _frames(3)
				await _shot("veh_ai_stuck")
		print("VEH ИИ рядом проехал ", snappedf(near.global_position.distance_to(pos0), 0.1), " м, макс. над землёй ", snappedf(maxfly, 0.01), " up=", snappedf(near.global_transform.basis.y.y, 0.01))
	else:
		print("VEH нет ИИ-машины в состоянии «едет»")
	if "--vehstop" in OS.get_cmdline_user_args():
		get_tree().quit()
		return
	# --- стрельба до взрыва
	var tgt: Vehicle = null
	for v in ais:
		if is_instance_valid(v) and v.ai and not v.dead and not v.crew.is_empty():
			tgt = v
			break
	if tgt == null:
		tgt = _veh_nearest_free(p.global_position)
	if tgt != null:
		# точка стрельбы в 22 м с прямой видимостью (раньше всегда с юга — цель часто стояла за стеной/забором
		# деревни, и итог «взорвана» зависел от того, где машину застала проверка)
		var space := get_viewport().world_3d.direct_space_state
		var tp := tgt.global_position
		for k in 12:
			var a := TAU * k / 12.0 + PI * 0.5
			p.global_position = _test_hop(tp + Vector3(cos(a), 0, sin(a)) * 22.0)
			await _frames(2)
			var rq := PhysicsRayQueryParameters3D.create(p.cam.global_position, tp + Vector3(0, 1.0, 0), Game.L_WORLD | Game.L_FENCE)
			var hh := space.intersect_ray(rq)
			if hh.is_empty() or hh.collider == tgt:
				break
		await _frames(10)
		var crew0 := Game.enemies.size()
		print("VEH цель: ", tgt.vid, " hp=", tgt.hp, "/", tgt.hp_max, " ai=", tgt.ai, " экипаж=", tgt.crew.size())
		var shots := 0
		var seen_stop := false
		var t0 := Time.get_ticks_msec()
		var pf1 := Engine.get_physics_frames()
		while not tgt.dead and Engine.get_physics_frames() - pf1 < 40 * int(Engine.physics_ticks_per_second):
			p.hp = 100000.0
			_aim(p, tgt.global_position + Vector3(0, 1.0, 0))
			# очередями по времени игры (2 с огня / 1 с пауза), а не по кадрам: при медленном программном рендере
			# кадров за 40 с мало, и «по кадрам» стрельба почти не шла
			p.t_fire = fmod(float(Engine.get_physics_frames() - pf1) / Engine.physics_ticks_per_second, 3.0) < 2.0
			shots += 1
			await get_tree().process_frame
			if tgt.ai_state == 1 and not seen_stop:
				seen_stop = true
				print("VEH экипаж высадился/тревога: врагов ", Game.enemies.size(), " (было ", crew0, "), машина hp=", int(tgt.hp))
			if shots == 60:
				await _shot("veh_shoot")
		p.t_fire = false
		print("VEH цель взорвана: ", tgt.dead, " за ", snappedf(float(Engine.get_physics_frames() - pf1) / Engine.physics_ticks_per_second, 0.1), " с игры")
		await _frames(8)
		await _shot("veh_boom")
		await _frames(60)
		await _shot("veh_wreck")
		print("VEH врагов было ", crew0, " стало ", Game.enemies.size())
	# --- взрыв машины С экипажем (без предварительной тревоги): выживает каждый второй, раненый
	var tv: Vehicle = null
	for v in ais:
		if is_instance_valid(v) and v.ai and not v.dead and not v.crew.is_empty():
			tv = v
			break
	if tv != null:
		var n_crew: int = tv.crew.size()
		var n0 := Game.enemies.size()
		tv.explode(true)
		await _frames(5)
		var hurt := 0
		for e in Game.enemies:
			if is_instance_valid(e) and e.hp < 100.0 and e.global_position.distance_to(tv.global_position) < 8.0:
				hurt += 1
		print("VEH взрыв с экипажем: экипаж ", n_crew, ", врагов было ", n0, " стало ", Game.enemies.size(), ", раненых рядом ", hurt, ", экипаж в машине ", tv.crew.size())
	else:
		print("VEH взрыв с экипажем: нет ИИ-машины с экипажем")
	get_tree().quit()


# ------------------------------------------------------------------ замер нагрузки (--bench)
## Повторяемый замер: камера по очереди в фиксированных точках, печатает вызовы отрисовки и треугольники
## (среднее за 20 кадров). Расстановка фиксирована (Game.test_mode). Для сравнения оптимизаций.
func _bench() -> void:
	var p: Player = Game.player
	var views := [["снаружи, вид на базу", Vector3(95, 0, 95), Vector3(0, 3, 0)],
		["двор, на север", Vector3(0, 0, -5), Vector3(0, 3, -60)],
		["у штаба, на восток", Vector3(-18, 0, -30), Vector3(40, 3, -30)],
		["у ангара, на запад", Vector3(50, 0, 30), Vector3(-30, 3, 20)],
		["с юга издалека", Vector3(0, 0, 150), Vector3(0, 3, 0)]]
	var shots := "--viewshot" in OS.get_cmdline_user_args()
	if shots:
		# дополнительные виды для оценки графики: здания вблизи, горизонт
		views.append_array([["штаб вблизи", Vector3(-14, 0, -24), Vector3(-30, 4, -42)],
			["казармы вблизи", Vector3(14, 0, -32), Vector3(26, 2.5, -48)],
			["ангар вблизи", Vector3(22, 0, 40), Vector3(38, 3, 22)],
			["горизонт с холма", Vector3(-118, 0, -70), Vector3(150, 10, 150)]])
	var lv: Array = level.bench_views()
	if not lv.is_empty():
		views = lv
	# --only=3,11 — только эти точки (номера с 0), чтобы быстро перемерить худшие
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			var sel := []
			for s in a.substr(7).split(","):
				if s.is_valid_int() and int(s) < views.size():
					sel.append(views[int(s)])
			views = sel
	var td := 0
	var tp := 0
	if "--atlasdump" in OS.get_cmdline_user_args():
		await _frames(10)
		var aimg := (UiBatch.atlas as ImageTexture).get_image()
		aimg.clear_mipmaps()
		aimg.save_png("user://atlas.png")
		await _shot("hud_atlas")
		get_tree().quit()
		return
	if "--covershot" in OS.get_cmdline_user_args():
		# снимки укрытий в поле: стоим за укрытием, смотрим на базу
		var spots: Array = level._cover_spots
		print("COVER опорных точек: ", level.field_cover_count)
		var k := 0
		for i in range(0, spots.size(), 2):
			var cs: Vector3 = spots[i]
			var dirv := Vector2(-cs.x, -9.0 - cs.y).normalized()
			p.global_position = _test_hop(Vector3(cs.x - dirv.x * 9.0, 0, cs.y - dirv.y * 9.0))
			p.velocity = Vector3.ZERO
			_aim(p, Vector3(cs.x, level.ground(cs.x, cs.y) + 1.0, cs.y))
			await _frames(20)
			await _shot("cover_%d" % k)
			k += 1
			if k >= 12:
				break
		get_tree().quit()
		return
	if "--noshadow" in OS.get_cmdline_user_args():
		level.sun.shadow_enabled = false
	for a in OS.get_cmdline_user_args():
		# --lod=N — принудительный порог LOD (проверка, работает ли LOD мешей в этом рендере)
		if a.begins_with("--lod="):
			get_viewport().mesh_lod_threshold = float(a.substr(6))
			print("BENCH порог LOD = ", get_viewport().mesh_lod_threshold)
	if "--nohud" in OS.get_cmdline_user_args():
		hud.visible = false
	for a in OS.get_cmdline_user_args():
		# --hide=map,touch,canvas,vignette — скрыть части интерфейса (замер их цены)
		if a.begins_with("--hide="):
			for part in a.substr(7).split(","):
				var nd = hud.get(part)
				if nd is CanvasItem:
					(nd as CanvasItem).visible = false
	# бессмертие сразу: с --only первая точка может оказаться среди врагов (игрок погибал до замера)
	p.hp = 100000.0
	for v in views:
		var at: Vector3 = v[1]
		p.hp = 100000.0
		p.global_position = _test_hop(at)
		p.velocity = Vector3.ZERO
		_aim(p, v[2] + Vector3(0, level.ground(v[2].x, v[2].z), 0))
		await _frames(25)
		var d := 0.0
		var pr := 0.0
		for i in 20:
			p.hp = 100000.0
			p.global_position = _test_hop(at)
			_aim(p, v[2] + Vector3(0, level.ground(v[2].x, v[2].z), 0))
			await get_tree().process_frame
			d += Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
			pr += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		print("BENCH %-24s draw=%4d prim=%4dk" % [v[0], int(d / 20.0), int(pr / 20000.0)])
		if shots:
			await _shot("view_%d" % views.find(v))
		if "--uidebug" in OS.get_cmdline_user_args():
			print("UI атлас=", UiBatch.atlas != null, " msdf=", UiBatch.is_msdf(hud.font), " шрифт=", hud.font)
		if "--drawdump" in OS.get_cmdline_user_args():
			draw_dump(v[0])
		if "--trisplit" in OS.get_cmdline_user_args():
			await _tri_split(v[0], at, v[2])
		td += int(d / 20.0)
		tp += int(pr / 20000.0)
	print("BENCH ИТОГО (среднее)          draw=%4d prim=%4dk" % [td / views.size(), tp / views.size()])
	get_tree().quit()


## -- --bench --trisplit: откуда треугольники. Каждая группа геометрии (как в --drawdump) по очереди скрывается,
## разница счётчика движка (вместе с тенями и LOD) — её настоящая цена в этом виде. Плюс цена теней.
func _tri_split(tag: String, at: Vector3, look: Vector3) -> void:
	var p: Player = Game.player
	var prims := func() -> float:
		var s0 := 0.0
		for i in 4:
			p.hp = 100000.0
			p.global_position = _test_hop(at)
			_aim(p, look + Vector3(0, level.ground(look.x, look.z), 0))
			await get_tree().process_frame
			if i >= 2:
				s0 += Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME)
		return s0 / 2.0
	var base: float = await prims.call()
	var groups := {}
	var stack: Array[Node] = [world]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for ch in n.get_children():
			stack.append(ch)
		if n is GeometryInstance3D and (n as GeometryInstance3D).visible:
			var psc: Script = n.get_parent().get_script()
			var key := String(n.name).rstrip("0123456789_@").left(20) + " <" + (psc.resource_path.get_file() if psc else String(n.get_parent().name).rstrip("0123456789_@").left(14)) + ">"
			if String(n.name).begins_with("@"):
				# безымянные: различаем по текстуре/шейдеру первого материала и режиму тени
				var gi := n as GeometryInstance3D
				var m0: Material = gi.material_override
				var msh: Mesh = (gi as MeshInstance3D).mesh if gi is MeshInstance3D else ((gi as MultiMeshInstance3D).multimesh.mesh if gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh else null)
				if m0 == null and msh and msh.get_surface_count() > 0:
					m0 = msh.surface_get_material(0)
				var tx := "?"
				if m0 is BaseMaterial3D and (m0 as BaseMaterial3D).albedo_texture:
					tx = (m0 as BaseMaterial3D).albedo_texture.resource_path.get_file().left(16)
				elif m0 is ShaderMaterial:
					tx = "sh:" + (m0 as ShaderMaterial).shader.resource_path.get_file().left(12)
				key += " [%s%s]" % [tx, " тень" if gi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY else ""]
			if not groups.has(key):
				groups[key] = []
			(groups[key] as Array).append(n)
	var res := []
	for k in groups:
		for g in groups[k]:
			(g as GeometryInstance3D).visible = false
		var v: float = await prims.call()
		for g in groups[k]:
			(g as GeometryInstance3D).visible = true
		if base - v > 2000.0:
			res.append([k, base - v, (groups[k] as Array).size()])
	res.sort_custom(func(a, b): return a[1] > b[1])
	var sh := level.sun.shadow_enabled
	level.sun.shadow_enabled = false
	var nos: float = await prims.call()
	level.sun.shadow_enabled = sh
	print("TRISPLIT %s: всего %dk, тени %dk" % [tag, int(base / 1000.0), int((base - nos) / 1000.0)])
	for r in res.slice(0, 18):
		print("  %-64s узлов=%4d  %6dk" % [r[0], r[2], int(r[1] / 1000.0)])


# ------------------------------------------------------------------ тест утечки памяти (кнопка в настройках)
## Бессмертный игрок воюет, а режимы сглаживания/свечения по очереди меняются на 15 с; в отчёт пишется
## прирост памяти (PSS) за каждую фазу — так видно, что именно «течёт» на телефоне.
func _leaktest() -> void:
	var p: Player = Game.player
	# 1.6 показал: течёт только 3D-рендер, а после сбоя буфера MSAA рост прекратился.
	# 1.7 проверяет догадку: новый режим (свой FXAA), без сглаживания, свечение, старый MSAA 2x, контроль.
	var glow_on := bool(Settings.data.glow)
	var phases := ["FXAA, без MSAA (новый режим)", "сглаживание выкл",
		"свечение " + ("выкл" if glow_on else "вкл"), "MSAA 2x (старый режим)", "FXAA (контроль после MSAA)"]
	Blackbox.event("ТЕСТ ПАМЯТИ 2: старт, свечение %s, масштаб %.2f" % ["вкл" if glow_on else "выкл", Settings.dyn_scale])
	hud.show_message("Тест памяти: 1,5 минуты, ничего не нажимайте", 6.0)
	var idx := 0
	for ph in phases.size():
		# вернуть обычный режим
		Settings.aa_test_off = false
		Settings.apply()
		level.apply_quality()
		match ph:
			1:
				Settings.aa_test_off = true
			2:
				level.env.glow_enabled = not glow_on
			3:
				Settings.aa_test_off = true
				get_viewport().msaa_3d = Viewport.MSAA_2X
		# сразу в бой: иначе первые до 10 с фазы игрок мог стоять далеко от врагов
		var live0: Array = Game.enemies.filter(func(x): return is_instance_valid(x) and x.alive())
		if not live0.is_empty():
			var e0: Enemy = live0[idx % live0.size()]
			p.global_position = _test_hop(e0.global_position + Vector3(randf_range(-6, 6), 0.0, randf_range(14, 22)))
		await _frames(30)
		var m0 := Blackbox.pss_mb()
		var t0 := Time.get_ticks_msec()
		var f0 := Engine.get_process_frames()
		while Time.get_ticks_msec() - t0 < 15000:
			await get_tree().process_frame
			if not is_instance_valid(p) or Game.player != p:
				Settings.aa_test_off = false
				Settings.apply()
				return
			p.hp = 100000.0
			var live: Array = Game.enemies.filter(func(x): return is_instance_valid(x) and x.alive())
			if live.is_empty():
				Blackbox.note("ТЕСТ: враги кончились — фаза короче, цифры неточные")
				break
			var e2: Enemy = live[idx % live.size()]
			if Engine.get_process_frames() % 300 == 0:
				idx += 1
				p.global_position = _test_hop(e2.global_position + Vector3(randf_range(-6, 6), 0.0, randf_range(14, 22)))
			_aim(p, e2.global_position + Vector3(0, 1.2, 0))
			p.t_fire = (Engine.get_process_frames() % 40) < 20
			if Engine.get_process_frames() % 500 == 0:
				p.weapons.refill()
		var dt := (Time.get_ticks_msec() - t0) / 1000.0
		var m1 := Blackbox.pss_mb()
		var fps := (Engine.get_process_frames() - f0) / maxf(0.1, dt)
		Blackbox.note("ТЕСТ фаза %d «%s» (FXAA %s, MSAA %d): память %d -> %d МБ, %+.1f МБ/с, %.1f МБ/кадр*1000, fps %.0f" % [
			ph, phases[ph], "да" if Settings.fxaa_on() else "нет", get_viewport().msaa_3d, m0, m1, (m1 - m0) / maxf(0.1, dt), (m1 - m0) / maxf(1.0, fps * dt) * 1000.0, fps])
	Settings.aa_test_off = false
	Settings.apply()
	level.apply_quality()
	p.t_fire = false
	Blackbox.event("ТЕСТ ПАМЯТИ 2: конец")
	hud.show_message("Тест памяти завершён. Сохраните отчёт в настройках", 8.0)


## Грубая оценка проходов теней: тенеотбрасыватели, чья коробка ближе дальности теней к камере (без учёта
## направления света и слоёв), по группам. Только для разработки (--drawdump --shadowdump).
func _shadow_dump(cam: Camera3D) -> void:
	var cp := cam.global_position
	var sd: float = level.sun.directional_shadow_max_distance
	var groups := {}
	var stack: Array[Node] = [self]
	var total := 0
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for ch in n.get_children():
			stack.append(ch)
		if not (n is GeometryInstance3D) or not (n as GeometryInstance3D).is_visible_in_tree():
			continue
		var gi := n as GeometryInstance3D
		if gi.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			continue
		var aabb: AABB = gi.global_transform * gi.get_aabb()
		var c := aabb.get_center()
		var dist := maxf(0.0, c.distance_to(cp) - aabb.size.length() * 0.5)
		if dist > sd:
			continue
		if gi.visibility_range_end > 0.0 and c.distance_to(cp) > gi.visibility_range_end + gi.visibility_range_end_margin:
			continue
		var surf := 1
		if gi is MeshInstance3D and (gi as MeshInstance3D).mesh:
			surf = (gi as MeshInstance3D).mesh.get_surface_count()
		elif gi is MultiMeshInstance3D and (gi as MultiMeshInstance3D).multimesh and (gi as MultiMeshInstance3D).multimesh.mesh:
			surf = (gi as MultiMeshInstance3D).multimesh.mesh.get_surface_count()
		var psc: Script = gi.get_parent().get_script()
		var key := String(gi.name).rstrip("0123456789_@").left(24) + " <" + (psc.resource_path.get_file() if psc else String(gi.get_parent().name).left(14)) + "> " + gi.get_class()
		if not groups.has(key):
			groups[key] = [0, 0]
		groups[key][0] += 1
		groups[key][1] += surf
		total += surf
	print("=== SHADOWDUMP дальность %.0f м: тенеотбрасывателей (поверхностей) %d" % [sd, total])
	var keys := groups.keys()
	keys.sort_custom(func(a, b): return groups[a][1] > groups[b][1])
	for k in keys.slice(0, 20):
		print("  %-60s узлов=%4d поверхн=%4d" % [k, groups[k][0], groups[k][1]])


# ------------------------------------------------------------------ проверка проходимости дорог (--roadcheck)
## Идёт вдоль каждой дороги с шагом 3 м и ставит коробку размером с машину (3.2 x 1 x 4 м, на 0.8 м над землёй; рельеф, границу и машины не считает):
## печатает, что с ней пересекается (слои мира и забора) — кусты, камни, стволы на полотне.
func _roadcheck() -> void:
	await _frames(20)
	var space := level.get_world_3d().direct_space_state
	var box := BoxShape3D.new()
	box.size = Vector3(3.2, 1.0, 4.0)
	var bad := 0
	for ri in level.roads.size():
		var line: PackedVector2Array = level.roads[ri]
		var nb := 0
		for i in line.size() - 1:
			var a := line[i]
			var b := line[i + 1]
			var dir := (b - a).normalized()
			var t := 0.0
			while t < a.distance_to(b):
				var c := a + dir * t
				t += 3.0
				var gy := level.ground(c.x, c.y)
				var q := PhysicsShapeQueryParameters3D.new()
				q.shape = box
				q.transform = Transform3D(Basis.looking_at(Vector3(dir.x, 0, dir.y), Vector3.UP), Vector3(c.x, gy + 1.3, c.y))
				q.collision_mask = Game.L_WORLD | Game.L_FENCE
				var hits := space.intersect_shape(q, 8).filter(func(h): return not (h.collider is VehicleBody3D) and String(h.collider.name) != "terrain" and String(h.collider.name) != "bounds")
				if not hits.is_empty():
					nb += 1
					if nb <= 12:
						var col: Object = hits[0].collider
						print("ROADCHK дорога %d (%.0f, %.0f): %s %s surf=%s" % [ri, c.x, c.y, col.get_class(), col.name, str(col.get_meta("surf", "?"))])
		bad += nb
		print("ROADCHK дорога %d: препятствий на полотне %d" % [ri, nb])
	print("ROADCHK всего: ", bad)
	get_tree().quit()
