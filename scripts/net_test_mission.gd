class_name NetTestMission
extends RefCounted
## Сценарий сетевого автотеста «миссия» (`-- --nettest=host|client --scenario=mission`, tools/nettest.sh --scenario=mission):
## задача клиента засчитана у хоста, остальные задачи по событиям, подсумок, гранаты (взрыв в точке хоста),
## гибель клиента и возрождение у хоста, эвакуация обоих -> итоги у обоих, выход хоста -> сообщение клиенту.
## Вызывается из NetTest (там _log/_need/_expect/_send...), чтобы основной сценарий не ломать.

var t: NetTest
var net: Node


func _init(test: NetTest) -> void:
	t = test
	net = test.net


func _mis() -> Mission:
	return Game.mission


func _obj(id: String) -> Dictionary:
	return _mis()._obj(id)


func _first_charge() -> String:
	for o in _mis().objectives:
		if String(o.id) != "lz" and String(o.id) != "intel":
			return String(o.id)
	return ""


# ------------------------------------------------------------------ хост
func run_host() -> void:
	var map_id := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--map="):
			map_id = int(a.get_slice("=", 1))
	net.set("my_name", "ТестХост")
	if int(net.call("host")) != OK:
		t._fail("создание игры", "Net.host вернул ошибку")
		return
	t._ok("создание игры")
	if not await t._need("клиент подключился", func(): return net.get("players").size() >= 2, 120.0):
		return
	await t._secs(1.0)
	net.call("start_match", map_id)
	if not await t._need("матч запущен (мир построен)", t._in_match, 200.0):
		return
	var hp: Player = Game.player
	hp.hp = 100000.0
	if await t._expect("ready", 90.0) == null:
		t._fail("готовность клиента", "нет сообщения ready")
		return
	if not await t._need("аватар клиента у хоста", func(): return t._avatar() != null, 30.0):
		return
	var cid := 0
	for id in net.get("players"):
		if id != 1:
			cid = int(id)

	# 1. клиент берёт разведданные -> у хоста засчитано
	var d1: Variant = await t._expect("intel", 120.0)
	if d1 == null:
		t._fail("клиент: разведданные", "нет сообщения intel")
		return
	if not await t._need("разведданные клиента засчитаны у хоста", func(): return bool(_obj("intel").done), 20.0):
		return
	# 2. заряд: установка клиентом и подрыв у обоих
	var d2: Variant = await t._expect("charge", 120.0)
	if d2 == null:
		t._fail("клиент: заряд", "нет сообщения charge")
		return
	if not await t._need("заряд клиента: цель %s уничтожена у хоста" % String(d2.id), func(): return bool(_obj(String(d2.id)).done), 30.0):
		return
	# 3. остальные задачи хост выполняет сам — у клиента события должны сойтись
	for o in _mis().objectives:
		if String(o.id) != "lz" and not bool(o.done):
			_mis().host_act(String(o.id))
	if not await t._need("все задачи выполнены у хоста, эвакуация открыта", func(): return not bool(_obj("lz").locked), 40.0):
		return
	t._send("objs", {})
	var od: Variant = await t._expect("objs_ok", 30.0)
	if od == null or not bool(od.ok):
		t._fail("задачи у клиента совпали", "клиент: %s" % str(od))
		return
	t._ok("задачи у клиента совпали с хостом")

	# 4. подсумок: хост кладёт у клиента, подбирает клиент (хост подтверждает)
	var pk: Variant = await t._expect("pick_ready", 30.0)
	if pk == null:
		t._fail("подсумок", "нет pick_ready")
		return
	var av: Node3D = t._avatar()
	_mis()._pid_next += 1
	var pid: int = _mis()._pid_next
	var at: Vector3 = av.global_position + Vector3(0.3, 0.1, 0.3)
	net.call("pickup_drop", pid, at, 0.0)
	_mis().make_pickup(at, 0.0, pid)
	var pr: Variant = await t._expect("pick_done", 30.0)
	if pr == null or not bool(pr.ok):
		t._fail("подсумок подобран клиентом", str(pr))
		return
	if not await t._need("подсумок убран у хоста", func():
		for n in Game.pickups:
			if is_instance_valid(n) and int(n.get_meta("pid", 0)) == pid:
				return false
		return true, 10.0):
		return

	# 5. гранаты: бросает клиент, потом хост; точка взрыва у клиента = точке хоста
	var b0: int = int(net.get("boom_n"))
	var gc: Variant = await t._expect("gren_c", 60.0)
	if gc == null:
		t._fail("граната клиента", "нет gren_c")
		return
	if not await t._need("взрыв гранаты клиента у хоста", func(): return int(net.get("boom_n")) > b0, 15.0):
		return
	var hb: Vector3 = net.get("boom_pos")
	var cb: Vector3 = gc.pos
	if hb.distance_to(cb) > 0.05:
		t._fail("взрыв в точке хоста", "хост %s клиент %s" % [str(hb), str(cb)])
		return
	t._ok("взрыв гранаты клиента в точке хоста у обоих", "%.2f м" % hb.distance_to(cb))
	t._send("host_gren", {})
	b0 = int(net.get("boom_n"))
	hp.weapons.grenades = 3
	hp.weapons.throw_grenade()
	if not await t._need("взрыв гранаты хоста", func(): return int(net.get("boom_n")) > b0, 15.0):
		return
	var hb2: Vector3 = net.get("boom_pos")
	var gh: Variant = await t._expect("gren_h", 30.0)
	if gh == null or (gh.pos as Vector3).distance_to(hb2) > 0.05:
		t._fail("взрыв гранаты хоста у клиента", str(gh))
		return
	t._ok("взрыв гранаты хоста в той же точке у клиента")

	# 6. гибель клиента (урон через хост) -> возрождение у хоста
	await t._secs(1.0)
	t._send("die", {})
	net.call("damage_peer", cid, 10000000.0, hp.global_position)
	if not await t._need("клиент погиб (у хоста аватар мёртв)", func(): return t._avatar() != null and t._avatar().dead, 10.0):
		return
	var rs: Variant = await t._expect("respawned", 40.0)
	if rs == null or not bool(rs.ok):
		t._fail("клиент возродился", str(rs))
		return
	var near: float = (rs.pos as Vector3).distance_to(hp.global_position)
	if near > 8.0:
		t._fail("возрождение рядом с хостом", "%.1f м" % near)
		return
	t._ok("клиент возродился рядом с хостом", "%.1f м, здоровье %d, ждал %.1f с" % [near, int(rs.hp), float(rs.wait)])
	if not await t._need("аватар клиента снова жив", func(): return t._avatar() != null and not t._avatar().dead, 10.0):
		return

	# 7. эвакуация: сначала хост один (клиент видит «ждём»), потом клиент
	var lz: Vector3 = _obj("lz").pos
	hp.global_position = lz + Vector3(1.0, 0.5, 0.0)
	t._send("evac1", {})
	var w: Variant = await t._expect("evac_wait", 30.0)
	if w == null or not bool(w.ok):
		t._fail("надпись «ждём товарищей» у клиента", str(w))
		return
	t._ok("клиент видит ожидание эвакуации", str(w.txt))
	if bool(Game.main.ended):
		t._fail("эвакуация ждёт клиента", "итоги наступили раньше")
		return
	t._send("evac2", {})
	if not await t._need("итоги у хоста", func(): return Game.main.ended and Game.main.menu.current == "debrief", 30.0):
		return
	var txt: String = Game.main.menu.debrief_text.text
	if not txt.contains("ОТРЯД"):
		t._fail("итоги: общий результат", txt)
		return
	t._ok("итоговый экран хоста с отрядом")
	var dd: Variant = await t._expect("debrief_ok", 30.0)
	if dd == null or not bool(dd.ok):
		t._fail("итоги у клиента", str(dd))
		return
	t._ok("итоги у клиента одновременно")
	# 8. хост выходит в меню -> клиент получает сообщение
	await t._secs(1.0)
	Game.main.menu.menu_pressed.emit()
	if not await t._need("хост вышел из сети", func(): return not t._nbool("online"), 10.0):
		return
	# (сообщение клиента о получении уведомления до хоста уже не дойдёт — проверяет и печатает сам клиент)
	await t._secs(4.0)
	t._finish(true)


