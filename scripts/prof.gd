class_name Prof
## Лёгкий профайлер скриптов: время крупных блоков (мкс) копится за окно замера.
##
## Работает всегда (пара вызовов Time.get_ticks_usec на блок — копейки), чтобы журнал с телефона показывал
## виновника: Blackbox раз в 10 с пишет строку «скр: ии=.. поза=.. …» (среднее мс на кадр) и пики (мс за один вызов).
## С флагом `-- --prof` то же печатается в консоль раз в 2 с.
## Блоки «путь», «взгляд» и «движ» вложены в «ии» (это его части), остальные не пересекаются.
## «Этапы» (сф/серв/сп/проч) делят весь кадр по очередям движка; блоки скриптов лежат внутри них.

const AI := 0       # Enemy._physics_process целиком (восприятие, решения, движение, move_and_slide)
const POSE := 1     # Enemy._process: анимация скелета
const CROWD := 2    # FarCrowd._process
const HUD := 3      # Hud._process + отрисовка HUD (draw_hud)
const TOUCH := 4    # сенсорные кнопки (_draw)
const VEH := 5      # Vehicle._physics_process (все машины)
const BAL := 6      # Ballistics._physics_process
const FX := 7       # Fx._process
const PLY := 8      # Player._process (+ оружие)
const MAP := 9      # _process карты (вода, флаги и т. п.) и миссии
const BB := 10      # чёрный ящик / журнал
const MINI := 11    # мини-карта (_draw)
const NAV := 12     # (в ИИ) запросы пути к серверу навигации
const SEE := 13     # (в ИИ) восприятие: лучи зрения
const MOVE := 14    # (в ИИ) move_and_slide
# Этапы кадра (метки Prof.Mark — первый и последний узел в очередях _physics_process/_process):
const ST_SPH := 15  # «сф»: все скрипты _physics_process (ИИ, машины, пули, игрок…)
const ST_SRV := 16  # «серв»: шаг физического движка (Jolt) + синхронизация навигации — между скриптами физики и _process
const ST_SPR := 17  # «сп»: все _process (скелеты ботов, HUD, толпа, fx…) и внутренняя обработка узлов
const ST_ETC := 18  # «проч»: отложенные вызовы и перерисовка интерфейса (_draw), трансформы/скелеты, отрисовка (ЦП), ожидание кадра
const NAMES := ["ии", "поза", "толпа", "hud", "кноп", "маш", "пули", "fx", "игрок", "карта", "журн", "мини", "путь", "взгляд", "движ",
	"сф", "серв", "сп", "проч"]

static var verbose := "--prof" in OS.get_cmdline_user_args()
static var _sum := PackedInt64Array()
static var _max := PackedInt64Array()
static var _frames := 0
static var _pframes0 := 0
# Performance TIME_PROCESS / TIME_PHYSICS_PROCESS — это МАКСИМУМ за последнюю секунду (движок обновляет раз в 1 с),
# а не среднее; поэтому отдельно меряем настоящую длительность кадра (между вызовами frame()).
static var _last_us := 0
static var _dt_sum := 0
static var _dt_max := 0
static var _proc_sum := 0.0
static var _proc_max := 0.0
static var _phys_sum := 0.0
static var _phys_max := 0.0


static func _init_arrays() -> void:
	_sum.resize(NAMES.size())
	_max.resize(NAMES.size())
	_sum.fill(0)
	_max.fill(0)


## Добавить время блока i (мкс). Вызывать как Prof.add(Prof.AI, Time.get_ticks_usec() - t0).
static func add(i: int, us: int) -> void:
	if _sum.is_empty():
		_init_arrays()
	_sum[i] += us
	if us > _max[i]:
		_max[i] = us


## Кадр закончился (зовёт Blackbox._process).
static func frame() -> void:
	_frames += 1
	var now := Time.get_ticks_usec()
	if _last_us > 0:
		var dt := now - _last_us
		_dt_sum += dt
		_dt_max = maxi(_dt_max, dt)
	_last_us = now
	var pr := Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0
	var ph := Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0
	_proc_sum += pr
	_phys_sum += ph
	_proc_max = maxf(_proc_max, pr)
	_phys_max = maxf(_phys_max, ph)


