class_name NetTest
extends Node
## Сетевой автотест кооператива: два процесса (хост и клиент) через 127.0.0.1. Запуск — tools/nettest.sh.
## `-- --nettest=host [--map=N]` и `-- --nettest=client [--nettest-ip=127.0.0.1]`; общий лимит `--nettimeout=СЕК` (240).
## Узел живёт в корне дерева (создаёт main.gd) и переживает перезагрузку сцены при старте матча.
## Строки результата: `NETTEST[host|client]: шаг ... OK/FAIL/SKIP`, итог `PASS` или `FAIL: причина`, код выхода 0/1.
## К ядру обращается только через has_method/get, чтобы файл компилировался при любом состоянии net.gd.
## Между процессами сообщения шлёт сам (RPC `_rep` по пути /root/NetTest), чтобы хост мог сверить то, что делал клиент.

const PORT_DEFAULT := 24680
const TRAFFIC_MAX := 100000.0  ## средний трафик хоста (вход+выход), байт/с; выше — FAIL

var role := "host"
var port := PORT_DEFAULT  ## --netport=N (tools/nettest.sh --port=N) — чтобы параллельные прогоны не мешали друг другу
var net: Node
var t0 := 0
var limit_s := 240.0
var finished := false
var lost := ""        ## причина обрыва связи (сигнал disconnected / join_failed)
var joined := false
var inbox: Array = []  ## сообщения от второго процесса: [kind, dict]
var gren_seen := 0
var skips: Array[String] = []
# трафик
var tr_n := 0
var tr_out := 0.0
var tr_in := 0.0
var tr_max := 0.0
var tr_t := 0.0
var tr_on := false
var b_out0 := 0
var b_in0 := 0


func _ready() -> void:
	name = "NetTest"
	process_mode = Node.PROCESS_MODE_ALWAYS
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--nettest="):
			role = a.get_slice("=", 1)
		elif a.begins_with("--nettimeout="):
			limit_s = float(a.get_slice("=", 1))
		elif a.begins_with("--netport="):
			port = int(a.get_slice("=", 1))
	net = get_node_or_null("/root/Net")
	t0 = Time.get_ticks_msec()
	get_tree().node_added.connect(_on_node_added)
	if net:
		for s in ["joined", "join_failed", "disconnected"]:
			if not net.has_signal(s):
				_log("сигнала Net.%s нет" % s, "SKIP")
		if net.has_signal("joined"):
			net.connect("joined", func(): joined = true)
		if net.has_signal("join_failed"):
			net.connect("join_failed", func(r): lost = "не удалось войти: %s" % str(r))
		if net.has_signal("disconnected"):
			net.connect("disconnected", func(r): lost = "связь потеряна: %s" % str(r))
	_run.call_deferred()


func _on_node_added(n: Node) -> void:
	if n is Grenade:
		gren_seen += 1


func _log(step: String, st: String, extra := "") -> void:
	print("NETTEST[%s]: %s ... %s%s" % [role, step, st, (" (" + extra + ")") if extra != "" else ""])
	if st == "SKIP":
		skips.append(step + ((": " + extra) if extra != "" else ""))


func _ok(step: String, extra := "") -> void:
	_log(step, "OK", extra)


func _finish(success: bool, why := "") -> void:
	if finished:
		return
	finished = true
	if tr_n > 0:
		print("NETTEST[%s]: трафик ENet за матч: исходящий %.0f Б/с, входящий %.0f Б/с (среднее по %d с), пик %.0f Б/с; приложение: +%d вых / +%d вх байт" % [
			role, tr_out / tr_n, tr_in / tr_n, tr_n, tr_max, _nint("bytes_out") - b_out0, _nint("bytes_in") - b_in0])
	if success:
		print("NETTEST[%s]: PASS%s" % [role, (" (пропущено: %s)" % "; ".join(skips)) if not skips.is_empty() else ""])
	else:
		print("NETTEST[%s]: FAIL: %s" % [role, why])
	if net and net.has_method("leave"):
		net.call("leave")
	get_tree().quit(0 if success else 1)


