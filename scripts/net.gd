extends Node
## Сеть: кооператив по LAN (точка доступа телефона), до 4 игроков. Автозагрузка "Net".
## Хост-авторитетная схема: хост — обычная игра + сервер (ИИ ботов, машины, миссия, попадания по ботам,
## урон по товарищам от ботов). Клиент шлёт своё состояние (позиция/поворот/присед/оружие/здоровье) и события
## (выстрел, граната, действие с целью); боты и машины у клиента — куклы из снапшотов хоста.
## Горячий путь — PackedByteArray с квантованием (без словарей со строками), снапшоты unreliable_ordered,
## события reliable. Одиночная игра: online = false — все хуки в коде выходят на первой проверке.
##
## Пакеты и частоты:
##  _c_state   клиент→хост, 20 Гц, 23 байта: pos f32x3, yaw u16, pitch s8, флаги u8 (присед/мёртв/бег/стрелял/ручник),
##             слот u8, hp u8, машина u8 (255 — пешком), руль s8, газ s8 (минус — тормоз/назад), скорость x/z s8 (×10)
##  _s_players хост→клиент, 20 Гц: n u8 + n × (peer u32 + 23 байта) — все, кроме получателя
##  _s_bots    хост→клиент, 10 Гц, только боты в BOT_RANGE от товарища и только изменившиеся (раз в 1 с — все):
##             n u16 + n × 11 байт: номер u16, x/z s16 (1/16 м), y s16 (1/32 м), yaw u8, pitch s8, флаги u8
##  _s_veh     хост→клиент, 20 Гц для едущих, раз в 2 с для стоящих: n u8 + время хоста u32 (мс) + n × 35 байт
##             (номер u8, pos f32x3, кватернион s16x4, скорость s16x3 (1/100 м/с), угловая s16x3 (1/1000 рад/с),
##             флаги u8, корпус u8) — у клиента счисление пути + плавное гашение ошибки (Vehicle.net_apply)
##  машины, reliable: просьба сесть/выйти (_c_veh_req/_c_veh_leave), места (_v_seats), отказ (_v_deny)
##  reliable:  выстрелы игроков (_c_shot/_shot_fx), гранаты, смерть/появление ботов, урон товарищу (_damage),
##             попадание товарища (_hit), события миссии (_m_act) и машин (_v_event), сообщения.
##  unreliable: выстрел бота (_e_shot) — вспышка/звук/трассер у клиента (пуля для вида, урон шлёт хост).
##
## Командная строка (проверки, tools/nettest.sh): -- --nethost [--netwait=N] [--map=M] — создать игру, дождаться
## N игроков (по умолчанию 2) и начать матч; -- --netjoin=IP — подключиться (повторяет попытки до 40 с);
## --netname=ИМЯ; --netquit=СЕК — выйти через СЕК секунд боя (перед выходом печатает итог NET: ...).

signal peers_changed
signal joined
signal join_failed(reason: String)
signal disconnected(reason: String)
signal match_started(map_id: int)
## Внутреннее: клиент получил мир от хоста (main.gd ждёт его после загрузки карты).
signal world_ready(world_info: Dictionary)

# === HUD товарищей ===
## Событие товарища для ленты HUD: kind = "joined" (появился в матче после старта), "died", "respawned".
## "left" не нужен — «отключился» показывает _msg_all (у клиентов — _msg).
signal mate_event(peer: int, kind: String)
# === конец: HUD товарищей ===

const PORT := 24680
const MAX_PLAYERS := 4
const PLAYER_HZ := 20.0
const BOT_HZ := 10.0
const BOT_RANGE := 250.0
const SHOT_RANGE := 600.0
const ST_SIZE := 23
const BOT_SIZE := 11
const VEH_SIZE := 35
const RESPAWN_T := 10.0
const EVAC_WAIT := 45.0

var online := false
## peer_id -> {name: String} (включая себя; хост — id 1).
var players := {}
var my_name := "Боец"
## Причина последнего отключения (меню может показать после возврата).
var last_message := ""
## Матч идёт: мир загружен и синхронизируется.
var in_match := false
## Матч назначен (после start_match до выхода в меню): main.gd при загрузке сцены идёт сетевым путём.
var match_pending := false
var match_map := -1
## Товарищи: peer_id -> NetAvatar.
var avatars := {}
## Оружие игроков: peer_id -> [[sound, vol, pitch, speed, dmg, drag, noise, tracer], ...] по слотам.
var loadouts := {}
## Счётчики трафика (байт полезной нагрузки, своё измерение) и ENet (с заголовками) — для --nettest.
var bytes_out := 0
var bytes_in := 0
## Мир матча от хоста: {seed, spawn, yaw} (пусто — ещё не пришёл).
var world := {}
## Сколько записей ботов ушло/пришло в снапшотах (для статистики NET:).
var bot_recs := 0

var _peer: ENetMultiplayerPeer
var _joining := false
var _join_t := 0.0
var _loaded := {}
var _send_acc := 0.0
var _bot_acc := 0.0
var _tick := 0
var _sent_sig := {}  # peer -> {eid: sig}
var _state_buf := PackedByteArray()
var _evac_t := -1.0
var _evac_msg_t := 0.0
var _alive_t := 0.0
var _ended := false
var _enet_t := 0.0
var enet_rate_out := 0.0
var enet_rate_in := 0.0
var _bot_tick := 0
var _stat_t := 0.0
var _stat_out := 0
var _stat_in := 0
var _stat_bots := 0
var _quit_after := 0.0
var _match_t := 0.0
## Хост: клиенты, у которых бой уже начался (прислали _c_ready) — только им идут снапшоты ботов.
var _ready_peers := {}
## Клиент: события хоста, пришедшие между назначением матча и своим begin() (мир ещё строится) —
## применяются по порядку в begin(), иначе терялись бы смерть/появление ботов и сдвигались номера.
var _pending: Array[Callable] = []
## Печатать строки NET: (на телефоне лишний вывод не нужен): проверки и отладка.
var verbose := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	multiplayer.peer_connected.connect(_on_peer_connected)
	multiplayer.peer_disconnected.connect(_on_peer_disconnected)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_connection_failed)
	multiplayer.server_disconnected.connect(_on_server_lost)
	var nm := String(Settings.data.get("pname", ""))
	if nm != "":
		my_name = nm
	else:
		my_name = "Боец %d" % (randi() % 90 + 10)
	_state_buf.resize(ST_SIZE)
	var a := OS.get_cmdline_user_args()
	verbose = OS.is_debug_build() or "--nethost" in a or Game.arg_prefix("--netjoin") or Game.arg_prefix("--nettest") or Game.arg_prefix("--soak") or "--netlog" in a
	_auto.call_deferred()


func is_host() -> bool:
	return online and multiplayer.is_server()


func is_client() -> bool:
	return online and not multiplayer.is_server()


func my_id() -> int:
	return multiplayer.get_unique_id() if online else 1


static func version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "?"))


# ================================================================== подключение
func host(port := PORT) -> Error:
	leave()
	_peer = ENetMultiplayerPeer.new()
	var err := _peer.create_server(port, MAX_PLAYERS + 2)
	if err != OK:
		_peer = null
		return err
	multiplayer.multiplayer_peer = _peer
	online = true
	players = {1: {"name": my_name}}
	last_message = ""
	peers_changed.emit()
	Blackbox.event("сеть: хост, порт %d" % port)
	return OK


func join(ip: String, port := PORT) -> Error:
	leave()
	_peer = ENetMultiplayerPeer.new()
	var err := _peer.create_client(ip, port)
	if err != OK:
		_peer = null
		return err
	multiplayer.multiplayer_peer = _peer
	_joining = true
	_join_t = 0.0
	last_message = ""
	Blackbox.event("сеть: подключение к %s:%d" % [ip, port])
	return OK


func leave() -> void:
	var was := online or _joining
	if _peer:
		_peer.close()
	_peer = null
	multiplayer.multiplayer_peer = OfflineMultiplayerPeer.new()
	online = false
	_joining = false
	players.clear()
	loadouts.clear()
	_loaded.clear()
	in_match = false
	match_pending = false
	world = {}
	_ready_peers.clear()
	_pending.clear()
	_clear_avatars()
	_mission_reset()
	if was:
		peers_changed.emit()


func _clear_avatars() -> void:
	for id in avatars:
		var av: Variant = avatars[id]  # узел мог быть уже освобождён вместе со сценой
		if is_instance_valid(av):
			(av as Node).queue_free()
	avatars.clear()
	if Game.player:
		Game.targets = [Game.player]


func _on_connected() -> void:
	_hello.rpc_id(1, version(), my_name)


func _on_connection_failed() -> void:
	_fail("Не удалось подключиться к хосту")


func _fail(reason: String) -> void:
	_joining = false
	leave()
	join_failed.emit(reason)


func _on_server_lost() -> void:
	last_message = "Связь с хостом потеряна"
	_log("связь с хостом потеряна")
	var in_game := Game.playing or match_pending
	leave()
	_notice("Хост вышел из игры, связь потеряна", 7.0)
	# лобби (LobbyUI._on_disconnected) покажет сообщение; из боя/загрузки — сразу в меню
	disconnected.emit(last_message)
	if in_game:
		_main_restart(false)


