class_name LightBake
extends RefCounted
## Запекание карт для рельефа (режимы `-- --bake` и `-- --bakelight`, вызывается из Main после Level.build):
##  - assets/maps/<карта>_light.png: R — тень от солнца (рельеф + постройки + камни + кроны деревьев), G — затенение неба (AO),
##    B — тень от одного рельефа (динамические тени рельеф не отбрасывают, поэтому вблизи нужна именно она). 2048x2048.
##  - assets/maps/<карта>_tint.png: макро-цвет рельефа для «Низкого» пресета, 1024x1024 RGBA
##    (rgb — множитель к обесцвеченной текстуре земли, делённый на 2; a — общий множитель для скалы, делённый на 1.6).
## Оба файла лежат в одной рамке: центр в начале координат, полуширина Level.map_half(). По краю рамки — нейтральные
## значения (за краем текстура растягивается, свет там «без теней», цвет — средний).
## PNG импортируются с VRAM-сжатием и мипмапами (файл .import пишется здесь же), в APK уходят как .ctex (≈4 МБ на карту).
## Если файлов нет (старая сборка), Level.gd работает со старым шейдером рельефа.

const LIGHT_RES := 2048
const AO_RES := 1024
const TINT_RES := 1024
const AO_RAYS := 5
const AO_DIST := 8.0
## Слой физики рельефа на время запекания: отдельно от построек, чтобы получить «тень одного рельефа».
const TERRAIN_BIT := 1 << 12
const BORDER := 2

const IMPORT_TEMPLATE := """[remap]

importer="texture"
type="CompressedTexture2D"

[params]

compress/mode=2
compress/high_quality=false
compress/lossy_quality=0.9
compress/hdr_compression=1
compress/normal_map=2
compress/channel_pack=0
mipmaps/generate=true
mipmaps/limit=-1
roughness/mode=0
roughness/src_normal=""
process/fix_alpha_border=false
process/premult_alpha=false
process/normal_map_invert_y=false
process/hdr_as_srgb=false
process/hdr_clamp_exposure=false
process/size_limit=0
detect_3d/compress_to=0
"""


static func light_path(key: String) -> String:
	return "res://assets/maps/%s_light.png" % key


static func tint_path(key: String) -> String:
	return "res://assets/maps/%s_tint.png" % key


static func run(lv: Level, only_tint := false) -> void:
	# физика должна увидеть тела, добавленные в build()
	await lv.get_tree().physics_frame
	await lv.get_tree().physics_frame
	var t0 := Time.get_ticks_msec()
	if not only_tint:
		_bake_light(lv)
		print("свет %s: %d мс" % [lv.map_key, Time.get_ticks_msec() - t0])
	t0 = Time.get_ticks_msec()
	_bake_tint(lv)
	print("макро-цвет %s: %d мс" % [lv.map_key, Time.get_ticks_msec() - t0])


static func _save(img: Image, path: String) -> void:
	var gp := ProjectSettings.globalize_path(path)
	var err := img.save_png(gp)
	var f := FileAccess.open(gp + ".import", FileAccess.WRITE)
	if f:
		f.store_string(IMPORT_TEMPLATE)
	print("  %s: %dx%d, сохранение=%d" % [path, img.get_width(), img.get_height(), err])


## Размытие 1-2-1 по строкам и столбцам.
static func _blur(a: PackedFloat32Array, T: int) -> void:
	var tmp := PackedFloat32Array()
	tmp.resize(T * T)
	for j in T:
		var row := j * T
		for i in T:
			var l := a[row + maxi(i - 1, 0)]
			var r := a[row + mini(i + 1, T - 1)]
			tmp[row + i] = 0.25 * l + 0.5 * a[row + i] + 0.25 * r
	for j in T:
		var up := maxi(j - 1, 0) * T
		var dn := mini(j + 1, T - 1) * T
		var row := j * T
		for i in T:
			a[row + i] = 0.25 * tmp[up + i] + 0.5 * tmp[row + i] + 0.25 * tmp[dn + i]


## Билинейная выборка сетки A x A в долях индекса (центры текселей — целые).
static func _bil(a: PackedFloat32Array, A: int, fx: float, fy: float) -> float:
	fx = clampf(fx, 0.0, A - 1.001)
	fy = clampf(fy, 0.0, A - 1.001)
	var ix := int(fx)
	var iy := int(fy)
	var tx := fx - ix
	var ty := fy - iy
	var k := iy * A + ix
	return lerpf(lerpf(a[k], a[k + 1], tx), lerpf(a[k + A], a[k + A + 1], tx), ty)