func _fail(step: String, why: String) -> void:
	_log(step, "FAIL", why)
	_finish(false, "%s: %s" % [step, why])


func _nint(prop: String) -> int:
	if net and prop in net:
		return int(net.get(prop))
	return 0


func _nbool(prop: String) -> bool:
	return net != null and prop in net and bool(net.get(prop))


func _process(delta: float) -> void:
	if finished:
		return
	if (Time.get_ticks_msec() - t0) / 1000.0 > limit_s:
		_finish(false, "общий лимит времени %d с" % int(limit_s))
		return
	# трафик: раз в секунду берём скорость ENet из Net (enet_rate_out/in), пока идёт матч
	if tr_on and net:
		tr_t += delta
		if tr_t >= 1.0:
			tr_t = 0.0
			var o := float(net.get("enet_rate_out")) if "enet_rate_out" in net else 0.0
			var i := float(net.get("enet_rate_in")) if "enet_rate_in" in net else 0.0
			tr_n += 1
			tr_out += o
			tr_in += i
			tr_max = maxf(tr_max, o + i)


## Ждать условие. false — таймаут (ошибку пишет вызывающий) или обрыв связи.
func _wait(cond: Callable, timeout: float) -> bool:
	var t := 0.0
	while t < timeout:
		if finished:
			return false
		if cond.call():
			return true
		if lost != "":
			return false
		await get_tree().process_frame
		t += get_process_delta_time()
	return false


## Ждать условие; при неудаче — FAIL и конец теста. Возвращает успех.
func _need(step: String, cond: Callable, timeout: float, extra := "") -> bool:
	if await _wait(cond, timeout):
		_ok(step, extra)
		return true
	if not finished:
		_fail(step, lost if lost != "" else "таймаут %d с" % int(timeout))
	return false


func _secs(s: float) -> void:
	var t := 0.0
	while t < s and not finished:
		await get_tree().process_frame
		t += get_process_delta_time()


func _in_match() -> bool:
	return _nbool("online") and _nbool("in_match") and Game.playing and is_instance_valid(Game.player)


# ------------------------------------------------------------------ обмен между процессами
@rpc("any_peer", "call_remote", "reliable")
func _rep(kind: String, d: Dictionary) -> void:
	inbox.append([kind, d])


func _send(kind: String, d := {}) -> void:
	if _nbool("online") and multiplayer.multiplayer_peer != null:
		if role == "client":
			_rep.rpc_id(1, kind, d)
		else:
			_rep.rpc(kind, d)


## Ждать сообщение kind от второго процесса; возвращает словарь или null (таймаут).
func _expect(kind: String, timeout: float) -> Variant:
	var box := {"d": null}
	var got := await _wait(func():
		for i in inbox.size():
			if inbox[i][0] == kind:
				box.d = inbox[i][1]
				inbox.remove_at(i)
				return true
		return false, timeout)
	return box.d if got else null


# ------------------------------------------------------------------ вход
func _run() -> void:
	if net == null:
		_fail("ядро", "автозагрузки Net нет")
		return
	for m in ["host", "join", "leave", "start_match"]:
		if not net.has_method(m):
			_fail("ядро", "в Net нет метода %s" % m)
			return
	# главное меню первой загрузки должно быть готово (main.gd ставит метаданные), иначе перезагрузка сцены сломает загрузку
	if not await _need("меню загружено", func(): return Engine.has_meta("nettest_menu"), 150.0):
		return
	await _secs(1.0)
	var scen := ""
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--scenario="):
			scen = a.get_slice("=", 1)
	if scen == "mission":
		var sc := NetTestMission.new(self)
		if role == "host":
			await sc.run_host()
		else:
			await sc.run_client()
		return
	if role == "host":
		await _host()
	elif role == "client":
		await _client()
	else:
		_fail("аргументы", "--nettest=host|client, получено «%s»" % role)


func _bots_info() -> String:
	var alive := 0
	for e in Game.enemies:
		if is_instance_valid(e) and e.alive():
			alive += 1
	return "ботов %d, живых %d" % [Game.enemies.size(), alive]