func _on_peer_connected(id: int) -> void:
	if multiplayer.is_server():
		_log("подключился peer %d" % id)


func _on_peer_disconnected(id: int) -> void:
	if not multiplayer.is_server():
		return
	var nm := String(players.get(id, {}).get("name", "Игрок"))
	if in_match:
		_left_names[id] = nm
	players.erase(id)
	loadouts.erase(id)
	_loaded.erase(id)
	_sent_sig.erase(id)
	_ready_peers.erase(id)
	_veh_peer_gone(id)
	_log("отключился %s (peer %d)" % [nm, id])
	if avatars.has(id):
		_drop_avatar(id)
		_msg_all(nm + " отключился")
	_plist.rpc(players)
	peers_changed.emit()


@rpc("any_peer", "call_remote", "reliable")
func _hello(ver: String, pname: String) -> void:
	var id := multiplayer.get_remote_sender_id()
	if players.has(id):
		_welcome.rpc_id(id, players)  # повторный hello уже принятого игрока — не выгонять
		return
	if ver != version():
		_kick(id, "Разные версии игры (у хоста %s, у вас %s)" % [version(), ver])
	elif players.size() >= MAX_PLAYERS:
		_kick(id, "Группа заполнена (до %d игроков)" % MAX_PLAYERS)
	elif in_match or match_pending:
		_kick(id, "Игра уже идёт — дождитесь конца операции")
	else:
		players[id] = {"name": pname.substr(0, 20)}
		_welcome.rpc_id(id, players)
		_plist.rpc(players)
		peers_changed.emit()


func _kick(id: int, reason: String) -> void:
	_reject.rpc_id(id, reason)
	get_tree().create_timer(0.5).timeout.connect(func():
		if _peer and is_host():
			_peer.disconnect_peer(id))


@rpc("authority", "call_remote", "reliable")
func _welcome(plist: Dictionary) -> void:
	_joining = false
	online = true
	players = plist
	joined.emit()
	peers_changed.emit()


@rpc("authority", "call_remote", "reliable")
func _reject(reason: String) -> void:
	_fail(reason)


@rpc("authority", "call_remote", "reliable")
func _plist(plist: Dictionary) -> void:
	players = plist
	# отвалившийся товарищ исчезает и у клиентов
	for id in avatars.keys():
		if not players.has(id):
			_drop_avatar(int(id))
	peers_changed.emit()


func _drop_avatar(id: int) -> void:
	var av: NetAvatar = avatars.get(id)
	if av != null and is_instance_valid(av):
		Game.targets.erase(av)
		av.queue_free()
	avatars.erase(id)
	loadouts.erase(id)


# ================================================================== матч
## Хост из лобби: все загружают карту map_id; отряд появляется вместе у точки старта.
func start_match(map_id: int) -> void:
	if not is_host():
		return
	_match.rpc(map_id)


@rpc("authority", "call_local", "reliable")
func _match(map_id: int) -> void:
	match_map = map_id
	match_pending = true
	in_match = false
	_ended = false
	_evac_t = -1.0
	_loaded.clear()
	_sent_sig.clear()
	loadouts.clear()
	avatars.clear()
	world = {}
	_ready_peers.clear()
	_pending.clear()
	_mission_reset()
	_log("матч назначен, карта %d, игроков %d" % [map_id, players.size()])
	Settings.data.map = map_id
	Engine.set_meta("map_arg_done", true)
	match_started.emit(map_id)
	_main_restart(true)


## Перезагрузить сцену через Main, если он живой и в дереве (иначе перезагрузка уже идёт).
func _main_restart(autostart: bool) -> void:
	var m: Node = Game.main
	if m != null and is_instance_valid(m) and m.is_inside_tree():
		m.restart(autostart)


## Клиент: карта загружена — ждём мир от хоста.
func client_loaded() -> void:
	_c_loaded.rpc_id(1)


@rpc("any_peer", "call_remote", "reliable")
func _c_loaded() -> void:
	_loaded[multiplayer.get_remote_sender_id()] = true


## Хост: ждать, пока карту загрузят все (не дольше timeout с).
func host_wait_loaded(timeout := 150.0) -> void:
	var t := 0.0
	while t < timeout:
		var all := true
		for id in players:
			if id != 1 and not _loaded.has(id):
				all = false
		if all or not online:
			return
		await get_tree().process_frame
		t += get_process_delta_time()


## Порядковый номер игрока (хост — 0) — для расстановки у точки старта.
func index_of(id: int) -> int:
	var ids := players.keys()
	ids.sort()
	return maxi(0, ids.find(id))


## Хост: мир матча (сид расстановки ботов/машин, точка появления отряда) — всем загрузившимся клиентам.
## Вызывает main._net_start до start_mission; клиент строит тот же мир из сида (номера ботов и машин совпадают).
func send_world(w: Dictionary) -> void:
	world = w
	for id in players:
		if id != 1 and _loaded.has(id):
			_go.rpc_id(id, w)


@rpc("authority", "call_remote", "reliable")
func _go(w: Dictionary) -> void:
	world = w
	world_ready.emit(w)


## Обе стороны (main._net_start после start_mission): игрок создан — аватары товарищей, своё оружие.
func begin() -> void:
	in_match = true
	_match_t = 0.0
	_ended = false
	_evac_t = -1.0
	Game.targets = [Game.player]
	for id in players:
		if id != my_id():
			_make_avatar(int(id))
	var lo: Array = []
	for d in Game.player.weapons.defs:
		lo.append([String(d.sound), float(d.vol), float(d.pitch), float(d.speed), float(d.dmg), float(d.drag), float(d.noise), int(d.tracer)])
	loadouts[my_id()] = lo
	if is_host():
		_loadouts.rpc(loadouts)
	else:
		_c_loadout.rpc_id(1, lo)
		var q := _pending.duplicate()
		_pending.clear()
		for c in q:
			(c as Callable).call()
		_c_ready.rpc_id(1)
	_log("бой начался (%s), ботов %d, машин %d, товарищей %d" % [role(), Game.enemies.size(), Game.vehicles.size(), avatars.size()])


@rpc("any_peer", "call_remote", "reliable")
func _c_ready() -> void:
	_ready_peers[multiplayer.get_remote_sender_id()] = true
	_veh_sync(multiplayer.get_remote_sender_id())


## Клиент: событие хоста пришло до своего begin() — отложить (true). Вне матча — отбросить (false и не в матче).
func _defer(c: Callable) -> bool:
	if is_client() and match_pending and not in_match:
		_pending.append(c)
		return true
	return false


func _log(text: String) -> void:
	if verbose:
		print("NET: " + text)


func role() -> String:
	return "хост" if is_host() else "клиент"


func _make_avatar(id: int) -> NetAvatar:
	if avatars.has(id):
		return avatars[id]
	var av := NetAvatar.new()
	av.peer = id
	av.pname = String(players.get(id, {}).get("name", "Игрок"))
	av.tint_i = index_of(id)
	var p: Player = Game.player
	av.setup({"kind": 0, "pos": p.global_position + Vector3(2.0 * av.tint_i, 0, 0), "yaw": p.yaw, "route": PackedVector3Array(), "hold": true})
	Game.main.world.add_child(av)
	avatars[id] = av
	Game.targets.append(av)  # у клиента ИИ нет, но список общий (дистанции, Game.nearest_target)
	if _match_t > 8.0:
		mate_event.emit(id, "joined")  # HUD товарищей: на старте матча отряд появляется разом — без сообщений
	return av


@rpc("any_peer", "call_remote", "reliable")
func _c_loadout(lo: Array) -> void:
	# проверка присланного: не больше 4 слотов по 8 полей нужных типов
	if lo.size() > 4:
		return
	for d in lo:
		if not d is Array or (d as Array).size() != 8 or not (d[0] is String):
			return
		for k in range(1, 8):
			if not (d[k] is float or d[k] is int):
				return
	loadouts[multiplayer.get_remote_sender_id()] = lo
	_loadouts.rpc(loadouts)


@rpc("authority", "call_remote", "reliable")
func _loadouts(d: Dictionary) -> void:
	var mine: Variant = loadouts.get(my_id())
	loadouts = d
	if mine != null:
		loadouts[my_id()] = mine