static func _bake_light(lv: Level) -> void:
	var T := LIGHT_RES
	var A := AO_RES
	var R := T / A
	var half := lv.map_half()
	var step := half * 2.0 / T
	var astep := half * 2.0 / A
	var W := T + 2
	var hs := PackedFloat32Array()
	hs.resize(W * W)
	var hmax := -INF
	for j in W:
		for i in W:
			var h := lv.ground((i - 0.5) * step - half, (j - 0.5) * step - half)
			hs[j * W + i] = h
			hmax = maxf(hmax, h)
	# рельеф — на отдельный слой физики (тень от одного рельефа)
	var tbody := lv.get_node_or_null("terrain") as StaticBody3D
	var tlayer := 0
	if tbody:
		tlayer = tbody.collision_layer
		tbody.collision_layer = TERRAIN_BIT
	var space := lv.get_world_3d().direct_space_state
	var q := PhysicsRayQueryParameters3D.new()
	q.collide_with_areas = false
	var full_mask: int = Game.L_WORLD | TERRAIN_BIT
	var L := lv.sun_dir.normalized()
	var t0 := Time.get_ticks_msec()

	# --- прямые лучи на солнце (полное разрешение): рельеф + постройки + камни + стволы
	var sunv := PackedFloat32Array()
	sunv.resize(T * T)
	sunv.fill(1.0)
	q.collision_mask = full_mask
	var rays := 0
	for j in T:
		for i in T:
			var k := (j + 1) * W + (i + 1)
			var dx := (hs[k + 1] - hs[k - 1]) / (2.0 * step)
			var dz := (hs[k + W] - hs[k - W]) / (2.0 * step)
			var nrm := Vector3(-dx, 1.0, -dz).normalized()
			if nrm.dot(L) <= 0.02:
				continue
			var p := Vector3((i + 0.5) * step - half, hs[k], (j + 0.5) * step - half) + nrm * 0.3
			var ln := minf(700.0, (hmax + 40.0 - p.y) / L.y)
			if ln < 1.0:
				continue
			q.from = p
			q.to = p + L * ln
			rays += 1
			if not space.intersect_ray(q).is_empty():
				sunv[j * T + i] = 0.0
		if j % 256 == 255:
			print("  солнце: %d/%d строк, %d мс" % [j + 1, T, Time.get_ticks_msec() - t0])

	# --- сетка A x A: тень одного рельефа и AO (полусфера коротких лучей)
	var terr := PackedFloat32Array()
	var ao := PackedFloat32Array()
	terr.resize(A * A)
	ao.resize(A * A)
	terr.fill(1.0)
	ao.fill(1.0)
	var dirs: Array[Vector3] = []
	for r in AO_RAYS:
		var cy := sqrt((r + 0.5) / AO_RAYS)
		var sy := sqrt(1.0 - cy * cy)
		var phi := r * 2.39996
		dirs.append(Vector3(cos(phi) * sy, cy, sin(phi) * sy))
	t0 = Time.get_ticks_msec()
	for aj in A:
		for ai in A:
			var fi := ai * R + R / 2
			var fj := aj * R + R / 2
			var k := (fj + 1) * W + (fi + 1)
			var dx := (hs[k + 1] - hs[k - 1]) / (2.0 * step)
			var dz := (hs[k + W] - hs[k - W]) / (2.0 * step)
			var nrm := Vector3(-dx, 1.0, -dz).normalized()
			var p0 := Vector3((fi + 0.5) * step - half, hs[k], (fj + 0.5) * step - half)
			if nrm.dot(L) > 0.02:
				var ln := minf(700.0, (hmax + 40.0 - p0.y) / L.y)
				if ln >= 1.0:
					q.collision_mask = TERRAIN_BIT
					q.from = p0 + nrm * 0.3
					q.to = q.from + L * ln
					if not space.intersect_ray(q).is_empty():
						terr[aj * A + ai] = 0.0
			var tg := nrm.cross(Vector3.RIGHT if absf(nrm.x) < 0.9 else Vector3.FORWARD).normalized()
			var bt := nrm.cross(tg)
			var rot := float((ai * 73856093) ^ (aj * 19349663)) * 0.001
			var cr := cos(rot)
			var sr := sin(rot)
			var occ := 0.0
			q.collision_mask = full_mask
			q.from = p0 + nrm * 0.15
			for d in dirs:
				var lx := d.x * cr - d.z * sr
				var lz := d.x * sr + d.z * cr
				q.to = q.from + (tg * lx + nrm * d.y + bt * lz) * AO_DIST
				var res := space.intersect_ray(q)
				if not res.is_empty():
					occ += 1.0 - q.from.distance_to(res.position as Vector3) / AO_DIST
			ao[aj * A + ai] = clampf(1.0 - occ / AO_RAYS * 1.2, 0.2, 1.0)
		if aj % 256 == 255:
			print("  AO: %d/%d строк, %d мс" % [aj + 1, A, Time.get_ticks_msec() - t0])
	if tbody:
		tbody.collision_layer = tlayer

	# --- кроны деревьев: ступенчатые «диски» тени вдоль луча солнца и затенение неба под кроной
	var tsh := PackedFloat32Array()
	var tao := PackedFloat32Array()
	tsh.resize(A * A)
	tao.resize(A * A)
	tsh.fill(1.0)
	tao.fill(1.0)
	var lxz := Vector2(L.x, L.z) / maxf(L.y, 0.05)
	for sp in lv.tree_spots:
		var pos: Vector3 = sp[0]
		var cy: float = sp[1]
		var rx: float = sp[2]
		var ry: float = sp[3]
		var op: float = sp[4]
		for hh: float in [cy - 0.65 * ry, cy, cy + 0.65 * ry]:
			var rad := rx * sqrt(maxf(1.0 - pow((hh - cy) / ry, 2.0), 0.05)) * 1.1
			var c: Vector2 = Vector2(pos.x, pos.z) - lxz * (float(hh) - pos.y)
			c = Vector2(pos.x, pos.z) - lxz * (float(hh) - lv.ground(c.x, c.y))
			_stamp(tsh, A, half, astep, c, rad, op)
		_stamp(tao, A, half, astep, Vector2(pos.x, pos.z), rx * 1.15, op * 0.5)

	# --- сборка: полное разрешение
	_blur(ao, A)
	_blur(ao, A)
	_blur(terr, A)
	var rr := PackedFloat32Array()
	var gg := PackedFloat32Array()
	var bb := PackedFloat32Array()
	rr.resize(T * T)
	gg.resize(T * T)
	bb.resize(T * T)
	var inv := 1.0 / R
	for j in T:
		var fy := (j + 0.5) * inv - 0.5
		for i in T:
			var fx := (i + 0.5) * inv - 0.5
			var ts := _bil(tsh, A, fx, fy)
			rr[j * T + i] = sunv[j * T + i] * ts
			gg[j * T + i] = _bil(ao, A, fx, fy) * _bil(tao, A, fx, fy)
			bb[j * T + i] = _bil(terr, A, fx, fy)
	_blur(rr, T)
	_blur(gg, T)
	var bytes := PackedByteArray()
	bytes.resize(T * T * 3)
	for j in T:
		for i in T:
			var k := j * T + i
			var edge := i < BORDER or j < BORDER or i >= T - BORDER or j >= T - BORDER
			bytes[k * 3] = 255 if edge else int(clampf(rr[k], 0.0, 1.0) * 255.0 + 0.5)
			bytes[k * 3 + 1] = 255 if edge else int(clampf(gg[k], 0.0, 1.0) * 255.0 + 0.5)
			bytes[k * 3 + 2] = 255 if edge else int(clampf(bb[k], 0.0, 1.0) * 255.0 + 0.5)
	var img := Image.create_from_data(T, T, false, Image.FORMAT_RGB8, bytes)
	_save(img, light_path(lv.map_key))
	print("  лучей на солнце: %d, деревьев: %d" % [rays, lv.tree_spots.size()])


