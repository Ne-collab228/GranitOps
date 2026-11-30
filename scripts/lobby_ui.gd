class_name LobbyUI
extends Node
## Лобби кооператива: «Игра с другом» -> создать / подключиться -> ожидание. Панели строятся в Menu.
## Используется только API Net: host/join/leave/online/is_host/players/my_name + сигналы.

const SAND := Color(0.93, 0.86, 0.68)
const PORT := 24680

var menu: Menu
var disc: NetDiscovery
var host_map := 0
var _addr_label: Label
var _players_host: Label
var _players_wait: Label
var _name_host: LineEdit
var _name_join: LineEdit
var _ip_edit: LineEdit
var _join_status: Label
var _games_box: VBoxContainer
var _msg_label: Label
var _map_btns: Array = []
var _connecting := false
var _conn_t := 0.0
var _games_sig := ""
var _addr_t := 0.0
var _test := false
var _wait_title: Label
var _start_btn: Button
var _hdr_host: Label
var _hdr_wait: Label
var _joined_map := ""


func build(m: Menu) -> void:
	menu = m
	disc = NetDiscovery.new()
	add_child(disc)
	host_map = clampi(int(Settings.data.map), 0, Level.MAPS.size() - 1)
	_test = _arg("--lobbytest") != ""
	_build_home()
	_build_host()
	_build_join()
	_build_wait()
	_build_msg()
	Net.peers_changed.connect(_refresh_players)
	Net.joined.connect(_on_joined)
	Net.join_failed.connect(_on_join_failed)
	Net.disconnected.connect(_on_disconnected)
	if _test:
		_run_test.call_deferred()


static func _arg(prefix: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a == prefix:
			return "1"
		if a.begins_with(prefix + "="):
			return a.get_slice("=", 1)
	return ""


func _center_box(key: String, width: float) -> VBoxContainer:
	var c := menu._panel(key, 0.55)
	var pc := PanelContainer.new()
	pc.set_anchors_preset(Control.PRESET_CENTER)
	pc.grow_horizontal = Control.GROW_DIRECTION_BOTH
	pc.grow_vertical = Control.GROW_DIRECTION_BOTH
	pc.custom_minimum_size = Vector2(width, 0)
	c.add_child(pc)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 12)
	pc.add_child(v)
	return v


## Половина экрана по якорям (левая 0..0.54, правая 0.56..1), с отступами — не перекрываются при любом соотношении сторон.
func _half(parent: Control, is_left: bool) -> PanelContainer:
	var pc := PanelContainer.new()
	pc.anchor_top = 0.0
	pc.anchor_bottom = 1.0
	pc.anchor_left = 0.0 if is_left else 0.56
	pc.anchor_right = 0.54 if is_left else 1.0
	pc.offset_left = 40 if is_left else 0
	pc.offset_right = 0 if is_left else -40
	pc.offset_top = 30
	pc.offset_bottom = -30
	parent.add_child(pc)
	return pc


func _title(text: String) -> Label:
	var t: Label = menu._label(text, 34, SAND)
	t.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	return t


func _name_row(edit_out: Array) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", 12)
	h.add_child(menu._label("Имя:", 22))
	var e := LineEdit.new()
	e.max_length = 16
	e.text = _my_name()
	e.custom_minimum_size = Vector2(300, 54)
	e.add_theme_font_size_override("font_size", 24)
	e.text_changed.connect(func(t: String):
		Net.my_name = t.strip_edges() if t.strip_edges() != "" else "Игрок"
		for o in [_name_host, _name_join]:  # второе поле показывает то же имя
			if o != null and o != e and o.text != t:
				o.text = t)
	e.text_submitted.connect(func(_t): e.release_focus())
	h.add_child(e)
	edit_out.append(e)
	return h


func _my_name() -> String:
	var n := str(Settings.data.get("pname", "")).strip_edges()
	if n == "":
		n = "Игрок"
	return n


func _save_name(e: LineEdit) -> void:
	var n := e.text.strip_edges()
	if n == "":
		n = "Игрок"
	Net.my_name = n
	if not _test:
		Settings.data["pname"] = n
		Settings.save()