# ================================================================== кадр
func _process(delta: float) -> void:
	_mission_tick(delta)
	if _joining:
		_join_t += delta
		if _join_t > 8.0:
			_fail("Хост не отвечает")
		return
	if not online:
		return
	_enet_t += delta
	if _enet_t >= 1.0 and _peer and _peer.host:
		enet_rate_out = _peer.host.pop_statistic(ENetConnection.HOST_TOTAL_SENT_DATA) / _enet_t
		enet_rate_in = _peer.host.pop_statistic(ENetConnection.HOST_TOTAL_RECEIVED_DATA) / _enet_t
		_enet_t = 0.0
	_stats(delta)
	if not in_match or not Game.playing or Game.player == null:
		return
	_match_t += delta
	if _quit_after > 0.0 and _match_t >= _quit_after:
		_quit_after = 0.0
		print("NET: выход по --netquit (%s), игроков %d, ботов %d" % [role(), players.size(), Game.enemies.size()])
		get_tree().quit()
		return
	var t0 := Time.get_ticks_usec()
	_send_acc += delta
	if _send_acc >= 1.0 / PLAYER_HZ:
		_send_acc = fmod(_send_acc, 1.0 / PLAYER_HZ)
		_tick += 1
		if is_host():
			_send_players()
			_send_vehicles()
		else:
			_write_local(_state_buf, 0)
			bytes_out += ST_SIZE
			_c_state.rpc_id(1, _state_buf)
	if is_host():
		_bot_acc += delta
		if _bot_acc >= 1.0 / BOT_HZ:
			_bot_acc = fmod(_bot_acc, 1.0 / BOT_HZ)
			_send_bots()
		_host_rules(delta)
	Prof.add(Prof.MAP, Time.get_ticks_usec() - t0)


# ------------------------------------------------------------------ состояние игрока (23 байта)
func _write_local(b: PackedByteArray, off: int) -> void:
	var p: Player = Game.player
	var pos := p.global_position
	b.encode_float(off, pos.x)
	b.encode_float(off + 4, pos.y)
	b.encode_float(off + 8, pos.z)
	b.encode_u16(off + 12, int(fposmod(p.yaw, TAU) / TAU * 65535.0))
	b.encode_s8(off + 14, clampi(int(p.pitch / 1.5 * 127.0), -127, 127))
	var f := 0
	if p.crouching:
		f |= 1
	if p.dead:
		f |= 2
	if p.sprinting:
		f |= 4
	if p.fired_recently():
		f |= 8
	if p.vehicle and p.vehicle.hand_in:
		f |= 16
	b.encode_u8(off + 15, f)
	b.encode_u8(off + 16, p.weapons.cur)
	b.encode_u8(off + 17, clampi(int(p.hp), 0, 255))
	var vi := 255
	var st := 0.0
	var th := 0.0
	if p.vehicle:
		vi = p.vehicle.net_id
		st = p.vehicle.steer_in
		th = p.vehicle.throttle_in
	b.encode_u8(off + 18, vi)
	b.encode_s8(off + 19, clampi(int(st * 127.0), -127, 127))
	b.encode_s8(off + 20, clampi(int(th * 127.0), -127, 127))
	b.encode_s8(off + 21, clampi(int(p.velocity.x * 10.0), -127, 127))
	b.encode_s8(off + 22, clampi(int(p.velocity.z * 10.0), -127, 127))


func _read_state(id: int, b: PackedByteArray, off: int) -> void:
	var av: NetAvatar = avatars.get(id)
	if av == null or not is_instance_valid(av):
		return
	var pos := Vector3(b.decode_float(off), b.decode_float(off + 4), b.decode_float(off + 8))
	var yaw := b.decode_u16(off + 12) / 65535.0 * TAU
	var pitch := b.decode_s8(off + 14) / 127.0 * 1.5
	var f := b.decode_u8(off + 15)
	av.slot = b.decode_u8(off + 16)
	av.hp_net = b.decode_u8(off + 17)
	var vi := b.decode_u8(off + 18)
	var veh: Vehicle = null
	if vi < Game.vehicles.size():
		veh = Game.vehicles[vi]
	av.steer = b.decode_s8(off + 19) / 127.0
	av.throttle = b.decode_s8(off + 20) / 127.0
	var vel := Vector3(b.decode_s8(off + 21) / 10.0, 0.0, b.decode_s8(off + 22) / 10.0)
	av.net_state(pos, yaw, pitch, f & 1 != 0, f & 2 != 0, f & 4 != 0, f & 8 != 0, veh, vel)
	if veh != null and veh.net_driver == id and is_host():
		veh.net_input(av.steer, av.throttle, f & 16 != 0)  # водитель-клиент: ввод в физику хоста


@rpc("any_peer", "call_remote", "unreliable_ordered", 1)
func _c_state(b: PackedByteArray) -> void:
	bytes_in += b.size()
	if b.size() == ST_SIZE:
		_read_state(multiplayer.get_remote_sender_id(), b, 0)


## Хост → все: состояние всех игроков (каждому — без него самого).
func _send_players() -> void:
	var ids: Array = players.keys()
	if ids.size() < 2:
		return
	for to in ids:
		if to == 1:
			continue
		var n := ids.size() - 1
		var b := PackedByteArray()
		b.resize(1 + n * (4 + ST_SIZE))
		b.encode_u8(0, n)
		var off := 1
		for id in ids:
			if id == to:
				continue
			b.encode_u32(off, id)
			if id == 1:
				_write_local(b, off + 4)
			else:
				_write_avatar(avatars.get(id), b, off + 4)
			off += 4 + ST_SIZE
		bytes_out += b.size()
		_s_players.rpc_id(to, b)


func _write_avatar(av: NetAvatar, b: PackedByteArray, off: int) -> void:
	if av == null or not is_instance_valid(av):
		return
	var pos := av._to
	b.encode_float(off, pos.x)
	b.encode_float(off + 4, pos.y)
	b.encode_float(off + 8, pos.z)
	b.encode_u16(off + 12, int(fposmod(av._yaw_to, TAU) / TAU * 65535.0))
	b.encode_s8(off + 14, clampi(int(av.aim_pitch / 1.5 * 127.0), -127, 127))
	var f := 0
	if av.crouching:
		f |= 1
	if av.dead:
		f |= 2
	if av.sprinting:
		f |= 4
	if av.fired_recently():
		f |= 8
	b.encode_u8(off + 15, f)
	b.encode_u8(off + 16, av.slot)
	b.encode_u8(off + 17, av.hp_net)
	b.encode_u8(off + 18, av.vehicle.net_id if av.vehicle else 255)
	b.encode_s8(off + 19, 0)
	b.encode_s8(off + 20, 0)
	b.encode_s8(off + 21, clampi(int(av.velocity.x * 10.0), -127, 127))
	b.encode_s8(off + 22, clampi(int(av.velocity.z * 10.0), -127, 127))


@rpc("authority", "call_remote", "unreliable_ordered", 1)
func _s_players(b: PackedByteArray) -> void:
	bytes_in += b.size()
	if not in_match or b.size() < 1:
		return
	var n := b.decode_u8(0)
	var off := 1
	for i in n:
		if off + 4 + ST_SIZE > b.size():
			return
		var id := b.decode_u32(off)
		if id != my_id():
			if not avatars.has(id) and players.has(id):
				_make_avatar(id)
			_read_state(id, b, off + 4)
		off += 4 + ST_SIZE


# ------------------------------------------------------------------ боты (11 байт, 10 Гц, в радиусе 250 м)
## Записей в одном пакете: 90 × 11 + 2 = 992 байта — меньше MTU (иначе ENet дробит, теряется весь снапшот).
const BOT_PER_PKT := 90
var _bot_rec := PackedByteArray()
var _bot_pos := PackedVector3Array()
var _bot_key := PackedInt64Array()
var _bot_idx := PackedInt32Array()


func _send_bots() -> void:
	if avatars.is_empty():
		return
	_bot_tick += 1  # один раз за снапшот: полный повтор каждого бота раз в 10 снапшотов (1 с) у всех клиентов
	# записи живых ботов считаются один раз на снапшот, дальше — только отбор по дальности для каждого клиента
	var ne := Game.enemies.size()
	_bot_rec.resize(ne * BOT_SIZE)
	_bot_pos.resize(ne)
	_bot_key.resize(ne)
	_bot_idx.resize(ne)
	var m := 0
	for i in ne:
		var e: Enemy = Game.enemies[i]
		if e.state == Enemy.St.DEAD:
			continue
		var gp := e.global_position
		var x := clampi(roundi(gp.x * 16.0), -32768, 32767)
		var y := clampi(roundi(gp.y * 32.0), -32768, 32767)
		var z := clampi(roundi(gp.z * 16.0), -32768, 32767)
		var yw := int(fposmod(e.yaw, TAU) / TAU * 256.0) & 255
		var pt := clampi(int(e.aim_pitch / 1.2 * 127.0), -127, 127)
		var f := 0
		if e.state == Enemy.St.COMBAT:
			f = 2
		elif e.state == Enemy.St.INVESTIGATE:
			f = 1
		if e.want_crouch:
			f |= 4
		if e.sees and e.react_t <= 0.4:
			f |= 8
		var off := m * BOT_SIZE
		_bot_rec.encode_u16(off, i)
		_bot_rec.encode_s16(off + 2, x)
		_bot_rec.encode_s16(off + 4, y)
		_bot_rec.encode_s16(off + 6, z)
		_bot_rec.encode_u8(off + 8, yw)
		_bot_rec.encode_s8(off + 9, pt)
		_bot_rec.encode_u8(off + 10, f)
		# подпись без выделения памяти: поля, упакованные в одно 64-битное число
		_bot_key[m] = ((x & 0xFFFF) | ((y & 0xFFFF) << 16) | ((z & 0xFFFF) << 32) | (yw << 48) | ((pt & 0xFF) << 56)) ^ (f << 44)
		_bot_pos[m] = gp
		_bot_idx[m] = i
		m += 1
	var r2 := BOT_RANGE * BOT_RANGE
	for id in avatars:
		var av: NetAvatar = avatars[id]
		if not is_instance_valid(av) or not _ready_peers.has(id):
			continue
		var c := av._to
		if not _sent_sig.has(id):
			_sent_sig[id] = {}
		var sig: Dictionary = _sent_sig[id]
		var b := PackedByteArray()
		var n := 0
		for k in m:
			if _bot_pos[k].distance_squared_to(c) > r2:
				continue
			var i := _bot_idx[k]
			var key := _bot_key[k]
			if int(sig.get(i, 0)) == key and (_bot_tick + i) % 10 != 0:
				continue
			sig[i] = key
			if n == 0:
				b.resize(2 + BOT_PER_PKT * BOT_SIZE)
			var src := k * BOT_SIZE
			var dst := 2 + n * BOT_SIZE
			for j in BOT_SIZE:
				b[dst + j] = _bot_rec[src + j]
			n += 1
			if n == BOT_PER_PKT:
				_flush_bots(int(id), b, n)
				n = 0
		if n > 0:
			_flush_bots(int(id), b, n)