func _avatar() -> Variant:
	var av: Variant = net.get("avatars") if "avatars" in net else null
	if av is Dictionary:
		for id in av:
			if is_instance_valid(av[id]):
				return av[id]
	return null


# ------------------------------------------------------------------ хост
func _host() -> void:
	var map_id := 0
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--map="):
			map_id = int(a.get_slice("=", 1))
	net.set("my_name", "ТестХост")
	var err: int = int(net.call("host", port))
	if err != OK:
		_fail("создание игры", "Net.host вернул %d" % err)
		return
	_ok("создание игры", "порт %d" % port)
	if not await _need("клиент подключился", func():
		var p: Variant = net.get("players")
		return p is Dictionary and p.size() >= 2, 120.0):
		return
	await _secs(1.0)
	net.call("start_match", map_id)
	b_out0 = _nint("bytes_out")
	b_in0 = _nint("bytes_in")
	if not await _need("матч запущен (мир построен)", _in_match, 200.0):
		return
	if Game.player:
		Game.player.hp = 100000.0
	tr_on = true
	var rdy: Variant = await _expect("ready", 90.0)
	if rdy == null:
		_fail("готовность клиента", "сообщения ready нет")
		return
	var n_host := Game.enemies.size()
	if int(rdy.bots) == n_host:
		_ok("число ботов совпадает", "%d" % n_host)
	else:
		_fail("число ботов совпадает", "хост %d, клиент %d" % [n_host, int(rdy.bots)])
		return
	# аватар клиента и его движение
	if not await _need("аватар клиента у хоста", func(): return _avatar() != null, 30.0):
		return
	var av0: Vector3 = (_avatar() as Node3D).global_position
	var box := {"best": 0.0}
	# строка «ушёл на N м» раньше считалась до ожидания (всегда 0.0) — теперь после, и FAIL, если меньше 2 м
	var moved: bool = await _wait(func():
		var a: Variant = _avatar()
		if a == null:
			return false
		box.best = maxf(box.best, ((a as Node3D).global_position - av0).length())
		return box.best >= 2.5, 60.0)
	if moved and float(box.best) >= 2.0:
		_ok("аватар клиента двигается", "ушёл на %.1f м" % float(box.best))
	else:
		if not finished:
			_fail("аватар клиента двигается", "ушёл только на %.1f м за 60 с" % float(box.best))
		return
	# выстрелы клиента: бот должен умереть у хоста
	var tg: Variant = await _expect("target", 90.0)
	if tg == null:
		_fail("клиент выбрал цель", "сообщения target нет")
		return
	_ok("клиент выбрал цель", "бот #%d" % int(tg.idx))
	var kd: Variant = await _expect("killed", 90.0)
	if kd == null:
		_fail("клиент убил бота", "сообщения killed нет (бот не умер за 90 с)")
		return
	var idx := int(kd.idx)
	if idx < 0 or idx >= Game.enemies.size():
		_fail("смерть бота у хоста", "индекс %d вне списка" % idx)
		return
	var be: Enemy = Game.enemies[idx]
	if not await _need("смерть бота у хоста", func(): return not is_instance_valid(be) or not be.alive(), 15.0, "бот #%d" % idx):
		return
	# граната
	var g0 := gren_seen
	var gn: Variant = await _expect("grenade", 60.0)
	if gn == null:
		_fail("граната клиента", "сообщения grenade нет")
		return
	if bool(gn.get("skip", false)):
		_log("граната клиента", "SKIP", str(gn.get("why", "")))
	elif gren_seen > g0 or await _wait(func(): return gren_seen > g0, 8.0):
		_ok("граната клиента видна хосту")
	else:
		_fail("граната клиента видна хосту", "у хоста не появился узел Grenade")
		return
	# машина (водитель — клиент, пассажир — хост)
	if not await _host_vehicle():
		return
	# конец
	var dn: Variant = await _expect("done", 60.0)
	if dn == null:
		_fail("завершение клиента", "сообщения done нет")
		return
	_ok("клиент завершил сценарий")
	tr_on = false
	var avg := 0.0 if tr_n == 0 else (tr_out + tr_in) / tr_n
	if tr_n == 0:
		_log("трафик", "SKIP", "Net.enet_rate_out/in нет или не обновлялись")
	elif avg > TRAFFIC_MAX:
		_fail("трафик", "среднее %.0f Б/с > лимита %.0f" % [avg, TRAFFIC_MAX])
		return
	else:
		_ok("трафик", "среднее %.0f Б/с" % avg)
	_finish(true)