# ------------------------------------------------------------------ экраны
func _build_home() -> void:
	var v := _center_box("lobby_home", 460)
	v.add_child(_title("ИГРА С ДРУГОМ"))
	var h: Label = menu._label("Кооператив до 4 человек по Wi-Fi или точке доступа", 16, Color(1, 1, 1, 0.65))
	h.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(h)
	v.add_child(menu._button("СОЗДАТЬ ИГРУ", open_host))
	v.add_child(menu._button("ПОДКЛЮЧИТЬСЯ", open_join))
	v.add_child(menu._button("НАЗАД", func(): menu.show_panel("main")))


func _build_host() -> void:
	var c: Control = menu._panel("lobby_host", 0.5)
	var left := _half(c, true)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	left.add_child(v)
	v.add_child(menu._label("СОЗДАТЬ ИГРУ", 32, SAND))
	var ed := []
	v.add_child(_name_row(ed))
	_name_host = ed[0]
	_addr_label = menu._label("", 40, Color.WHITE)
	_addr_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(_addr_label)
	var hint: Label = menu._label("Включите точку доступа на этом телефоне, друг подключается к ней по Wi-Fi.", 18, Color(1, 1, 1, 0.65))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(hint)
	_hdr_host = menu._label("ИГРОКИ", 20, SAND)
	v.add_child(_hdr_host)
	_players_host = menu._label("", 22)
	_players_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	v.add_child(_players_host)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	v.add_child(hb)
	_start_btn = menu._button("НАЧАТЬ", _start_pressed, 340.0)
	hb.add_child(_start_btn)
	hb.add_child(menu._button("НАЗАД", back, 240.0))

	var right := _half(c, false)
	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 10)
	right.add_child(rv)
	rv.add_child(menu._label("КАРТА", 22, SAND))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 8)
	grid.add_theme_constant_override("v_separation", 8)
	rv.add_child(grid)
	var grp := ButtonGroup.new()
	for i in Level.MAPS.size():
		var info := Level.map_info(i)
		var b := Button.new()
		b.toggle_mode = true
		b.button_group = grp
		b.text = "%s\n%s" % [info.name, info.sub]
		b.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size = Vector2(0, 110)
		b.add_theme_font_size_override("font_size", 16)
		for k in ["font_pressed_color", "font_hover_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(k, Color(0.1, 0.09, 0.06))
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		b.button_pressed = i == host_map
		b.pressed.connect(func():
			host_map = i
			_mark_maps())
		grid.add_child(b)
		_map_btns.append(b)
	_mark_maps()
	var note: Label = menu._label("Карта загрузится при старте.", 15, Color(1, 1, 1, 0.55))
	rv.add_child(note)


## Экранная клавиатура Android закрывает нижнюю часть экрана — на время ввода поднять правую панель.
func _kbd_shift(on: bool) -> void:
	var panel: Control = _ip_edit.get_parent().get_parent()
	if on:
		await get_tree().create_timer(0.35).timeout  # высота клавиатуры известна не сразу
		if not is_inside_tree() or not is_instance_valid(panel) or not is_instance_valid(_ip_edit):
			return  # лобби закрыли, пока ждали
	var sh := -clampf(float(DisplayServer.virtual_keyboard_get_height()) * 0.5, 0.0, 200.0) if on and _ip_edit.has_focus() else 0.0
	panel.offset_top = 30.0 + sh
	panel.offset_bottom = -30.0 + sh


func _mark_maps() -> void:
	for i in _map_btns.size():
		(_map_btns[i] as Button).modulate = Color.WHITE if i == host_map else Color(0.75, 0.75, 0.75)


func _build_join() -> void:
	var c: Control = menu._panel("lobby_join", 0.5)
	var left := _half(c, true)
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 10)
	left.add_child(v)
	v.add_child(menu._label("НАЙДЕННЫЕ ИГРЫ", 28, SAND))
	var sc := ScrollContainer.new()
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	v.add_child(sc)
	_games_box = VBoxContainer.new()
	_games_box.add_theme_constant_override("separation", 8)
	_games_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.add_child(_games_box)
	var hint: Label = menu._label("Если игра не видна — введите адрес с экрана хоста справа.", 16, Color(1, 1, 1, 0.6))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(hint)

	var right := _half(c, false)
	var rv := VBoxContainer.new()
	rv.add_theme_constant_override("separation", 12)
	right.add_child(rv)
	rv.add_child(menu._label("ПОДКЛЮЧИТЬСЯ", 28, SAND))
	var ed := []
	rv.add_child(_name_row(ed))
	_name_join = ed[0]
	rv.add_child(menu._label("Адрес хоста:", 22))
	_ip_edit = LineEdit.new()
	_ip_edit.placeholder_text = "192.168.43.1"
	_ip_edit.text = str(Settings.data.get("last_ip", ""))
	_ip_edit.max_length = 15
	_ip_edit.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_NUMBER_DECIMAL
	_ip_edit.custom_minimum_size = Vector2(0, 60)
	_ip_edit.add_theme_font_size_override("font_size", 30)
	_ip_edit.text_changed.connect(func(t: String):
		var clean := ""
		for ch in t:
			if ch == "," or ch == " ":
				clean += "."
			elif ch == "." or ch.is_valid_int():
				clean += ch
		if clean != t:
			_ip_edit.text = clean
			_ip_edit.caret_column = clean.length())
	_ip_edit.text_submitted.connect(func(_t): _ip_edit.release_focus())
	_ip_edit.focus_entered.connect(func(): _kbd_shift(true))
	_ip_edit.focus_exited.connect(func(): _kbd_shift(false))
	rv.add_child(_ip_edit)
	rv.add_child(menu._button("ПОДКЛЮЧИТЬСЯ", _connect_manual, 300.0))
	_join_status = menu._label("", 20, Color(1, 0.8, 0.5))
	_join_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_join_status.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rv.add_child(_join_status)
	rv.add_child(menu._button("НАЗАД", back, 300.0))