func _flush_bots(id: int, b: PackedByteArray, n: int) -> void:
	b.resize(2 + n * BOT_SIZE)
	b.encode_u16(0, n)
	bot_recs += n
	bytes_out += b.size()
	_s_bots.rpc_id(id, b)


@rpc("authority", "call_remote", "unreliable_ordered", 2)
func _s_bots(b: PackedByteArray) -> void:
	bytes_in += b.size()
	if not in_match or b.size() < 2:
		return
	var n := b.decode_u16(0)
	bot_recs += n
	for k in n:
		var off := 2 + k * BOT_SIZE
		if off + BOT_SIZE > b.size():
			return
		var i := b.decode_u16(off)
		if i >= Game.enemies.size():
			continue
		var e: Enemy = Game.enemies[i]
		var pos := Vector3(b.decode_s16(off + 2) / 16.0, b.decode_s16(off + 4) / 32.0, b.decode_s16(off + 6) / 16.0)
		e.net_apply(pos, b.decode_u8(off + 8) / 256.0 * TAU, b.decode_s8(off + 9) / 127.0 * 1.2, b.decode_u8(off + 10))


# машины (снапшоты _s_veh, места, ввод водителя-клиента) — блок «Машины по сети» ниже


# ================================================================== стрельба
## Свой выстрел (вызывает Weapons._fire): хост рассылает вспышку/звук/трассер остальным,
## клиент отправляет хосту — попадания по ботам считает хост.
func local_shot(origin: Vector3, dirs: PackedVector3Array) -> void:
	if not in_match:
		return
	var slot: int = Game.player.weapons.cur
	bytes_out += 16 + dirs.size() * 12
	if is_host():
		for id in avatars:
			if _near(id, origin, SHOT_RANGE):
				_shot_fx.rpc_id(id, 1, origin, dirs, slot)
	else:
		_c_shot.rpc_id(1, origin, dirs, slot)


func _near(id: int, pos: Vector3, r: float) -> bool:
	var av: NetAvatar = avatars.get(id)
	return av != null and is_instance_valid(av) and av._to.distance_squared_to(pos) < r * r