## Хост: клиент сел за руль (у хоста — водитель-клиент, место 0), хост садится пассажиром (место 1),
## машина едет по вводу клиента, оба выходят, машина без водителя останавливается.
func _host_vehicle() -> bool:
	var cid := 0
	for id in net.get("players"):
		if int(id) != 1:
			cid = int(id)
	var vi: Variant = await _expect("veh_in", 120.0)
	if vi == null:
		_fail("машина: посадка клиента", "сообщения veh_in нет")
		return false
	if bool(vi.get("fail", false)):
		_fail("машина: посадка клиента", "клиент: %s" % str(vi.get("why", "")))
		return false
	var idx := int(vi.idx)
	if idx < 0 or idx >= Game.vehicles.size():
		_fail("машина: посадка клиента", "номер %d вне списка" % idx)
		return false
	var v: Vehicle = Game.vehicles[idx]
	# боты после перестрелки клиента бьют по машине — в тесте корпус прочный (проверяется сеть, а не живучесть)
	v.hp_max = 1e6
	v.hp = 1e6
	if not await _need("водитель-клиент за рулём у хоста", func():
		var a: Variant = _avatar()
		return a != null and a.vehicle == v and v.net_driver == cid and v.seats[0] == cid, 15.0, "машина #%d %s" % [idx, v.vid]):
		return false
	# хост садится пассажиром: место водителя занято — должно дать место 1
	var p: Player = Game.player
	p.global_position = _ground_hop(v.exit_point())
	await _secs(0.5)
	p.enter_vehicle(v)
	if p.vehicle != v or p.seat != 1 or v.seats[1] != 1 or v.seats[0] != cid:
		_fail("хост садится пассажиром", "vehicle=%s seat=%d места=%s" % [str(p.vehicle), p.seat, str(v.seats)])
		return false
	_ok("хост садится пассажиром", "место %d, места %s" % [p.seat, str(v.seats)])
	_send("host_in", {"seat": p.seat})
	var p0 := v.global_position
	# тот же путь у хоста (настоящая физика) — для сравнения дрожания с клиентской куклой
	var hs := {"pts": PackedVector3Array(), "tms": PackedFloat32Array(), "on": true}
	_sample_host(v, hs)
	var dr: Variant = await _expect("drove", 60.0)
	hs.on = false
	if dr == null or bool(dr.get("fail", false)):
		_fail("машина едет по вводу клиента", "клиент: машина не едет; у хоста %s" % v.ai_debug())
		return false
	var moved := v.global_position.distance_to(p0)
	if moved < 3.0:
		_fail("машина едет по вводу клиента", "у хоста машина сдвинулась на %.1f м" % moved)
		return false
	var hj := _jitter(hs.pts, hs.tms)
	_ok("машина едет по вводу клиента", "у хоста %.1f м, у клиента %.1f м, рывок кадра у клиента %.2f м (средний шаг %.3f м)" % [moved, float(dr.dist), float(dr.jmax), float(dr.javg)])
	# дрожание куклы у клиента не должно заметно превышать дрожание самой физики (удары, подвеска) у хоста
	if float(dr.jit) > hj.x + 0.3:
		_fail("плавность машины у клиента", "дрожание у клиента %.2f м, у хоста %.2f м" % [float(dr.jit), hj.x])
		return false
	_ok("плавность машины у клиента", "дрожание у клиента %.3f м (среднее %.3f), у хоста %.3f м (среднее %.3f)" % [float(dr.jit), float(dr.jit_avg), hj.x, hj.y])
	var dhost := p.global_position.distance_to(v.global_position)
	if dhost > 3.0:
		_fail("пассажир-хост едет с машиной", "до машины %.1f м" % dhost)
		return false
	_ok("пассажир-хост едет с машиной")
	p.exit_vehicle()
	if p.vehicle != null or v.seats[1] != 0:
		_fail("хост вышел из машины", "места %s" % str(v.seats))
		return false
	_ok("хост вышел из машины")
	_send("host_out", {})
	var vo: Variant = await _expect("veh_out", 60.0)
	if vo == null:
		_fail("машина: выход клиента", "сообщения veh_out нет")
		return false
	if not await _need("клиент вышел из машины у хоста", func():
		var a: Variant = _avatar()
		return a != null and a.vehicle == null and v.net_driver == 0 and v.seats[0] == 0, 15.0):
		return false
	if not await _need("машина без водителя остановилась", func(): return absf(v.speed) < 1.0, 12.0):
		return false
	return true