func _build_wait() -> void:
	var v := _center_box("lobby_wait", 620)
	v.add_child(_title("ЖДЁМ, КОГДА ХОСТ НАЧНЁТ"))
	_wait_title = menu._label("", 20, Color(1, 1, 1, 0.65))
	_wait_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(_wait_title)
	_hdr_wait = menu._label("ИГРОКИ", 20, SAND)
	v.add_child(_hdr_wait)
	_players_wait = menu._label("", 24)
	v.add_child(_players_wait)
	v.add_child(menu._button("ВЫЙТИ", back))


func _build_msg() -> void:
	var v := _center_box("lobby_msg", 620)
	v.add_child(_title("СЕТЕВАЯ ИГРА"))
	_msg_label = menu._label("", 22)
	_msg_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_msg_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	v.add_child(_msg_label)
	v.add_child(menu._button("ОК", func(): menu.show_panel("main")))


# ------------------------------------------------------------------ действия
func open_home() -> void:
	menu.show_panel("lobby_home")


func open_host() -> void:
	_save_name(_name_host)
	var err: int = Net.host(PORT)
	if err != OK:
		show_message("Не удалось создать игру (код %d). Возможно, порт занят." % err)
		return
	disc.start_beacon(func() -> Dictionary:
		return {"name": Net.my_name, "map": host_map, "count": Net.players.size(), "port": PORT})
	_update_addr()
	_refresh_players()
	menu.show_panel("lobby_host")


func open_join() -> void:
	_connecting = false
	_join_status.text = ""
	_games_sig = "?"
	var err := disc.start_listen()
	if err != OK:
		_join_status.text = "Автопоиск недоступен, введите адрес вручную."
	menu.show_panel("lobby_join")


func back() -> void:
	match menu.current:
		"lobby_host", "lobby_wait", "lobby_join":
			_connecting = false
			disc.stop()
			Net.leave()
			menu.show_panel("lobby_home")
		_:
			menu.show_panel("main")


func _start_pressed() -> void:
	Net.start_match(host_map)