# ------------------------------------------------------------------ клиент
func run_client() -> void:
	net.set("my_name", "ТестКлиент")
	if int(net.call("join", "127.0.0.1")) != OK:
		t._fail("подключение", "Net.join вернул ошибку")
		return
	if not await t._need("подключение к хосту", func(): return t.joined or (t._nbool("online") and net.get("players").size() >= 2), 30.0):
		return
	if not await t._need("матч начался (мир построен)", t._in_match, 220.0):
		return
	var p: Player = Game.player
	p.hp = 100000.0
	await t._secs(3.0)
	t._send("ready", {"bots": Game.enemies.size()})
	t._ok("клиент в матче")
	await t._secs(1.0)

	# 1. разведданные
	if not await _do_task(p, "intel", 1.5):
		return
	t._send("intel", {})
	# 2. заряд
	var cid := _first_charge()
	if not await _do_task(p, cid, 3.0):
		return
	t._send("charge", {"id": cid})
	if not await t._need("заряд взорван у клиента (событие хоста)", func(): return bool(_obj(cid).done), 30.0):
		return
	# 3. сверка задач
	await t._expect("objs", 90.0)
	var ok := true
	var bad := ""
	for o in _mis().objectives:
		if String(o.id) != "lz" and not bool(o.done):
			ok = false
			bad = String(o.id)
	if ok and not await t._wait(func(): return not bool(_obj("lz").locked), 15.0):
		ok = false
		bad = "lz заблокирована"
	t._send("objs_ok", {"ok": ok, "bad": bad})
	if not ok:
		t._fail("задачи совпали с хостом", bad)
		return
	t._ok("задачи совпали с хостом")

	# 4. подсумок
	p.hp = 100000.0
	var w: Weapons = p.weapons
	w.reserve[w.cur] = 0
	var before: int = w.reserve[w.cur]
	t._send("pick_ready", {})
	var got: bool = await t._wait(func(): return w.reserve[w.cur] > 0, 20.0)
	t._send("pick_done", {"ok": got})
	if not got:
		t._fail("подсумок подобран", "запас не пополнился (было %d)" % before)
		return
	t._ok("подсумок подобран", "запас %d" % w.reserve[w.cur])

	# 5. гранаты
	await t._secs(1.0)
	var b0: int = int(net.get("boom_n"))
	w.grenades = 3
	p.act("grenade")
	if not await t._need("взрыв своей гранаты по событию хоста", func(): return int(net.get("boom_n")) > b0, 15.0):
		return
	t._send("gren_c", {"pos": net.get("boom_pos")})
	await t._expect("host_gren", 30.0)
	b0 = int(net.get("boom_n"))
	if not await t._need("взрыв гранаты хоста у клиента", func(): return int(net.get("boom_n")) > b0, 20.0):
		return
	t._send("gren_h", {"pos": net.get("boom_pos")})

	# 6. смерть и возрождение
	await t._expect("die", 30.0)
	if not await t._need("клиент погиб от урона хоста", func(): return p.dead, 10.0):
		return
	var t0 := Time.get_ticks_msec()
	var txt_seen: bool = await t._wait(func(): return String(net.get("_ovl_txt").get("death", "")).contains("Возрождение"), 5.0)
	var res: bool = await t._wait(func(): return not p.dead, 30.0)
	var waited := (Time.get_ticks_msec() - t0) / 1000.0
	var good: bool = res and p.hp >= 99.0 and w.ammo[w.cur] == int(w.defs[w.cur].mag) and w.reserve[w.cur] == int(w.defs[w.cur].reserve) and txt_seen and waited > 7.0
	t._send("respawned", {"ok": good, "pos": p.global_position, "hp": p.hp, "wait": waited})
	if not good:
		t._fail("возрождение", "res=%s hp=%d надпись=%s ждал %.1f" % [str(res), int(p.hp), str(txt_seen), waited])
		return
	t._ok("возрождение", "через %.1f с, надпись была" % waited)
	p.hp = 100000.0

	# 7. эвакуация
	await t._expect("evac1", 60.0)
	var okw: bool = await t._wait(func(): return String(net.get("_ovl_txt").get("evac", "")).contains("Ждём"), 10.0)
	t._send("evac_wait", {"ok": okw, "txt": String(net.get("_ovl_txt").get("evac", ""))})
	if not okw:
		t._fail("надпись ожидания эвакуации", "не появилась")
		return
	t._ok("надпись ожидания эвакуации")
	await t._expect("evac2", 60.0)
	p.global_position = _obj("lz").pos + Vector3(-1.0, 0.5, 0.0)
	var done: bool = await t._wait(func(): return Game.main.ended and Game.main.menu.current == "debrief", 30.0)
	var okd: bool = done and Game.main.menu.debrief_text.text.contains("ОТРЯД")
	t._send("debrief_ok", {"ok": okd})
	if not okd:
		t._fail("итоги у клиента", "экран не показан")
		return
	t._ok("итоги у клиента")
	# 8. хост вышел
	var left: bool = await t._wait(func(): return not t._nbool("online"), 30.0) or t.lost != ""
	await t._secs(1.0)
	var note: String = String(net.get("_ovl_txt").get("notice", ""))
	t._send("left_ok", {"ok": left and note != ""})
	if note == "":
		t._fail("сообщение о выходе хоста", "нет уведомления")
		return
	t._ok("сообщение о выходе хоста", note)
	await t._secs(1.0)
	t._finish(true)


## Подойти к цели, удерживать «действие», пока не станет armed/done.
func _do_task(p: Player, id: String, hold: float) -> bool:
	var o := _obj(id)
	if o.is_empty():
		t._fail("задача %s" % id, "нет такой цели")
		return false
	for attempt in 4:
		var off := Vector3(0.7, 0.0, 0.0).rotated(Vector3.UP, attempt * PI * 0.5)
		p.global_position = (o.pos as Vector3) - Vector3(0, 0.9, 0) + off
		p.velocity = Vector3.ZERO
		p.yaw = 0.0
		await t._secs(0.7)
		p.t_interact = true
		var ok: bool = await t._wait(func(): return bool(o.done) or bool(o.armed), hold + 4.0)
		p.t_interact = false
		if ok:
			t._ok("задача %s выполнена клиентом (запрос хосту, событие обратно)" % id)
			return true
	t._fail("задача %s" % id, "цель не сработала за 4 попытки")
	return false