func _sample_host(v: Vehicle, hs: Dictionary) -> void:
	var t := 0.0
	var pts := PackedVector3Array()
	var tms := PackedFloat32Array()
	while hs.on and not finished and is_instance_valid(v):
		await get_tree().process_frame
		t += get_process_delta_time()
		pts.append(v.get_global_transform_interpolated().origin)
		tms.append(t)
		hs.pts = pts  # упакованные массивы копируются по значению — отдавать каждый кадр
		hs.tms = tms


## Дрожание пути: отклонение точки от прямой между точками за 0.1 с до и после (макс, среднее), м.
func _jitter(pts: PackedVector3Array, tms: PackedFloat32Array) -> Vector2:
	var mx := 0.0
	var sum := 0.0
	var n := 0
	var a := 0
	var b := 0
	for i in pts.size():
		while a < i and tms[i] - tms[a] > 0.1:
			a += 1
		while b < pts.size() - 1 and tms[b] - tms[i] < 0.1:
			b += 1
		if a == i or b == i or tms[i] - tms[a] < 0.05 or tms[b] - tms[i] < 0.05:
			continue
		var k := (tms[i] - tms[a]) / (tms[b] - tms[a])
		var d := pts[i].distance_to(pts[a].lerp(pts[b], k))
		if d > mx and OS.has_environment("NETTEST_JDEBUG"):
			print("JIT t=%.3f d=%.3f" % [tms[i], d])
		mx = maxf(mx, d)
		sum += d
		n += 1
	return Vector2(mx, sum / maxf(1.0, n))


# ------------------------------------------------------------------ клиент
func _aim_at(p: Player, target: Vector3) -> void:
	var d := target - p.cam.global_position
	p.yaw = atan2(-d.x, -d.z)
	p.pitch = atan2(d.y, Vector2(d.x, d.z).length())


func _ground_hop(at: Vector3) -> Vector3:
	var m: Node = Game.main
	if m and m.has_method("_test_hop"):
		return m.call("_test_hop", at)
	return at + Vector3(0, 1.0, 0)


func _nearest_alive_bot(from: Vector3) -> int:
	var best := -1
	var bd := 1e9
	for i in Game.enemies.size():
		var e: Enemy = Game.enemies[i]
		if is_instance_valid(e) and e.alive():
			var d := e.global_position.distance_to(from)
			if d < bd:
				bd = d
				best = i
	return best


func _los_clear(p: Player, target: Vector3) -> bool:
	var q := PhysicsRayQueryParameters3D.create(target, p.cam.global_position, 1)
	return p.get_world_3d().direct_space_state.intersect_ray(q).is_empty()


