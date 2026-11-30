extends Node
## ЗАГЛУШКА сетевого ядра (автозагрузка Net): только API для лобби. При слиянии заменяется настоящим net.gd.
## ENet host/join реальные; start_match эмитит сигнал и запускает миссию как одиночную.

signal peers_changed
signal joined
signal join_failed(reason: String)
signal disconnected(reason: String)
signal match_started(map_id: int)

const DEFAULT_PORT := 24680

var online := false
var players := {}  # peer_id -> {name: String}
var my_name := "Игрок"
var _hosting := false


func _ready() -> void:
	multiplayer.peer_disconnected.connect(_on_peer_gone)
	multiplayer.connected_to_server.connect(_on_connected)
	multiplayer.connection_failed.connect(_on_conn_failed)
	multiplayer.server_disconnected.connect(_on_server_gone)


func is_host() -> bool:
	return online and _hosting


func host(port := DEFAULT_PORT) -> Error:
	leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_server(port, 3)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	online = true
	_hosting = true
	players = {1: {"name": my_name}}
	peers_changed.emit()
	return OK


func join(ip: String, port := DEFAULT_PORT) -> Error:
	leave()
	var peer := ENetMultiplayerPeer.new()
	var err := peer.create_client(ip, port)
	if err != OK:
		return err
	multiplayer.multiplayer_peer = peer
	online = true
	_hosting = false
	players = {}
	return OK


func leave() -> void:
	if multiplayer.multiplayer_peer != null:
		multiplayer.multiplayer_peer.close()
		multiplayer.multiplayer_peer = null
	online = false
	_hosting = false
	players = {}


func start_match(map_id: int) -> void:
	if is_host():
		_rpc_start.rpc(map_id)
	_do_start(map_id)


func _do_start(map_id: int) -> void:
	Settings.data.map = map_id
	Settings.save()
	match_started.emit(map_id)
	var m := Game.main
	if m == null:
		return
	if (m.menu as Menu).loaded_map != map_id:
		m.restart(true)
	else:
		m.start_mission()


func _on_connected() -> void:
	_rpc_hello.rpc_id(1, my_name)
	joined.emit()


func _on_conn_failed() -> void:
	leave()
	join_failed.emit("нет ответа от хоста")


func _on_server_gone() -> void:
	leave()
	disconnected.emit("хост закрыл игру или пропала связь")


func _on_peer_gone(id: int) -> void:
	if is_host() and players.erase(id):
		_rpc_players.rpc(players)
		peers_changed.emit()


@rpc("any_peer", "reliable")
func _rpc_hello(pname: String) -> void:
	if not is_host():
		return
	players[multiplayer.get_remote_sender_id()] = {"name": pname.substr(0, 16)}
	_rpc_players.rpc(players)
	peers_changed.emit()


@rpc("authority", "reliable")
func _rpc_players(p: Dictionary) -> void:
	players = p
	peers_changed.emit()


@rpc("authority", "reliable")
func _rpc_start(map_id: int) -> void:
	_do_start(map_id)