func _connect_manual() -> void:
	_joined_map = ""
	var ip := _ip_edit.text.strip_edges()
	if not ip.is_valid_ip_address():
		_join_status.text = "Введите адрес вида 192.168.43.1"
		return
	_join(ip, PORT)


func _join(ip: String, port: int) -> void:
	if _connecting:
		return
	_save_name(_name_join)
	if not _test:
		Settings.data["last_ip"] = ip
		Settings.save()
	var err: int = Net.join(ip, port)
	if err != OK:
		_join_status.text = "Не удалось начать подключение (код %d)." % err
		return
	_connecting = true
	_conn_t = 0.0
	_join_status.text = "Подключение к %s…" % ip
	_join_status.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))


func _on_joined() -> void:
	_connecting = false
	disc.stop_listen()
	_wait_title.text = ("Карта: " + _joined_map) if _joined_map != "" else ""
	_refresh_players()
	menu.show_panel("lobby_wait")


func _on_join_failed(reason: String) -> void:
	_connecting = false
	_join_status.text = "Не удалось подключиться: %s." % reason
	_join_status.add_theme_color_override("font_color", Color(1, 0.6, 0.45))
	if menu.current != "lobby_join":
		open_join()
		_join_status.text = "Не удалось подключиться: %s." % reason


func _on_disconnected(reason: String) -> void:
	_connecting = false
	disc.stop()
	var text := "Связь потеряна: %s." % reason
	if Game.playing and Game.main != null:
		# посреди боя: ядро Net само закрывает миссию (Main.restart), меню покажет это сообщение.
		# Подстраховка на таймере дерева (этот узел уйдёт вместе со сценой): если бой идёт — закрыть самим.
		Engine.set_meta("lobby_notice", text)
		var main: Node = Game.main
		get_tree().create_timer(0.5, true, false, true).timeout.connect(func():
			if is_instance_valid(main) and Game.playing:
				main.restart(false))
	else:
		show_message(text)


func show_message(text: String) -> void:
	_msg_label.text = text
	menu.show_panel("lobby_msg")


func _refresh_players() -> void:
	var ids := Net.players.keys()
	ids.sort()
	var lines := PackedStringArray()
	var n := 1
	for id in ids:
		var s := "%d. %s" % [n, str(Net.players[id].get("name", "?"))]
		if int(id) == 1:
			s += "  (хост)"
		lines.append(s)
		n += 1
	if lines.is_empty():
		lines.append("…")
	var t := "\n".join(lines)
	_players_host.text = t
	var hdr := "ИГРОКИ (%d/%d)" % [Net.players.size(), 4]
	_hdr_host.text = hdr
	_hdr_wait.text = hdr
	_players_wait.text = t


func _update_addr() -> void:
	var a := NetDiscovery.my_addresses()
	if a.is_empty():
		_addr_label.text = "Адрес не найден"
		_addr_label.add_theme_font_size_override("font_size", 30)
	else:
		_addr_label.text = "Адрес: " + ", ".join(a)
		_addr_label.add_theme_font_size_override("font_size", 40 if a.size() == 1 else 30)


func _process(delta: float) -> void:
	match menu.current:
		"lobby_join":
			if _connecting:
				_conn_t += delta
				if _conn_t > 10.0:
					_connecting = false
					Net.leave()
					_join_status.text = "Нет ответа от хоста. Проверьте адрес и что оба телефона в одной сети."
					_join_status.add_theme_color_override("font_color", Color(1, 0.6, 0.45))
			_refresh_games()
		"lobby_host":
			_addr_t += delta
			if _addr_t > 2.0:
				_addr_t = 0.0
				_update_addr()