## Умножает a на (1 - k * сглаженный диск) вокруг точки c радиусом rad.
static func _stamp(a: PackedFloat32Array, A: int, half: float, astep: float, c: Vector2, rad: float, k: float) -> void:
	var i0 := maxi(int(floor((c.x - rad + half) / astep)), 0)
	var i1 := mini(int(floor((c.x + rad + half) / astep)), A - 1)
	var j0 := maxi(int(floor((c.y - rad + half) / astep)), 0)
	var j1 := mini(int(floor((c.y + rad + half) / astep)), A - 1)
	var ir := 1.0 / rad
	for j in range(j0, j1 + 1):
		var dz := ((j + 0.5) * astep - half - c.y) * ir
		for i in range(i0, i1 + 1):
			var dx := ((i + 0.5) * astep - half - c.x) * ir
			var d2 := dx * dx + dz * dz
			if d2 < 1.0:
				a[j * A + i] *= 1.0 - k * smoothstep(1.0, 0.45, sqrt(d2))


# ------------------------------------------------------------------ макро-цвет для «Низкого» пресета
static func _avg_lin(path: String) -> Vector3:
	var img := Image.load_from_file(path)
	if img == null:
		return Vector3(0.5, 0.45, 0.4)
	img.convert(Image.FORMAT_RGB8)
	var s := Vector3.ZERO
	var w := img.get_width()
	var h := img.get_height()
	for yy in 32:
		for xx in 32:
			var c := img.get_pixel(xx * w / 32, yy * h / 32)
			s += Vector3(c.r, c.g, c.b)
	# мипы текстуры усредняются в sRGB — цвет вдали (низкое разрешение) это среднее, а не среднее линейных значений
	var m := s / 1024.0
	var lin := Color(m.x, m.y, m.z).srgb_to_linear()
	return Vector3(lin.r, lin.g, lin.b)