func _client() -> void:
	var ip := "127.0.0.1"
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--nettest-ip="):
			ip = a.get_slice("=", 1)
	net.set("my_name", "ТестКлиент")
	var err: int = int(net.call("join", ip, port))
	if err != OK:
		_fail("подключение", "Net.join вернул %d" % err)
		return
	if not await _need("подключение к хосту", func(): return joined or (_nbool("online") and net.get("players") is Dictionary and net.get("players").size() >= 2), 30.0, ip):
		return
	b_out0 = _nint("bytes_out")
	b_in0 = _nint("bytes_in")
	if not await _need("матч начался (мир построен)", _in_match, 220.0):
		return
	tr_on = true
	var p: Player = Game.player
	p.hp = 100000.0
	await _secs(3.0)
	_send("ready", {"bots": Game.enemies.size()})
	_ok("клиент в матче", _bots_info())
	# --- ходьба вперёд
	var moved := 0.0
	for attempt in 3:
		var s := p.global_position
		p.t_move = Vector2(0, 1)
		await _secs(3.0)
		p.t_move = Vector2.ZERO
		moved = p.global_position.distance_to(s)
		if moved >= 2.0:
			break
		p.yaw += PI * 0.5  # упёрлись — повернуть и повторить
	if moved < 2.0:
		_fail("ходьба вперёд", "прошёл только %.1f м" % moved)
		return
	_ok("ходьба вперёд", "%.1f м" % moved)
	# --- поворот
	var y0 := p.yaw
	for i in 30:
		p.yaw += 0.05
		await get_tree().process_frame
	if absf(p.yaw - y0) < 1.0:
		_fail("поворот", "yaw не изменился")
		return
	_ok("поворот")
	await _secs(1.5)
	# --- стрельба по ближайшему боту
	var bi := _nearest_alive_bot(p.global_position)
	if bi < 0:
		_fail("цель", "нет живых ботов")
		return
	var bot: Enemy = Game.enemies[bi]
	var found := false
	for k in 8:
		var ang := TAU * k / 8.0
		var cand := bot.global_position + Vector3(cos(ang), 0, sin(ang)) * 16.0
		p.global_position = _ground_hop(cand)
		await _secs(0.4)
		if _los_clear(p, bot.global_position + Vector3(0, 1.2, 0)):
			found = true
			break
	if not found:
		_fail("позиция для стрельбы", "нет прямой видимости бота #%d ни с одной из 8 точек" % bi)
		return
	_send("target", {"idx": bi})
	var killed := false
	var t := 0.0
	while t < 60.0 and not finished:
		if not is_instance_valid(bot) or not bot.alive():
			killed = true
			break
		p.hp = 100000.0
		_aim_at(p, bot.global_position + Vector3(0, 1.15, 0))
		p.t_ads = false
		p.t_fire = true
		var w: Weapons = p.weapons
		if w and w.ammo[w.cur] <= 0:
			p.act("reload")
		await get_tree().process_frame
		t += get_process_delta_time()
		if lost != "":
			break
	p.t_fire = false
	if not killed:
		_fail("убийство бота выстрелами", lost if lost != "" else "бот #%d жив спустя 60 с (клиентская кукла)" % bi)
		return
	_ok("убийство бота выстрелами", "бот #%d за %.1f с" % [bi, t])
	_send("killed", {"idx": bi})
	await _secs(1.0)
	# --- граната
	var g0 := gren_seen
	p.act("grenade")
	var gok := await _wait(func(): return gren_seen > g0, 8.0)
	if gok:
		_ok("бросок гранаты")
		_send("grenade", {})
	else:
		_log("бросок гранаты", "SKIP", "узел Grenade не появился у клиента (гранат нет или бросок через хост)")
		_send("grenade", {"skip": true, "why": "у клиента нет Grenade-узла"})
	await _secs(5.0)
	# --- машина
	await _vehicle_step(p)
	# --- конец
	p.t_move = Vector2.ZERO
	_send("done", {})
	await _secs(2.0)
	_finish(true)