func _refresh_games() -> void:
	var sig := ""
	for k in disc.games:
		var g: Dictionary = disc.games[k]
		sig += "%s|%s|%d|%d|%d|%s;" % [g.ip, g.name, g.map, g.count, g.port, g.ver_ok]
	if sig == _games_sig:
		return
	_games_sig = sig
	for ch in _games_box.get_children():
		ch.queue_free()
	if disc.games.is_empty():
		var l: Label = menu._label("Поиск игр…", 22, Color(1, 1, 1, 0.55))
		_games_box.add_child(l)
		return
	for k in disc.games:
		var g: Dictionary = disc.games[k]
		var b := Button.new()
		var mname: String = Level.map_info(int(g.map)).name
		b.text = "%s  -  %s\n%s, игроков: %d" % [g.name, g.ip, mname, int(g.count)]
		if not g.ver_ok:
			b.text += "  (другая версия игры)"
			b.disabled = true
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.custom_minimum_size = Vector2(0, 80)
		b.add_theme_font_size_override("font_size", 22)
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var ip: String = g.ip
		var port: int = g.port
		b.pressed.connect(func():
			_ip_edit.text = ip
			_joined_map = mname
			_join(ip, port))
		_games_box.add_child(b)


# ------------------------------------------------------------------ автотест: -- --lobbytest
# Без роли: хост; он сам запускает второй процесс (клиент, --lobbytest=client), и они проходят лобби по-настоящему
# (маяк по loopback, подключение к 127.0.0.1, списки игроков, нажатия кнопок, старт матча).
# Итог печатает «судья» (LobbyJudge) — он переживает перезагрузку сцены при старте матча: `LOBBYTEST: PASS` / `LOBBYTEST: FAIL причина`.
const RESULT_FILE := "user://lobbytest_client.txt"


class LobbyJudge extends Node:
	var role := ""
	var file := ""
	var _t := 0.0
	var _fail := ""

	func fail(why: String) -> void:
		if _fail == "":
			_fail = why

	func _process(delta: float) -> void:
		_t += delta
		var done := FileAccess.file_exists(file) and FileAccess.get_file_as_string(file).strip_edges() != ""
		if role == "client":
			# клиент: записать итог и выйти через 4 с после старта матча
			if done and _t > 1.0:
				print("LOBBYTEST client: ", FileAccess.get_file_as_string(file).strip_edges())
				get_tree().quit()
			elif _t > 90.0:
				print("LOBBYTEST client: FAIL таймаут")
				get_tree().quit()
			return
		if done:
			var r := FileAccess.get_file_as_string(file).strip_edges()
			print("LOBBYTEST client: ", r)
			if _fail == "" and r.begins_with("PASS"):
				print("LOBBYTEST: PASS")
			else:
				print("LOBBYTEST: FAIL ", _fail if _fail != "" else r)
			get_tree().quit()
		elif _t > 100.0:
			print("LOBBYTEST: FAIL таймаут (клиент не доложил)")
			get_tree().quit()


