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
		Net.my_name = t.strip_edges() if t.strip_edges() != "" else "Игрок")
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
	var left := PanelContainer.new()
	left.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	left.offset_left = 50
	left.offset_right = 840
	left.offset_top = 40
	left.offset_bottom = -40
	c.add_child(left)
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
	var hint: Label = menu._label("Включите точку доступа на этом телефоне, друг подключается к ней по Wi-Fi.", 16, Color(1, 1, 1, 0.65))
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	v.add_child(hint)
	v.add_child(menu._label("ИГРОКИ", 20, SAND))
	_players_host = menu._label("", 22)
	_players_host.size_flags_vertical = Control.SIZE_EXPAND_FILL
	v.add_child(_players_host)
	var hb := HBoxContainer.new()
	hb.add_theme_constant_override("separation", 12)
	v.add_child(hb)
	hb.add_child(menu._button("НАЧАТЬ", _start_pressed, 340.0))
	hb.add_child(menu._button("НАЗАД", back, 240.0))

	var right := PanelContainer.new()
	right.set_anchors_preset(Control.PRESET_RIGHT_WIDE)
	right.offset_left = -700
	right.offset_right = -50
	right.offset_top = 40
	right.offset_bottom = -40
	c.add_child(right)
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


func _mark_maps() -> void:
	for i in _map_btns.size():
		(_map_btns[i] as Button).modulate = Color.WHITE if i == host_map else Color(0.75, 0.75, 0.75)


func _build_join() -> void:
	var c: Control = menu._panel("lobby_join", 0.5)
	var left := PanelContainer.new()
	left.set_anchors_preset(Control.PRESET_LEFT_WIDE)
	left.offset_left = 50
	left.offset_right = 840
	left.offset_top = 40
	left.offset_bottom = -40
	c.add_child(left)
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

	var right := PanelContainer.new()
	right.set_anchors_preset(Control.PRESET_RIGHT_WIDE)
	right.offset_left = -700
	right.offset_right = -50
	right.offset_top = 40
	right.offset_bottom = -40
	c.add_child(right)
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
	v.add_child(menu._label("ИГРОКИ", 20, SAND))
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
		Engine.set_meta("lobby_notice", text)
		Game.main.restart(false)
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
		sig += "%s|%s|%d|%d;" % [g.ip, g.name, g.map, g.count]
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
			_join(ip, port))
		_games_box.add_child(b)


# ------------------------------------------------------------------ автотест: -- --lobbytest=host|client
func _shot(n: String) -> void:
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("user://lobby_%s.png" % n)


func _wait(sec: float) -> void:
	await get_tree().create_timer(sec, true, false, true).timeout


func _run_test() -> void:
	var role := _arg("--lobbytest")
	while menu.current != "main":
		await get_tree().process_frame
	await _wait(1.0)
	var ok := false
	if role == "host":
		Settings.data.map = 0
		host_map = 0
		_name_host.text = "Хост"
		Net.my_name = "Хост"
		open_home()
		await _wait(0.5)
		await _shot("home")
		open_host()
		await _wait(0.5)
		await _shot("host_0")
		var t := 0.0
		while Net.players.size() < 2 and t < 60.0:
			await _wait(0.5)
			t += 0.5
		await _shot("host_1")
		var two := Net.players.size() >= 2
		await _wait(3.0)
		Net.start_match(0)
		await _wait(3.0)
		var started: bool = Game.playing
		Game.main.toggle_pause()
		await _wait(1.0)
		var world_runs := not get_tree().paused
		print("LOBBYTEST host: pause tree.paused=", get_tree().paused, " panel=", menu.current)
		await _shot("host_pause")
		Game.main.toggle_pause()
		ok = two and started and world_runs
		print("LOBBYTEST host players=", Net.players.size(), " playing=", started, " world_runs=", world_runs)
		await _wait(4.0)
	else:
		_name_join.text = "Друг"
		Net.my_name = "Друг"
		open_home()
		await _wait(0.3)
		open_join()
		await _wait(0.5)
		await _shot("join_0")
		var t := 0.0
		while disc.games.is_empty() and t < 60.0:
			await _wait(0.5)
			t += 0.5
		await _wait(1.0)
		await _shot("join_1")
		var found := not disc.games.is_empty()
		print("LOBBYTEST client found=", disc.games.values())
		if found:
			var g: Dictionary = disc.games.values()[0]
			_join(g.ip, g.port)
		var flag := {"s": false}
		Net.match_started.connect(func(_m): flag.s = true)
		t = 0.0
		while menu.current != "lobby_wait" and not flag.s and t < 15.0:
			await _wait(0.2)
			t += 0.2
		await _wait(0.3)
		await _shot("wait")
		t = 0.0
		while not flag.s and t < 60.0:
			await _wait(0.5)
			t += 0.5
		ok = found and flag.s
		await _shot("client_match")
	print("LOBBYTEST ", role, " ", "PASS" if ok else "FAIL")
	get_tree().quit()