static func _bake_tint(lv: Level) -> void:
	var T := TINT_RES
	var half := lv.map_half()
	var step := half * 2.0 / T
	var tt: Dictionary = lv._terrain_tex()
	var aavg := _avg_lin("res://assets/tex/%s_diff.jpg" % tt.a)
	var bavg := _avg_lin("res://assets/tex/%s_diff.jpg" % tt.b)
	var tint: Vector3 = tt.get("tint", Vector3(0.92, 0.9, 0.84))
	var grass_col: Vector3 = tt.get("grass", Vector3(0.34, 0.38, 0.17))
	var grass_amt: float = float(tt.get("grass_amt", 0.5))
	var grass_vert: float = float(tt.get("grass_vert", 1.0))
	var lumw := Vector3(0.3, 0.59, 0.11)
	var lum := aavg.dot(lumw)
	# в шейдере tex_a обесцвечивается и умножается на tint сама — карта хранит остальное
	var ga := lum
	var base0 := (Vector3(ga, ga, ga).lerp(aavg, 0.72)) * tint
	base0 = Vector3(maxf(base0.x, 0.01), maxf(base0.y, 0.01), maxf(base0.z, 0.01))
	var mimg := Image.load_from_file("res://assets/gen/macro_noise.png")
	mimg.convert(Image.FORMAT_RGB8)
	var mw := mimg.get_width()
	var mdata := mimg.get_data()
	# сетка вершин: цвет и нормаль так же, как у меша рельефа (в шейдере они интерполируются по треугольникам)
	var n := lv.n
	var gw := n + 1
	var gh := lv.hgrid
	var cells := lv.cell
	var gsz := lv.size
	var cg := PackedColorArray()
	var ny := PackedFloat32Array()
	cg.resize(gw * gw)
	ny.resize(gw * gw)
	for iz in gw:
		for ix in gw:
			var hl := gh[iz * gw + maxi(ix - 1, 0)]
			var hr := gh[iz * gw + mini(ix + 1, n)]
			var hd := gh[maxi(iz - 1, 0) * gw + ix]
			var hu := gh[mini(iz + 1, n) * gw + ix]
			var nrm := Vector3(hl - hr, 2.0 * cells, hd - hu).normalized()
			ny[iz * gw + ix] = nrm.y
			cg[iz * gw + ix] = lv._vertex_color(ix * cells - gsz * 0.5, iz * cells - gsz * 0.5, nrm, lv.tdata.road[iz * gw + ix])
	var bytes := PackedByteArray()
	bytes.resize(T * T * 4)
	var sum := Vector4.ZERO
	var cnt := 0
	for j in T:
		var z := (j + 0.5) * step - half
		for i in T:
			var x := (i + 0.5) * step - half
			var fx := clampf((x + gsz * 0.5) / cells, 0.0, n - 0.001)
			var fz := clampf((z + gsz * 0.5) / cells, 0.0, n - 0.001)
			var ix := int(fx)
			var iz := int(fz)
			var tx := fx - ix
			var tz := fz - iz
			var k := iz * gw + ix
			var col: Color = (cg[k].lerp(cg[k + 1], tx)).lerp(cg[k + gw].lerp(cg[k + gw + 1], tx), tz)
			var slope := 1.0 - lerpf(lerpf(ny[k], ny[k + 1], tx), lerpf(ny[k + gw], ny[k + gw + 1], tx), tz)
			var m := _mac(mdata, mw, x * 0.011, z * 0.011)
			var m2 := _mac(mdata, mw, x * 0.0037 + 0.37, z * 0.0037 + 0.11)
			var m3 := _mac(mdata, mw, x * 0.045 + 0.61, z * 0.045 + 0.23)
			var m4 := _mac(mdata, mw, x * 0.19, z * 0.19)
			var wr := clampf(col.g * 1.3, 0.0, 1.0)
			var wb := clampf(col.r + (m - 0.5) * 0.7, 0.0, 1.0)
			var alb := aavg.lerp(bavg, wb)
			var g := alb.dot(lumw)
			alb = (Vector3(g, g, g).lerp(alb, 0.72)) * tint
			var warm := Vector3(1.05, 1.0, 0.92).lerp(Vector3(0.94, 0.99, 1.05), smoothstep(0.3, 0.7, m2))
			alb *= warm
			var road_w := col.b
			var gp := smoothstep(0.52, 0.68, m2 * 0.55 + m * 0.3 + m3 * 0.25 + 0.04) * grass_amt
			var grass := clampf(gp + col.a * grass_vert * (0.55 + 0.45 * m3), 0.0, 1.0)
			grass *= (1.0 - wr) * (1.0 - smoothstep(0.1, 0.32, slope)) * (1.0 - smoothstep(0.25, 0.6, road_w))
			var gc := grass_col * lerpf(0.8, 1.25, m3) * Vector3(1, 1, 1).lerp(Vector3(1.12, 1.05, 0.8), smoothstep(0.4, 0.8, m))
			# в оригинале вдали шум усредняется мипами — пятен травы заметно меньше, чем в полном разрешении
			alb = alb.lerp(gc * (0.55 + 0.9 * lum), grass * 0.45)
			var rw := smoothstep(0.38, 0.62, road_w + (m3 - 0.5) * 0.35)
			var verge := smoothstep(0.04, 0.3, road_w) * (1.0 - rw)
			alb *= 1.0 + 0.16 * verge
			alb = alb.lerp(alb * Vector3(0.7, 0.66, 0.6), rw)
			alb *= 1.0 - 0.1 * smoothstep(0.85, 1.0, road_w) * (0.4 + m3)
			# общий множитель (его же получает и скала)
			var spots := Vector3(0.8, 0.78, 0.76).lerp(Vector3(1.04, 1.02, 0.99), smoothstep(0.25, 0.75, m2))
			var gm := (0.78 + 0.44 * m) * (0.93 + 0.14 * m4) * lerpf(1.0, 0.8, smoothstep(0.12, 0.45, slope) * (1.0 - wr * 0.5))
			alb *= spots * gm
			var rock_m := gm * spots.dot(lumw)
			var ratio := Vector3(alb.x / base0.x, alb.y / base0.y, alb.z / base0.z)
			var o := (j * T + i) * 4
			bytes[o] = int(clampf(ratio.x * 0.5, 0.0, 1.0) * 255.0 + 0.5)
			bytes[o + 1] = int(clampf(ratio.y * 0.5, 0.0, 1.0) * 255.0 + 0.5)
			bytes[o + 2] = int(clampf(ratio.z * 0.5, 0.0, 1.0) * 255.0 + 0.5)
			bytes[o + 3] = int(clampf(rock_m / 1.6, 0.0, 1.0) * 255.0 + 0.5)
			if i >= BORDER and j >= BORDER and i < T - BORDER and j < T - BORDER:
				sum += Vector4(bytes[o], bytes[o + 1], bytes[o + 2], bytes[o + 3])
				cnt += 1
	# рамка — средний цвет (за краем карты текстура растягивается)
	sum /= float(maxi(cnt, 1))
	for j in T:
		for i in T:
			if i < BORDER or j < BORDER or i >= T - BORDER or j >= T - BORDER:
				var o := (j * T + i) * 4
				bytes[o] = int(sum.x + 0.5)
				bytes[o + 1] = int(sum.y + 0.5)
				bytes[o + 2] = int(sum.z + 0.5)
				bytes[o + 3] = int(sum.w + 0.5)
	var img := Image.create_from_data(T, T, false, Image.FORMAT_RGBA8, bytes)
	_save(img, tint_path(lv.map_key))


## Шум macro_noise.png (канал R, повторяется, билинейно) в координатах «повторов».
static func _mac(d: PackedByteArray, w: int, u: float, v: float) -> float:
	var fx := u * w - 0.5
	var fy := v * w - 0.5
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var tx := fx - x0
	var ty := fy - y0
	var xa := posmod(x0, w)
	var xb := posmod(x0 + 1, w)
	var ya := posmod(y0, w) * w
	var yb := posmod(y0 + 1, w) * w
	var a := lerpf(d[(ya + xa) * 3], d[(ya + xb) * 3], tx)
	var b := lerpf(d[(yb + xa) * 3], d[(yb + xb) * 3], tx)
	return lerpf(a, b, ty) / 255.0