func _vehicle_step(p: Player) -> void:
	# машина, в которую можно сесть за руль (кукла без водителя и не ИИ); хост в тесте ставит её у точки отряда
	var best: Vehicle = null
	for v in Game.vehicles:
		if is_instance_valid(v) and v.net_puppet and v.free_seat() == 0 and (best == null or v.global_position.distance_to(p.global_position) < best.global_position.distance_to(p.global_position)):
			best = v
	if best == null:
		_send("veh_in", {"fail": true, "why": "нет свободной машины"})
		_fail("машина: выбор", "нет свободной машины (тестовая у точки отряда не появилась)")
		return
	p.global_position = _ground_hop(best.exit_point())
	await _secs(1.0)
	var entered := false
	for i in 6:
		p.t_interact = true
		await _secs(0.5)
		p.t_interact = false
		await _secs(0.8)
		if p.vehicle != null:
			entered = true
			break
	if not entered:
		_send("veh_in", {"fail": true, "why": "не посадило"})
		_fail("машина: посадка", "t_interact не посадил игрока (хост отказал или не ответил)")
		return
	if p.vehicle != best or p.seat != 0 or best.seats[0] != int(multiplayer.get_unique_id()):
		_send("veh_in", {"fail": true, "why": "не то место"})
		_fail("машина: посадка", "место %d, места %s" % [p.seat, str(best.seats)])
		return
	_ok("посадка за руль (подтверждение хоста)", "%s #%d, места %s" % [best.vid, best.net_id, str(best.seats)])
	_send("veh_in", {"idx": best.net_id})
	# хост садится пассажиром — его аватар должен оказаться в этой машине
	if await _expect("host_in", 30.0) == null:
		_fail("пассажир-хост", "сообщения host_in нет")
		return
	if not await _need("аватар хоста сидит в машине", func():
		var a: Variant = _avatar()
		return a != null and a.vehicle == best and best.seat_of(1) == 1 and a.visible, 10.0):
		return
	# езда: полгаза 4 с (не разбиться о препятствие на полной скорости; упёрлись — назад); у клиента машина — кукла по снапшотам хоста; рывки — шаг между кадрами
	var dist := 0.0
	var steps := PackedFloat32Array()
	var pts := PackedVector3Array()
	var tms := PackedFloat32Array()
	for gear in [1.0, -1.0]:
		var start := best.get_global_transform_interpolated().origin
		var prev := start
		steps.clear()
		pts.clear()
		tms.clear()
		var t := 0.0
		p.t_move = Vector2(0.0, gear * 0.4)
		while t < 4.0 and not finished:
			await get_tree().process_frame
			var dt := get_process_delta_time()
			t += dt
			var cur := best.get_global_transform_interpolated().origin
			steps.append(cur.distance_to(prev))
			pts.append(cur)
			tms.append(t)
			prev = cur
		p.t_move = Vector2(0.0, -gear)  # тормоз
		await _secs(1.0)
		p.t_move = Vector2.ZERO
		await _secs(0.5)
		dist = best.global_position.distance_to(start)
		if dist >= 3.0:
			break
		_log("машина: %s" % ("вперёд" if gear > 0.0 else "назад"), "SKIP", "сдвинулась на %.1f м — упёрлась?" % dist)
	var jmax := 0.0
	var jsum := 0.0
	for x in steps:
		jmax = maxf(jmax, x)
		jsum += x
	var javg := jsum / maxf(1.0, steps.size())
	var jit := _jitter(pts, tms)
	if best.dead:
		_send("drove", {"fail": true})
		_fail("машина едет (у клиента)", "машина разбилась (hp %.0f)" % best.hp)
		return
	if dist < 3.0:
		_send("drove", {"fail": true})
		_fail("машина едет (у клиента)", "сдвинулась на %.1f м (вперёд и назад)" % dist)
		return
	_ok("машина едет (у клиента)", "%.1f м, кадров %d, шаг средний %.3f м, макс %.3f м; дрожание (отклонение от сглаженного пути ±0.1 с) макс %.3f м, среднее %.3f м" % [dist, steps.size(), javg, jmax, jit.x, jit.y])
	_send("drove", {"dist": dist, "jmax": jmax, "javg": javg, "jit": jit.x, "jit_avg": jit.y})
	if await _expect("host_out", 30.0) == null:
		_fail("пассажир-хост вышел", "сообщения host_out нет")
		return
	if not await _need("места: хост вышел", func(): return best.seats[1] == 0, 10.0):
		return
	var left := false
	for i in 6:
		p.t_interact = true
		await _secs(0.4)
		p.t_interact = false
		await _secs(0.6)
		if p.vehicle == null:
			left = true
			break
	if not left:
		_fail("выход из машины", "игрок остался в машине")
		return
	_ok("выход из машины", "до машины %.1f м" % p.global_position.distance_to(best.global_position))
	_send("veh_out", {})
