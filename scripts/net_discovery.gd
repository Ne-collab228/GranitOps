class_name NetDiscovery
extends Node
## Поиск игр в локальной сети: хост шлёт UDP-маяк раз в секунду (broadcast), клиент слушает порт и ведёт список.
## Маяк: "GRANIT|версия|id|имя|карта|игроков|порт".

const PORT := 24681
const MAGIC := "GRANIT"
const TTL := 4.0
const BEACON_EVERY := 1.0

## Найденные игры: id -> {ip, name, map, count, port, ver_ok, t}
var games := {}
var _rx: PacketPeerUDP
var _tx: PacketPeerUDP
var _info: Callable
var _beat := 0.0
var _id := str(randi() % 1000000)


## Версия игры из настроек проекта (та же, что проверяет Net при входе).
static func game_version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", "?"))


## Частные IPv4-адреса этого устройства (192.168.x.x, 10.x.x.x, 172.16-31.x.x) — показывать хосту.
static func my_addresses() -> PackedStringArray:
	var out := PackedStringArray()
	for ip in IP.get_local_addresses():
		if _is_private(str(ip)) and not out.has(str(ip)):
			out.append(str(ip))
	if out.is_empty():  # нестандартная подсеть — показать любые обычные IPv4, кроме loopback и link-local
		for ip in IP.get_local_addresses():
			var t := str(ip)
			if t.count(".") == 3 and not t.begins_with("127.") and not t.begins_with("169.254.") and not t.begins_with("0.") and not out.has(t):
				out.append(t)
	return out


static func _is_private(ip: String) -> bool:
	var p := ip.split(".")
	if p.size() != 4:
		return false
	for s in p:
		if not s.is_valid_int():
			return false
	var a := int(p[0])
	var b := int(p[1])
	return a == 10 or (a == 192 and b == 168) or (a == 172 and b >= 16 and b <= 31)


## Адреса, куда слать маяк: общий broadcast, /24-broadcast каждой частной подсети, loopback (тест на одном ПК).
static func beacon_targets() -> PackedStringArray:
	var out := PackedStringArray(["255.255.255.255", "127.0.0.1"])
	for ip in my_addresses():
		var p := ip.split(".")
		var bc := "%s.%s.%s.255" % [p[0], p[1], p[2]]
		if not out.has(bc):
			out.append(bc)
	return out


## Хост: info() возвращает {name, map, count, port}.
func start_beacon(info: Callable) -> void:
	stop_beacon()
	_info = info
	_tx = PacketPeerUDP.new()
	_tx.set_broadcast_enabled(true)  # без этого отправка на 255.255.255.255 / x.x.x.255 запрещена
	_beat = BEACON_EVERY  # первый маяк сразу


func stop_beacon() -> void:
	if _tx:
		_tx.close()
		_tx = null


## Клиент: слушать порт маяков.
func start_listen() -> Error:
	stop_listen()
	_rx = PacketPeerUDP.new()
	var err := _rx.bind(PORT)
	if err != OK:
		_rx = null
	return err


func stop_listen() -> void:
	if _rx:
		_rx.close()
		_rx = null
	games.clear()


func stop() -> void:
	stop_beacon()
	stop_listen()


func _process(delta: float) -> void:
	if _tx:
		_beat += delta
		if _beat >= BEACON_EVERY:
			_beat = 0.0
			_send()
	if _rx:
		while _rx.get_available_packet_count() > 0:
			var pkt := _rx.get_packet()  # IP относится к последнему прочитанному пакету — читать после get_packet()
			var ip := _rx.get_packet_ip()
			_parse(pkt.get_string_from_utf8(), ip)
		var now := Time.get_ticks_msec() / 1000.0
		for k in games.keys():
			if now - float(games[k].t) > TTL:
				games.erase(k)


func _send() -> void:
	var d: Dictionary = _info.call()
	var pname := str(d.get("name", "Игрок")).replace("|", " ")
	var msg := "%s|%s|%s|%s|%d|%d|%d" % [MAGIC, game_version(), _id, pname, int(d.get("map", 0)), int(d.get("count", 1)), int(d.get("port", 24680))]
	var bytes := msg.to_utf8_buffer()
	for t in beacon_targets():
		_tx.set_dest_address(t, PORT)
		_tx.put_packet(bytes)


func _parse(s: String, ip: String) -> void:
	var f := s.split("|")
	if f.size() < 7 or f[0] != MAGIC or ip == "":
		return
	var key := f[2]
	var now := Time.get_ticks_msec() / 1000.0
	if games.has(key) and ip.begins_with("127.") and not str(games[key].ip).begins_with("127."):
		games[key].t = now  # тот же хост уже виден по настоящему адресу
		return
	games[key] = {"ip": ip, "name": f[3], "map": int(f[4]), "count": int(f[5]), "port": int(f[6]),
		"ver_ok": f[1] == game_version(), "t": now}