@rpc("any_peer", "call_remote", "reliable")
func _c_shot(origin: Vector3, dirs: PackedVector3Array, slot: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	bytes_in += 16 + dirs.size() * 12
	if not in_match or dirs.size() > 16 or not avatars.has(id):
		return
	slot = clampi(slot, 0, 3)
	var av: NetAvatar = avatars[id]
	if not is_instance_valid(av) or av.dead or av._to.distance_to(origin) > (36.0 if av.vehicle != null else 6.0):  # из машины до 33 м/с + задержка снапшота
		return  # выстрел не от своего аватара (или мёртвого) — не принимать
	for k in dirs.size():
		dirs[k] = dirs[k].normalized()
	_play_shot(id, origin, dirs, slot, false)
	for to in avatars:
		if to != id and _near(to, origin, SHOT_RANGE):
			_shot_fx.rpc_id(to, id, origin, dirs, slot)


@rpc("authority", "call_remote", "reliable")
func _shot_fx(id: int, origin: Vector3, dirs: PackedVector3Array, slot: int) -> void:
	bytes_in += 16 + dirs.size() * 12
	if in_match:
		_play_shot(id, origin, dirs, slot, true)


## Чужой выстрел: звук, вспышка, пули. visual — пули без урона (у клиента); у хоста пули настоящие.
func _play_shot(id: int, origin: Vector3, dirs: PackedVector3Array, slot: int, visual: bool) -> void:
	var av: NetAvatar = avatars.get(id)
	if av == null or not is_instance_valid(av) or Game.ballistics == null:
		return
	var lo: Array = loadouts.get(id, [])
	var d: Array = lo[slot] if slot >= 0 and slot < lo.size() else ["shot_ar", 0.0, 1.0, 880.0, 30.0, 0.25, 90.0, 3]
	av.shot_fx()
	var muzzle: Vector3 = origin if av.vehicle else av.muzzle_pos()
	var listener: Vector3 = Game.player.global_position
	Sfx.gunshot(String(d[0]), muzzle, listener, float(d[1]))
	if dirs.size() > 0:
		Game.fx.flash(muzzle + dirs[0] * 0.12)
	var tr := int(d[7])
	for k in dirs.size():
		Game.ballistics.fire(origin, dirs[k], float(d[3]), float(d[4]), av, true, k == 0 and tr > 0 and randi() % maxi(1, tr) == 0, muzzle, float(d[5]), visual)
	if not visual:
		Game.noise(av.global_position, float(d[6]))


## Хост: попадание пули/взрыва товарища по боту — сообщить ему (маркер, статистика).
func hit_confirm(id: int, res: Dictionary, dist: float) -> void:
	if id == 1 or id == 0:
		if Game.player:
			Game.player.on_hit_enemy(res, dist)
		return
	_hit.rpc_id(id, bool(res.get("killed", false)), String(res.get("zone", "")) == "head", dist)


@rpc("authority", "call_remote", "reliable")
func _hit(killed: bool, head: bool, dist: float) -> void:
	if in_match and Game.player:
		Game.player.on_hit_enemy({"killed": killed, "zone": "head" if head else "body"}, dist)


## Хост: выстрел бота — клиентам рядом (их игрок получает урон от своей копии пули).
func enemy_shot(e: Enemy, origin: Vector3, dir: Vector3, dmg: float, tracer: bool) -> void:
	if not in_match:
		return
	var i := e.net_idx
	if i < 0:
		return
	for id in avatars:
		if _ready_peers.has(id) and _near(id, origin, SHOT_RANGE):
			bytes_out += 40
			_e_shot.rpc_id(id, i, origin, dir, dmg, tracer)


@rpc("authority", "call_remote", "unreliable")
func _e_shot(i: int, origin: Vector3, dir: Vector3, dmg: float, tracer: bool) -> void:
	bytes_in += 40
	if not in_match or i >= Game.enemies.size() or Game.player == null:
		return
	var e: Enemy = Game.enemies[i]
	var muzzle := e.muzzle_pos()
	# пуля для вида (трассер, свист, попадания); урон своему игроку пришлёт хост (_damage)
	Game.ballistics.fire(origin, dir, 820.0 if e.kind == 2 else 715.0, dmg, e, false, tracer, muzzle, 0.3, true)
	Game.fx.flash(muzzle + dir * 0.12)
	Sfx.gunshot("shot_enemy", muzzle, Game.player.global_position, 2.0 if e.kind == 2 else 0.0)
	e.recoil_s = 1.0
	e.mark_t = maxf(e.mark_t, 5.0)


func enemy_died(e: Enemy, dir: Vector3) -> void:
	if not in_match:
		return
	if e.net_idx >= 0:
		_e_die.rpc(e.net_idx, dir)


@rpc("authority", "call_remote", "reliable")
func _e_die(i: int, dir: Vector3) -> void:
	if _defer(_e_die.bind(i, dir)):
		return
	if in_match and i >= 0 and i < Game.enemies.size():
		Game.enemies[i].net_die(dir)
		_log("бот #%d убит (сообщение хоста)" % i)


## Хост: новый бот посреди боя (высадка экипажа) — клиенты добавляют куклу в конец Game.enemies.
func enemy_spawned(e: Enemy) -> void:
	if in_match:
		_e_spawn.rpc(e.kind, e.position, e.yaw)


@rpc("authority", "call_remote", "reliable")
func _e_spawn(kind: int, pos: Vector3, yaw: float) -> void:
	if _defer(_e_spawn.bind(kind, pos, yaw)):
		return
	if in_match and Game.main:
		Game.main.spawn_puppet(kind, pos, yaw)


# ================================================================== гранаты
## Свой бросок: у всех появляется копия гранаты (одинаковый gid). Настоящая — у хоста (своя или копия клиентской):
## он шлёт событие взрыва с точкой (_g_boom); копия у клиента (Grenade.net_visual) только летит и взрывается по событию.
## Возвращает gid (0 — не в матче).
func local_grenade(pos: Vector3, vel: Vector3) -> int:
	if not in_match:
		return 0
	_gren_n += 1
	var gid := (my_id() << 16) | _gren_n
	if is_host():
		_grenade.rpc(pos, vel, 1, gid)
	else:
		_c_grenade.rpc_id(1, pos, vel, gid)
	return gid


@rpc("any_peer", "call_remote", "reliable")
func _c_grenade(pos: Vector3, vel: Vector3, gid: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not in_match or (gid >> 16) != id:
		return
	_spawn_grenade(pos, vel, id, gid)
	for to in avatars:
		if to != id:
			_grenade.rpc_id(to, pos, vel, id, gid)


@rpc("authority", "call_remote", "reliable")
func _grenade(pos: Vector3, vel: Vector3, owner_id: int, gid: int) -> void:
	if _defer(_grenade.bind(pos, vel, owner_id, gid)):
		return
	if in_match:
		_spawn_grenade(pos, vel, owner_id, gid)


func _spawn_grenade(pos: Vector3, vel: Vector3, owner_id: int, gid: int) -> void:
	if Game.mission == null or not Game.playing or owner_id == my_id():
		return
	var g := Grenade.new()
	g.owner_peer = owner_id
	g.gid = gid
	g.net_visual = is_client()
	g.position = pos
	g.linear_velocity = vel
	Game.fx.get_parent().add_child(g)


# ================================================================== миссия
## Клиент: действие с целью (заряд, разведданные) — решает хост.
func request_act(id: String) -> void:
	_c_act.rpc_id(1, id)


@rpc("any_peer", "call_remote", "reliable")
func _c_act(id: String) -> void:
	if not in_match or Game.mission == null:
		return
	# живой товарищ рядом с целью (как у своего игрока — подсказка в 2.8 м, с запасом на задержку)
	var av: NetAvatar = avatars.get(multiplayer.get_remote_sender_id())
	var o: Dictionary = Game.mission._obj(id)
	if av == null or not is_instance_valid(av) or av.dead or o.is_empty():
		return
	if av._to.distance_to(o.pos as Vector3) > 6.0:
		return
	Game.mission.host_act(id)


## Хост: событие миссии всем клиентам. kind: 0 — заряд установлен, 1 — разведданные, 2 — подрыв.
func mission_event(kind: int, id: String) -> void:
	if in_match:
		_m_act.rpc(kind, id)


@rpc("authority", "call_remote", "reliable")
func _m_act(kind: int, id: String) -> void:
	if _defer(_m_act.bind(kind, id)):
		return
	if in_match and Game.mission:
		Game.mission.net_event(kind, id)


func _msg_all(text: String) -> void:
	if Game.hud:
		Game.hud.show_message(text, 4.0)
	if is_host() and in_match:
		_msg.rpc(text)


@rpc("authority", "call_remote", "reliable")
func _msg(text: String) -> void:
	if in_match and Game.hud:
		Game.hud.show_message(text, 4.0)


## Хост: правила кооператива — все погибли → провал; эвакуация (ждём всех живых или таймер).
func _host_rules(delta: float) -> void:
	if _ended or Game.main == null or Game.main.ended:
		return
	var alive := 0
	var at_lz := 0
	var lz := {}
	if Game.mission:
		lz = Game.mission._obj("lz")
	var lz_open: bool = not lz.is_empty() and not bool(lz.get("locked", false))
	var lzp: Vector3 = lz.get("pos", Vector3.ZERO)
	var p: Player = Game.player
	if not p.dead:
		alive += 1
		if lz_open and p.global_position.distance_to(lzp) < 7.0:
			at_lz += 1
	for id in avatars:
		var av: NetAvatar = avatars[id]
		if is_instance_valid(av) and not av.dead:
			alive += 1
			if lz_open and av._to.distance_to(lzp) < 7.0:
				at_lz += 1
	if alive == 0:
		_alive_t += delta
		if _alive_t > 2.0:
			end_match(false)
		return
	_alive_t = 0.0
	if at_lz == 0:
		_evac_t = -1.0
		_evac_publish(at_lz, alive)
		return
	if at_lz >= alive:
		end_match(true)
		return
	if _evac_t < 0.0:
		_evac_t = EVAC_WAIT
		_evac_msg_t = 0.0
	_evac_t -= delta
	_evac_msg_t -= delta
	_evac_publish(at_lz, alive)
	if _evac_msg_t <= 0.0:
		_evac_msg_t = 10.0
		_msg_all("Эвакуация через %d с — у вертолёта %d из %d" % [int(ceil(_evac_t)), at_lz, alive])
	if _evac_t <= 0.0:
		end_match(true)


func end_match(success: bool) -> void:
	if _ended:
		return
	_ended = true
	var team: Array = []
	if is_host():
		_s_req_stats.rpc()  # свежие цифры клиентов до итогов
		await get_tree().create_timer(0.4).timeout
		if not in_match or not is_host() or not _ended:
			return  # за 0,4 с матч закрыли или начался новый
		team = _team_report()
		_end.rpc(success, team)
	_finish(success, team)


@rpc("authority", "call_remote", "reliable")
func _end(success: bool, team: Array) -> void:
	if _defer(_end.bind(success, team)):
		return
	_ended = true
	_finish(success, team)


func _finish(success: bool, team: Array = []) -> void:
	_ovl_set("death", "")
	_ovl_set("evac", "")
	_resp_t = -1.0
	if Game.mission:
		Game.mission.finished = true
	if Game.main and not Game.main.ended:
		var why := ""
		if not team.is_empty():
			why = "Группа эвакуирована." if success else "Отряд уничтожен."
		Game.main.finish(success, why, _team_lines(team))


## Живой товарищ (для возрождения рядом): позиция или Vector3.INF.
func alive_mate_pos() -> Vector3:
	for id in avatars:
		var av: NetAvatar = avatars[id]
		if is_instance_valid(av) and not av.dead and av._got:
			if av.vehicle and is_instance_valid(av.vehicle):
				return av.vehicle.exit_point()
			var fwd := Vector3(-sin(av._yaw_to), 0, -cos(av._yaw_to))
			return av._to - fwd * 1.3 + Vector3(0, 0.3, 0)
	return Vector3.INF


# ================================================================== урон игроку от хоста (удар машины)
## Хост: урон товарищу (пуля бота попала в его аватар, удар машины). Свой игрок — сразу.
func damage_peer(id: int, dmg: float, from: Vector3) -> void:
	if id == my_id():
		if Game.player:
			Game.player.take_damage(dmg, from)
	elif in_match and is_host():
		bytes_out += 16
		_damage.rpc_id(id, dmg, from)


@rpc("authority", "call_remote", "reliable")
func _damage(dmg: float, from: Vector3) -> void:
	if _defer(_damage.bind(dmg, from)):
		return
	if in_match and Game.player:
		Game.player.take_damage(dmg, from)


# === Машины по сети ===
## Физика машин — у хоста. Клиент: машины — куклы (Vehicle.net_puppet) по снапшотам _s_veh; чтобы сесть,
## просит хоста (_c_veh_req), хост выдаёт место (водитель — первым) и рассылает места всем (_v_seats) —
## двое на одно место не сядут. Водитель-клиент шлёт руль/газ/ручник в своём _c_state (20 Гц), хост
## подаёт их в физику (Vehicle.net_input); тишина > 0.6 с или отвал — машина тормозит. Выход — локально
## у выходящего + _c_veh_leave. Урон экипажу от ударов (veh_crew_damage → damage_peer), при взрыве игроки
## выбрасываются у себя и получают урон своего взрыва (Fx._blast_player).

## Клиент: ждём ответа хоста на просьбу сесть (номер машины, −1 — нет) и время просьбы.
var _veh_req := -1
var _veh_req_ms := 0
## Клиент: номер последней просьбы — хост возвращает его в ответе (_v_seats), запоздалый ответ на старую не сажает.
var _veh_req_n := 0
var _rtt_ms := 0
var _rtt_at := 0
const VEH_PER_PKT := 30  ## 5 + 30 × 35 = 1055 байт — меньше MTU


## Половина пинга до хоста, с (клиент; упреждение своей машины). Обновляется раз в 0.5 с.
func rtt_half() -> float:
	if not is_client() or _peer == null:
		return 0.0
	var now := Time.get_ticks_msec()
	if now - _rtt_at > 500:
		_rtt_at = now
		var pp := _peer.get_peer(1)
		if pp:
			_rtt_ms = int(pp.get_statistic(ENetPacketPeer.PEER_ROUND_TRIP_TIME))
	return clampf(_rtt_ms * 0.0005, 0.0, 0.15)


## Клиент хочет сесть в машину v (Player.enter_vehicle): место решает хост.
func request_enter(v: Vehicle) -> void:
	if not in_match or not is_client() or v == null or v.dead:
		return
	var now := Time.get_ticks_msec()
	if _veh_req >= 0 and now - _veh_req_ms < 2500:
		return  # ответ ещё в пути — не повторять
	_veh_req = v.net_id
	_veh_req_ms = now
	_veh_req_n += 1
	_c_veh_req.rpc_id(1, v.net_id, _veh_req_n)


@rpc("any_peer", "call_remote", "reliable")
func _c_veh_req(vi: int, req: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not in_match or vi < 0 or vi >= Game.vehicles.size():
		return
	var v: Vehicle = Game.vehicles[vi]
	var av: NetAvatar = avatars.get(id)
	var why := ""
	if av == null or not is_instance_valid(av) or av.dead:
		why = "Нельзя сесть"
	elif v.dead:
		why = "Машина уничтожена"
	elif _seat_anywhere(id) != null:
		why = "Вы уже в машине"
	elif av._to.distance_to(v.global_position) > 9.0:
		why = "Слишком далеко от машины"
	var s := -1 if why != "" else v.free_seat()
	if why == "" and s < 0:
		why = "Свободных мест нет"
	if why != "":
		_v_deny.rpc_id(id, vi, why, req)
		return
	host_take_seat(v, s, id, req)


## Хост: занять место s машины v за peer (1 — сам хост) и разослать места (req — номер просьбы клиента).
func host_take_seat(v: Vehicle, s: int, peer: int, req := 0) -> void:
	v.seats[s] = peer
	if s == 0 and peer != 1:
		v.net_set_driver(peer)
	_log("машина #%d: место %d — peer %d" % [v.net_id, s, peer])
	_send_seats(v, peer, req)


## Хост → все: места машины; who/req — кому и на какую просьбу это ответ (0 — просто изменение).
func _send_seats(v: Vehicle, who := 0, req := 0) -> void:
	if in_match and is_host():
		bytes_out += 16 + Vehicle.SEATS * 4
		_v_seats.rpc(v.net_id, v.seats, who, req)


## Хост: клиент вошёл в бой (_c_ready) — прислать занятые места всех машин (посадки до его готовности).
func _veh_sync(id: int) -> void:
	for v in Game.vehicles:
		if is_instance_valid(v) and v.seats != PackedInt32Array([0, 0, 0, 0]):
			bytes_out += 16 + Vehicle.SEATS * 4
			_v_seats.rpc_id(id, v.net_id, v.seats, 0, 0)


## Хост: машина, в которой сидит peer (null — пешком).
func _seat_anywhere(peer: int) -> Vehicle:
	for v in Game.vehicles:
		if is_instance_valid(v) and v.seat_of(peer) >= 0:
			return v
	return null


## Хост: освободить место peer в машине v (водитель — машина тормозит).
func _free_seat(v: Vehicle, peer: int) -> void:
	var k := v.seat_of(peer)
	if k < 0:
		return
	v.seats[k] = 0
	if k == 0 and peer != 1:
		v.net_set_driver(0)
	_log("машина #%d: место %d свободно (peer %d)" % [v.net_id, k, peer])
	_send_seats(v)


@rpc("authority", "call_remote", "reliable")
func _v_deny(vi: int, why: String, req: int) -> void:
	if _veh_req == vi and req == _veh_req_n:
		_veh_req = -1
	if in_match and Game.hud:
		Game.hud.show_message(why, 2.5)


## Все: места машины vi (от хоста). Клиент садится по ответу на свою просьбу или выходит, если его места нет.
@rpc("authority", "call_remote", "reliable")
func _v_seats(vi: int, st: PackedInt32Array, who: int, req: int) -> void:
	bytes_in += 16 + st.size() * 4
	if _defer(_v_seats.bind(vi, st, who, req)):
		return
	if not in_match or vi < 0 or vi >= Game.vehicles.size() or st.size() != Vehicle.SEATS:
		return
	var v: Vehicle = Game.vehicles[vi]
	v.seats = st
	v.net_seats_changed()
	var p: Player = Game.player
	if p == null:
		return
	var k := st.find(my_id())
	if p.vehicle == v and k < 0:
		p.exit_vehicle(true)  # хост снял с места
	elif p.vehicle == null and k >= 0:
		if who == my_id() and req == _veh_req_n and _veh_req == vi and not p.dead and not v.dead:
			_veh_req = -1
			p.board(v, k)
		else:
			_c_veh_leave.rpc_id(1, vi)  # ответ опоздал (просьба снята, игрок погиб) — освободить место


## Свой игрок вышел из машины (Player.exit_vehicle): хост освобождает место сам, клиент сообщает хосту.
func vehicle_left(v: Vehicle) -> void:
	if not in_match or v == null:
		return
	if is_host():
		_free_seat(v, 1)
	else:
		var k := v.seat_of(my_id())
		if k >= 0:
			v.seats[k] = 0
			v.net_seats_changed()
		_c_veh_leave.rpc_id(1, v.net_id)


@rpc("any_peer", "call_remote", "reliable")
func _c_veh_leave(vi: int) -> void:
	if in_match and vi >= 0 and vi < Game.vehicles.size():
		_free_seat(Game.vehicles[vi], multiplayer.get_remote_sender_id())


## Хост: отвалился peer — освободить его места (машина без водителя тормозит).
func _veh_peer_gone(id: int) -> void:
	for v in Game.vehicles:
		if is_instance_valid(v) and v.seat_of(id) >= 0:
			_free_seat(v, id)


## Хост: машина уничтожена — все места свободны (игроки выбрасываются у себя по _v_event).
func veh_clear(v: Vehicle) -> void:
	v.net_set_driver(0)
	for k in Vehicle.SEATS:
		v.seats[k] = 0
	_send_seats(v)


## Хост: удар машины — урон всем сидящим, кроме своего водителя (его ранит Vehicle.crash сама).
func veh_crew_damage(v: Vehicle, dmg: float, from: Vector3) -> void:
	if not is_host():
		return
	for k in Vehicle.SEATS:
		var peer := v.seats[k]
		if peer == 0 or (peer == 1 and k == 0 and v.player != null):
			continue
		damage_peer(peer, dmg, from)


## Хост → клиенты: снапшоты машин (едущие 20 Гц, стоящие раз в 2 с, по очереди).
func _send_vehicles() -> void:
	if avatars.is_empty() or Game.vehicles.is_empty():
		return
	var b := PackedByteArray()
	var n := 0
	var now := Time.get_ticks_msec()
	for v in Game.vehicles:
		if not is_instance_valid(v):
			continue
		var moving: bool = not v.dead and (not v.freeze or v._kin) and not v.sleeping
		if not moving and (_tick + v.net_id) % 40 != 0:
			continue
		if n == 0:
			b.resize(5 + VEH_PER_PKT * VEH_SIZE)
		var off := 5 + n * VEH_SIZE
		var xf: Transform3D = v.global_transform
		var q := xf.basis.get_rotation_quaternion()
		var lv: Vector3 = Vector3.ZERO if v.freeze and not v._kin else v.linear_velocity
		var av: Vector3 = Vector3.ZERO if v.freeze else v.angular_velocity
		if v._kin:
			lv = -xf.basis.z * v.cruise  # кинематическая дальняя ИИ-машина едет с крейсерской скоростью
		b.encode_u8(off, v.net_id)
		b.encode_float(off + 1, xf.origin.x)
		b.encode_float(off + 5, xf.origin.y)
		b.encode_float(off + 9, xf.origin.z)
		b.encode_s16(off + 13, roundi(q.x * 32767.0))
		b.encode_s16(off + 15, roundi(q.y * 32767.0))
		b.encode_s16(off + 17, roundi(q.z * 32767.0))
		b.encode_s16(off + 19, roundi(q.w * 32767.0))
		b.encode_s16(off + 21, clampi(roundi(lv.x * 100.0), -32767, 32767))
		b.encode_s16(off + 23, clampi(roundi(lv.y * 100.0), -32767, 32767))
		b.encode_s16(off + 25, clampi(roundi(lv.z * 100.0), -32767, 32767))
		b.encode_s16(off + 27, clampi(roundi(av.x * 1000.0), -32767, 32767))
		b.encode_s16(off + 29, clampi(roundi(av.y * 1000.0), -32767, 32767))
		b.encode_s16(off + 31, clampi(roundi(av.z * 1000.0), -32767, 32767))
		var f := 0
		if v.ai or v.player != null or v.net_driver != 0:
			f |= 1
		if v.dead:
			f |= 2
		if v.ai:
			f |= 4
		b.encode_u8(off + 33, f)
		b.encode_u8(off + 34, clampi(roundi(v.hp / maxf(v.hp_max, 1.0) * 255.0), 0, 255))
		n += 1
		if n == VEH_PER_PKT:
			_flush_veh(b, n, now)
			n = 0
	if n > 0:
		_flush_veh(b, n, now)


func _flush_veh(b: PackedByteArray, n: int, now: int) -> void:
	b.resize(5 + n * VEH_SIZE)
	b.encode_u8(0, n)
	b.encode_u32(1, now)
	for id in avatars:
		bytes_out += b.size()
		_s_veh.rpc_id(id, b)


@rpc("authority", "call_remote", "unreliable_ordered", 3)
func _s_veh(b: PackedByteArray) -> void:
	bytes_in += b.size()
	if not in_match or b.size() < 5:
		return
	var n := b.decode_u8(0)
	var ms := int(b.decode_u32(1))
	for k in n:
		var off := 5 + k * VEH_SIZE
		if off + VEH_SIZE > b.size():
			return
		var i := b.decode_u8(off)
		if i >= Game.vehicles.size():
			continue
		var v: Vehicle = Game.vehicles[i]
		var pos := Vector3(b.decode_float(off + 1), b.decode_float(off + 5), b.decode_float(off + 9))
		var q := Quaternion(b.decode_s16(off + 13) / 32767.0, b.decode_s16(off + 15) / 32767.0, b.decode_s16(off + 17) / 32767.0, b.decode_s16(off + 19) / 32767.0).normalized()
		var lv := Vector3(b.decode_s16(off + 21), b.decode_s16(off + 23), b.decode_s16(off + 25)) / 100.0
		var av := Vector3(b.decode_s16(off + 27), b.decode_s16(off + 29), b.decode_s16(off + 31)) / 1000.0
		v.net_apply(Transform3D(Basis(q), pos), lv, av, b.decode_u8(off + 33), b.decode_u8(off + 34) / 255.0, ms)
# === конец блока «Машины по сети» ===


# ================================================================== машины: события
## Хост: машина загорелась (ev 0) / взорвалась (ev 1).
func vehicle_event(v: Vehicle, ev: int) -> void:
	if in_match:
		_v_event.rpc(v.net_id, ev)


@rpc("authority", "call_remote", "reliable")
func _v_event(vi: int, ev: int) -> void:
	if _defer(_v_event.bind(vi, ev)):
		return
	if not in_match or vi < 0 or vi >= Game.vehicles.size():
		return
	var v: Vehicle = Game.vehicles[vi]
	if ev == 1:
		v.explode(false)
	else:
		v.net_burn()


# ================================================================== статистика и автозапуск (проверки)
## Раз в 5 с: строка NET: в консоль (трафик полезной нагрузки и ENet с заголовками, боты в снапшотах).
func _stats(delta: float) -> void:
	if not verbose:
		return
	_stat_t += delta
	if _stat_t < 5.0:
		return
	_print_stats(_stat_t)
	_stat_t = 0.0


func _print_stats(dt: float) -> void:
	var dout := bytes_out - _stat_out
	var din := bytes_in - _stat_in
	var db := bot_recs - _stat_bots
	_stat_out = bytes_out
	_stat_in = bytes_in
	_stat_bots = bot_recs
	var puppets := 0
	for e in Game.enemies:
		if is_instance_valid(e) and e.alive():
			puppets += 1
	print("NET: %s игроков %d, товарищей %d, ботов %d (живых %d), записей ботов %.0f/с, выход %.0f Б/с, вход %.0f Б/с (ENet %.0f/%.0f Б/с)" % [
		role(), players.size(), avatars.size(), Game.enemies.size(), puppets, db / dt, dout / dt, din / dt, enet_rate_out, enet_rate_in])


func _arg_val(prefix: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(prefix):
			return a.substr(prefix.length())
	return ""


## Автозапуск по аргументам: --nethost / --netjoin=IP (см. шапку файла).
func _auto() -> void:
	var args := OS.get_cmdline_user_args()
	var as_host := "--nethost" in args
	var ip := _arg_val("--netjoin=")
	if (not as_host and ip == "") or Game.arg_prefix("--nettest"):
		return  # --nettest (scripts/net_test.gd) сам вызывает host/join/start_match
	var nm := _arg_val("--netname=")
	if nm != "":
		my_name = nm
	var q := _arg_val("--netquit=")
	if q != "":
		_quit_after = maxf(1.0, float(q))
	# ждать главное меню (карта построена), иначе перезагрузка сцены оборвёт загрузку
	while Game.main == null or not is_instance_valid(Game.main) or Game.main.menu == null or Game.main.menu.current != "main":
		await get_tree().process_frame
	if as_host:
		var err := host()
		print("NET: хост на порту %d: %s" % [PORT, error_string(err)])
		if err != OK:
			return
		var want := 2
		if _arg_val("--netwait=") != "":
			want = clampi(int(_arg_val("--netwait=")), 1, MAX_PLAYERS)
		var t := 0.0
		while players.size() < want and t < 120.0:
			await get_tree().create_timer(0.25).timeout
			t += 0.25
		print("NET: игроков %d из %d — старт матча, карта %d" % [players.size(), want, int(Settings.data.map)])
		start_match(int(Settings.data.map))
	else:
		var t := 0.0
		while t < 40.0:
			var err := join(ip)
			if err != OK:
				print("NET: join %s: %s" % [ip, error_string(err)])
			while _joining:
				await get_tree().process_frame
			if online:
				print("NET: подключено к %s, мой id %d, игроков %d" % [ip, my_id(), players.size()])
				return
			await get_tree().create_timer(1.0).timeout
			t += 1.0 + _join_t
		print("NET: не удалось подключиться к %s" % ip)


# === Миссия по сети ===
## Задачи миссии (заряды, разведданные) — Net.request_act/_c_act/_m_act и Mission.host_act/net_event (хост решает, событие всем).
## Здесь: подсумки с боеприпасами, возрождение у товарища, экран ожидания/смерти (надпись поверх боя), итоги отряда,
## события гранат (см. «гранаты»), уведомления, переживающие выход в меню.
var grenades := {}  # gid -> Grenade (копии на этой машине)
## Последний взрыв гранаты (для проверок): сколько было и где.
var boom_n := 0
var boom_pos := Vector3.ZERO
var _gren_n := 0
var _resp_t := -1.0
var _ovl: CanvasLayer
var _ovl_lbl: Label
var _ovl_txt := {}  # ключ -> строка («death», «evac», «notice»)
var _notice_t := 0.0
var _evac_key := ""
var _team := {}  # peer -> [убито, в голову, выстрелов, попаданий] (клиенты шлют раз в секунду)
var _cstat_t := 0.0
var _nomate_t := 0.0
var _left_names := {}  # peer -> имя вышедшего бойца (его итоги остаются в отчёте)


func _mission_reset() -> void:
	_resp_t = -1.0
	_nomate_t = 0.0
	_evac_key = ""
	_team.clear()
	_left_names.clear()
	grenades.clear()
	_ovl_set("death", "")
	_ovl_set("evac", "")


## Каждый кадр (и вне матча — гаснет уведомление): возрождение, статистика клиента.
func _mission_tick(delta: float) -> void:
	if _notice_t > 0.0:
		_notice_t -= delta
		if _notice_t <= 0.0:
			_ovl_set("notice", "")
	if not in_match or not Game.playing or Game.player == null or _ended:
		return
	var p: Player = Game.player
	if p.dead:
		if alive_mate_pos() == Vector3.INF:
			_resp_t = -1.0
			_nomate_t += delta
			if _nomate_t > 1.5:  # не мельком: до первого пакета товарища его позиции ещё нет
				_ovl_set("death", "Вы погибли. Отряд уничтожен")
			else:
				_ovl_set("death", "Вы погибли")
		else:
			_nomate_t = 0.0
			if _resp_t < 0.0:
				_resp_t = RESPAWN_T
			_resp_t -= delta
			if _resp_t <= 0.0:
				_respawn_now()
			else:
				_ovl_set("death", "Вы погибли. Возрождение через %d с" % int(ceil(_resp_t)))
	else:
		_nomate_t = 0.0
		if _resp_t >= 0.0:
			_resp_t = -1.0
			_ovl_set("death", "")
	if is_client():
		_cstat_t += delta
		if _cstat_t >= 1.0:
			_cstat_t = 0.0
			var s: Dictionary = Game.stats
			_c_stats.rpc_id(1, [int(s.kills), int(s.headshots), int(s.shots), int(s.hits)])


## Игрок погиб (Main.on_player_dead): запустить отсчёт возрождения, если жив кто-то из отряда.
func player_died() -> void:
	_resp_t = RESPAWN_T if alive_mate_pos() != Vector3.INF else -1.0
	if Game.hud:
		Game.hud.show_message("Вы погибли", 3.0)


func _respawn_now() -> void:
	var p: Player = Game.player
	var at := _respawn_point()
	_resp_t = -1.0
	if at == Vector3.INF or p == null or not p.dead:
		return
	if Game.main:
		Game.main._thermal_off()
	p.respawn(at)
	var w: Weapons = p.weapons
	w.reload_stage = 0
	w.heat = 0.0
	w.kick = 0.0
	w.sway = Vector2.ZERO
	p.in_ads = false
	p.t_ads = false
	_ovl_set("death", "")
	if Game.hud:
		Game.hud.show_message("Вы возвращены в бой рядом с товарищем", 3.0)
	_log("возрождение у товарища: %s" % str(at))


## Безопасная точка возрождения у живого товарища. База — реальная позиция товарища (или выход из его машины);
## кандидаты: точка позади него (alive_mate_pos), затем кольца вокруг. Для каждого: луч от товарища без стен,
## земля внизу, капсула игрока свободна. Запасной вариант — позиция самого товарища.
func _respawn_point() -> Vector3:
	var base := Vector3.INF
	for id in avatars:
		var av: Variant = avatars[id]
		if is_instance_valid(av) and not av.dead and av._got:
			base = (av.vehicle as Vehicle).exit_point() if (av.vehicle and is_instance_valid(av.vehicle)) else (av._to as Vector3)
			break
	if base == Vector3.INF:
		return base
	var space := Game.player.get_world_3d().direct_space_state
	var cands: Array[Vector3] = []
	var back := alive_mate_pos()
	if back != Vector3.INF:
		cands.append(back - base)
	for r in [1.4, 2.4, 3.4]:
		for k in 8:
			var ang := TAU * k / 8.0
			cands.append(Vector3(cos(ang), 0.0, sin(ang)) * r)
	var cap := CapsuleShape3D.new()
	cap.radius = 0.34
	cap.height = 1.7
	var eye := base + Vector3(0, 1.2, 0)
	for c in cands:
		var q := PhysicsRayQueryParameters3D.create(eye, base + c + Vector3(0, 1.2, 0), Game.L_WORLD)
		if not space.intersect_ray(q).is_empty():
			continue
		var g := PhysicsRayQueryParameters3D.create(base + c + Vector3(0, 1.2, 0), base + c - Vector3(0, 3.0, 0), Game.L_WORLD)
		var h := space.intersect_ray(g)
		if h.is_empty():
			continue
		var pt: Vector3 = (h.position as Vector3) + Vector3(0, 0.05, 0)
		var sq := PhysicsShapeQueryParameters3D.new()
		sq.shape = cap
		sq.transform = Transform3D(Basis.IDENTITY, pt + Vector3(0, 0.95, 0))
		sq.collision_mask = Game.L_WORLD
		if space.intersect_shape(sq, 1).is_empty():
			return pt
	return base


# ------------------------------------------------------------------ подсумки
## Хост: новый подсумок (номер pid) — клиенты кладут такой же.
func pickup_drop(pid: int, pos: Vector3, yaw: float) -> void:
	if is_host() and in_match:
		_p_drop.rpc(pid, pos, yaw)


@rpc("authority", "call_remote", "reliable")
func _p_drop(pid: int, pos: Vector3, yaw: float) -> void:
	if _defer(_p_drop.bind(pid, pos, yaw)):
		return
	if in_match and Game.mission:
		Game.mission.make_pickup(pos, yaw, pid)


## Клиент: стою у подсумка pid — хост решает, кто успел.
func request_pickup(pid: int) -> void:
	if is_client() and in_match:
		_c_pickup.rpc_id(1, pid)


@rpc("any_peer", "call_remote", "reliable")
func _c_pickup(pid: int) -> void:
	var id := multiplayer.get_remote_sender_id()
	var av: NetAvatar = avatars.get(id)
	if not in_match or Game.mission == null or av == null or not is_instance_valid(av) or av.dead:
		return
	for n in Game.pickups:
		if is_instance_valid(n) and int(n.get_meta("pid", 0)) == pid:
			if av._to.distance_to((n as Node3D).global_position) > 4.5:
				return
			if Game.mission.take_pickup(pid):
				pickup_gone(pid, id, randf() < 0.2)
			return


## Хост: подсумок pid подобран игроком by — убрать у всех; подобравший (клиент) получает патроны (gren — и гранату).
func pickup_gone(pid: int, by: int, gren: bool) -> void:
	if is_host() and in_match:
		_p_gone.rpc(pid, by, gren)


@rpc("authority", "call_remote", "reliable")
func _p_gone(pid: int, by: int, gren: bool) -> void:
	if _defer(_p_gone.bind(pid, by, gren)):
		return
	if not in_match or Game.mission == null:
		return
	Game.mission.take_pickup(pid)
	if by == my_id() and Game.player and not Game.player.dead:
		Game.mission.apply_pickup(Game.player, gren)


# ------------------------------------------------------------------ взрыв гранаты
## Хост: граната gid взорвалась в точке pos.
func grenade_boom(gid: int, pos: Vector3, owner_id: int) -> void:
	if is_host() and in_match:
		boom_n += 1
		boom_pos = pos
		_g_boom.rpc(gid, pos, owner_id)


@rpc("authority", "call_remote", "reliable")
func _g_boom(gid: int, pos: Vector3, owner_id: int) -> void:
	if _defer(_g_boom.bind(gid, pos, owner_id)):
		return
	if not in_match or Game.mission == null or not Game.playing:
		return
	var g: Variant = grenades.get(gid)
	if g != null and is_instance_valid(g):
		(g as Node).queue_free()
	grenades.erase(gid)
	boom_n += 1
	boom_pos = pos
	Game.fx.explosion(pos, 10.0, 180.0, owner_id)


# ------------------------------------------------------------------ эвакуация и итоги
## Хост: сколько живых в зоне эвакуации — всем (надпись «ждём товарищей n/m»).
func _evac_publish(at: int, alive: int) -> void:
	var t := int(ceil(_evac_t)) if _evac_t > 0.0 and at > 0 else 0
	var key := "%d/%d/%d" % [at, alive, t]
	if key == _evac_key:
		return
	_evac_key = key
	_evac_show(at, alive, t)
	_evac_st.rpc(at, alive, t)


func _evac_show(at: int, alive: int, t: int) -> void:
	if at <= 0 or at >= alive:
		_ovl_set("evac", "")
		return
	var txt := "Эвакуация: в зоне %d из %d. Ждём товарищей" % [at, alive]
	if t > 0:
		txt += " (%d с)" % t
	_ovl_set("evac", txt)


@rpc("authority", "call_remote", "reliable")
func _evac_st(at: int, alive: int, t: int) -> void:
	if in_match and not _ended:
		_evac_show(at, alive, t)


@rpc("any_peer", "call_remote", "reliable")
func _c_stats(a: Array) -> void:
	var id := multiplayer.get_remote_sender_id()
	if not is_host() or not players.has(id) or a.size() != 4:
		return
	for v in a:
		if not (v is int):
			return
	_team[id] = [int(a[0]), int(a[1]), int(a[2]), int(a[3])]


## Хост просит клиентов прислать итоговую статистику перед итогами.
@rpc("authority", "call_remote", "reliable")
func _s_req_stats() -> void:
	if in_match:
		var s: Dictionary = Game.stats
		_c_stats.rpc_id(1, [int(s.kills), int(s.headshots), int(s.shots), int(s.hits)])


## Хост: итоги всех бойцов — [[имя, убито, в голову, выстрелов, попаданий], ...] (свои цифры берутся из Game.stats).
func _team_report() -> Array:
	var out: Array = []
	var s: Dictionary = Game.stats
	out.append([my_name, int(s.kills), int(s.headshots), int(s.shots), int(s.hits)])
	for id in players:
		if id == my_id():
			continue
		var t: Array = _team.get(id, [0, 0, 0, 0])
		out.append([String(players[id].get("name", "Игрок")), t[0], t[1], t[2], t[3]])
	for id in _left_names:
		if not players.has(id):
			var t2: Array = _team.get(id, [0, 0, 0, 0])
			out.append([String(_left_names[id]) + " (вышел)", t2[0], t2[1], t2[2], t2[3]])
	return out


func _team_lines(team: Array) -> Array:
	if team.is_empty():
		return []
	var kills := 0
	for r in team:
		kills += int(r[1])
	var out: Array = ["ОТРЯД: бойцов %d, уничтожено противников %d" % [team.size(), kills]]
	for r in team:
		var acc := 0
		if int(r[3]) > 0:
			acc = int(100.0 * float(r[4]) / float(r[3]))
		out.append("  %s: убито %d (в голову %d), точность %d%%" % [String(r[0]), int(r[1]), int(r[2]), acc])
	return out


# ------------------------------------------------------------------ надпись поверх боя
func _ovl_set(key: String, text: String) -> void:
	if text == "" and not _ovl_txt.has(key):
		return
	_ovl_txt[key] = text
	if _ovl == null:
		_ovl = CanvasLayer.new()
		_ovl.layer = 12
		add_child(_ovl)
		_ovl_lbl = Label.new()
		_ovl_lbl.set_anchors_preset(Control.PRESET_TOP_WIDE)
		_ovl_lbl.offset_top = 70.0
		_ovl_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_ovl_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_ovl_lbl.add_theme_font_size_override("font_size", 26)
		_ovl_lbl.add_theme_color_override("font_color", Color(1.0, 0.92, 0.7))
		_ovl_lbl.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.95))
		_ovl_lbl.add_theme_constant_override("outline_size", 8)
		_ovl.add_child(_ovl_lbl)
	var lines: Array[String] = []
	for k in ["notice", "death", "evac"]:
		var v: String = String(_ovl_txt.get(k, ""))
		if v != "":
			lines.append(v)
	_ovl_lbl.text = "\n".join(lines)
	_ovl.visible = not lines.is_empty()


## Уведомление поверх меню/боя на sec секунд (переживает выход в меню и перезагрузку сцены).
func _notice(text: String, sec: float) -> void:
	_notice_t = sec
	_ovl_set("notice", text)