## Итог окна замера одной строкой и сброс. Среднее — мс на отрисованный кадр; «пик» — самый долгий одиночный вызов блока.
static func report(reset := true) -> String:
	if _sum.is_empty():
		_init_arrays()
	var n := maxi(1, _frames)
	var phys := Engine.get_physics_frames() - _pframes0
	# «длит» — настоящая длительность кадра (среднее/худший); «проц»/«физ» — максимумы движка за секунду
	# (весь _process / шаг физики со скриптами), среднее и худшее за окно
	var s := "длит=%.1f/%.0f проц=%.1f/%.0f физ=%.1f/%.0f; скр мс/кадр:" % [_dt_sum / 1000.0 / n, _dt_max / 1000.0,
		_proc_sum / n, _proc_max, _phys_sum / n, _phys_max]
	var total := 0.0
	for i in ST_SPH:
		var ms := float(_sum[i]) / n / 1000.0
		if i < NAV:
			total += ms
		s += " %s=%.1f" % [NAMES[i], ms]
	s += " всего=%.1f физ/кадр=%.1f; этапы:" % [total, float(phys) / n]
	for i in range(ST_SPH, NAMES.size()):
		s += " %s=%.1f" % [NAMES[i], float(_sum[i]) / n / 1000.0]
	if verbose:
		s += _subs_report(n)
	s += " пик:"
	for i in NAMES.size():
		if _max[i] >= 2000:
			s += " %s=%.0f" % [NAMES[i], _max[i] / 1000.0]
	if reset:
		_sum.fill(0)
		_max.fill(0)
		_frames = 0
		_dt_sum = 0
		_dt_max = 0
		_proc_sum = 0.0
		_proc_max = 0.0
		_phys_sum = 0.0
		_phys_max = 0.0
		_pframes0 = Engine.get_physics_frames()
	return s


# ------------------------------------------------------------------ отладочные блоки (только с --prof)
## Временные замеры по имени: Prof.sub("hud.list", Time.get_ticks_usec() - t0). Печатаются с --prof в конце строки.
static var _subs := {}


static func sub(key: String, us: int) -> void:
	_subs[key] = int(_subs.get(key, 0)) + us


static func _subs_report(n: int) -> String:
	if _subs.is_empty():
		return ""
	var s := " доп:"
	for k in _subs:
		s += " %s=%.2f" % [k, float(_subs[k]) / n / 1000.0]
	_subs.clear()
	return s


# ------------------------------------------------------------------ этапы кадра
static var _t_phys_start := 0
static var _t_phys_end := 0
static var _t_proc_start := 0
static var _t_proc_end := 0
static var _etc_open := false


static func _mark_phys(last: bool) -> void:
	var now := Time.get_ticks_usec()
	if last:
		add(ST_SPH, now - _t_phys_start)
		_t_phys_end = now
		return
	if _etc_open:
		add(ST_ETC, now - _t_proc_end)
		_etc_open = false
	elif _t_phys_end > 0:
		# второй шаг физики в том же кадре
		add(ST_SRV, now - _t_phys_end)
	_t_phys_start = now


static func _mark_proc(last: bool) -> void:
	var now := Time.get_ticks_usec()
	if last:
		add(ST_SPR, now - _t_proc_start)
		_t_proc_end = now
		_etc_open = true
		return
	if _t_phys_end > 0:
		add(ST_SRV, now - _t_phys_end)
		_t_phys_end = 0
	elif _etc_open:
		add(ST_ETC, now - _t_proc_end)
	_etc_open = false
	_t_proc_start = now


## Метка этапа: first — самый первый узел в очередях обработки, last — самый последний (Blackbox создаёт обе).
class Mark extends Node:
	var last := false

	func _init(is_last: bool) -> void:
		last = is_last
		process_mode = Node.PROCESS_MODE_ALWAYS
		process_priority = 2147483647 if is_last else -2147483647
		process_physics_priority = 2147483647 if is_last else -2147483647

	func _physics_process(_d: float) -> void:
		Prof._mark_phys(last)

	func _process(_d: float) -> void:
		Prof._mark_proc(last)