func _shot(n: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("user://lobby_%s.png" % n)


func _wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout


func _until(cond: Callable, limit: float) -> bool:
	var t := 0.0
	while not cond.call() and t < limit:
		await _wait(0.2)
		t += 0.2
	return cond.call()


func _run_test() -> void:
	var role := _arg("--lobbytest")
	if role != "client":
		role = "host"
	var judge := LobbyJudge.new()
	judge.role = role
	judge.file = ProjectSettings.globalize_path(RESULT_FILE)
	if role == "host" and FileAccess.file_exists(judge.file):
		DirAccess.remove_absolute(judge.file)  # старый итог удалить ДО создания судьи, иначе он засчитает его
	get_tree().root.add_child(judge)
	while menu.current != "main":
		await get_tree().process_frame
	await _wait(0.5)
	if role == "host":
		await _test_host(judge)
	else:
		await _test_client(judge)


func _test_host(judge: LobbyJudge) -> void:
	# проверка разбора маяка: чужая версия помечается, своя нет
	var nd := NetDiscovery.new()
	nd._parse("GRANIT|0.0.bad|x1|А|0|1|24680", "10.0.0.5")
	nd._parse("GRANIT|%s|x2|Б|1|2|24680" % NetDiscovery.game_version(), "10.0.0.6")
	nd._parse("мусор", "10.0.0.7")
	if nd.games.size() != 2 or nd.games["x1"].ver_ok or not nd.games["x2"].ver_ok:
		judge.fail("разбор маяка/версии")
	nd.free()
	var addrs := NetDiscovery.my_addresses()
	for a in addrs:
		if a.begins_with("127.") or ":" in a:
			judge.fail("my_addresses вернул " + a)
	print("LOBBYTEST host: адреса ", addrs, " цели маяка ", NetDiscovery.beacon_targets())
	Settings.data.map = 0
	host_map = 0
	_name_host.text = "Хост"
	Net.my_name = "Хост"
	open_home()
	await _wait(0.4)
	await _shot("home")
	open_host()
	await _wait(0.4)
	await _shot("host_0")
	if menu.current != "lobby_host":
		judge.fail("экран хоста не открылся")
	# запуск клиента
	var args := PackedStringArray(["--path", ProjectSettings.globalize_path("res://"), "--rendering-method", "gl_compatibility",
		"--resolution", "802x360", "--", "--lobbytest=client", "--touch"])
	if DisplayServer.get_name() == "headless":
		args.insert(0, "--headless")
	var pid := OS.create_process(OS.get_executable_path(), args)
	print("LOBBYTEST host: клиент pid=", pid)
	if pid <= 0:
		judge.fail("не удалось запустить клиента")
		FileAccess.open(judge.file, FileAccess.WRITE).store_string("FAIL нет клиента")
		return
	if not await _until(func(): return Net.players.size() >= 2, 80.0):
		judge.fail("клиент не подключился")
		FileAccess.open(judge.file, FileAccess.WRITE).store_string("FAIL")
		return
	await _wait(0.6)
	await _shot("host_1")
	var names := []
	for id in Net.players:
		names.append(str(Net.players[id].name))
	print("LOBBYTEST host: игроки ", names, " список: ", _players_host.text.replace("\n", " / "))
	if not (names.has("Хост") and names.has("Друг")) or _players_host.text.find("Друг") < 0:
		judge.fail("список игроков хоста")
	await _wait(2.0)
	_start_btn.pressed.emit()  # дальше сцена перезагружается, итог печатает судья


func _test_client(judge: LobbyJudge) -> void:
	var problems := PackedStringArray()
	_name_join.text = "Друг"
	Net.my_name = "Друг"
	open_home()
	await _wait(0.3)
	open_join()
	await _wait(0.5)
	await _shot("join_0")
	if not await _until(func(): return not disc.games.is_empty(), 60.0):
		_report(judge, "FAIL маяк не найден")
		return
	await _wait(1.2)  # дать списку перерисоваться
	await _shot("join_1")
	var g: Dictionary = disc.games.values()[0]
	print("LOBBYTEST client: найдена игра ", g)
	if str(g.name) != "Хост" or int(g.map) != 0 or int(g.count) != 1 or not g.ver_ok:
		problems.append("данные маяка")
	var btn: Button = null
	for ch in _games_box.get_children():
		if ch is Button:
			btn = ch
	if btn == null:
		_report(judge, "FAIL нет кнопки найденной игры")
		return
	var match_flag := {"s": false}
	Net.match_started.connect(func(_m):
		# сцена вот-вот перезагрузится — итог пишем сразу
		match_flag.s = true
		_report(judge, "PASS" if problems.is_empty() else "FAIL " + ", ".join(problems)))
	btn.pressed.emit()
	if not await _until(func(): return menu.current == "lobby_wait", 15.0):
		_report(judge, "FAIL не дошли до ожидания, статус: " + _join_status.text)
		return
	await _wait(0.5)
	await _shot("wait")
	print("LOBBYTEST client: ожидание, список: ", _players_wait.text.replace("\n", " / "), " ", _wait_title.text)
	if _players_wait.text.find("Хост") < 0 or _players_wait.text.find("Друг") < 0:
		problems.append("список игроков клиента")
	if _wait_title.text.find("Карта") < 0:
		problems.append("нет названия карты")
	if not await _until(func(): return match_flag.s, 60.0):
		_report(judge, "FAIL матч не начался")


func _report(judge: LobbyJudge, text: String) -> void:
	var f := FileAccess.open(judge.file, FileAccess.WRITE)
	if f:
		f.store_string(text)
		f.close()
