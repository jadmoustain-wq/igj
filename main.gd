extends Node3D

var verts := PackedVector3Array()
var normals := PackedVector3Array()
var tris := PackedInt32Array()  # counter-clockwise, outward
var mesh := ArrayMesh.new()
var cam := Camera3D.new()
var touches := {}
var history: Array[PackedVector3Array] = []
var yaw := 0.6
var pitch := -0.4
var dist := 3.5
var radius := 0.3
var strength := 0.02
var direction := 1.0
var sculpting := false
const MODES := ["Draw", "Smooth", "Grab", "Flatten"]
var mode := 0
var mirror := true
var near := []
var keys: Array[PackedVector3Array] = []
var status := Label.new()

func _ready():
	make_sphere(5)
	near.resize(verts.size())
	for i in near.size():
		near[i] = {}
	for i in range(0, tris.size(), 3):
		for k in 3:
			var a := tris[i + k]
			var b := tris[i + (k + 1) % 3]
			near[a][b] = true
			near[b][a] = true
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.7, 0.7, 0.75)
	inst.material_override = mat
	add_child(inst)
	add_child(cam)
	var light := DirectionalLight3D.new()
	cam.add_child(light)
	light.rotation = Vector3(-0.5, -0.4, 0)
	var bar := HFlowContainer.new()
	bar.size = Vector2(get_viewport().get_visible_rect().size.x - 40, 0)
	bar.position = Vector2(20, 60)
	var layer := CanvasLayer.new()
	add_child(layer)
	layer.add_child(bar)
	layer.add_child(status)
	status.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	status.position.y -= 80
	status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	status.text = "Sculpt, tap Add Key, sculpt again, tap Add Key, then Export Anim."
	add_button(bar, "Add Key", func():
		keys.append(verts.duplicate())
		status.text = "Keyframes: %d" % keys.size())
	add_button(bar, "Play", play)
	add_button(bar, "Clear Keys", func():
		keys.clear()
		status.text = "Keyframes cleared")
	add_button(bar, "Export Anim", export_anim)
	var tool_button := add_button(bar, "Tool: Draw", func(): pass)
	tool_button.pressed.connect(func():
		mode = (mode + 1) % MODES.size()
		tool_button.text = "Tool: " + MODES[mode])
	var mirror_button := add_button(bar, "Mirror: on", func(): pass)
	mirror_button.pressed.connect(func():
		mirror = not mirror
		mirror_button.text = "Mirror: on" if mirror else "Mirror: off")
	add_button(bar, "Add/Carve", func(): direction = -direction)
	add_button(bar, "Brush -", func(): radius = max(0.08, radius - 0.07))
	add_button(bar, "Brush +", func(): radius = min(0.8, radius + 0.07))
	add_button(bar, "Undo", undo)
	add_button(bar, "Export OBJ", export_obj)
	update_mesh()
	update_camera()

func add_button(bar: Control, text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size = Vector2(0, 80)
	b.pressed.connect(action)
	bar.add_child(b)
	return b

func make_sphere(levels: int):
	verts = PackedVector3Array([Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3(0, 0, 1), Vector3(0, 0, -1)])
	tris = PackedInt32Array([4,0,2, 0,5,2, 5,1,2, 1,4,2, 0,4,3, 5,0,3, 1,5,3, 4,1,3])
	for level in levels:
		var cache := {}
		var next := PackedInt32Array()
		for i in range(0, tris.size(), 3):
			var a := tris[i]
			var b := tris[i + 1]
			var c := tris[i + 2]
			var ab := midpoint(a, b, cache)
			var bc := midpoint(b, c, cache)
			var ca := midpoint(c, a, cache)
			next.append_array([a,ab,ca, ab,b,bc, ca,bc,c, ab,bc,ca])
		tris = next

func midpoint(a: int, b: int, cache: Dictionary) -> int:
	var key := Vector2i(mini(a, b), maxi(a, b))
	if not cache.has(key):
		cache[key] = verts.size()
		verts.append((verts[a] + verts[b]).normalized())
	return cache[key]

func update_mesh():
	normals.resize(verts.size())
	normals.fill(Vector3.ZERO)
	var indices := PackedInt32Array()
	for i in range(0, tris.size(), 3):
		var a := tris[i]
		var b := tris[i + 1]
		var c := tris[i + 2]
		var n := (verts[b] - verts[a]).cross(verts[c] - verts[a])
		normals[a] += n
		normals[b] += n
		normals[c] += n
		indices.append_array([a, c, b])  # Godot draws clockwise faces
	for i in normals.size():
		normals[i] = normals[i].normalized()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.clear_surfaces()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

func pick(screen: Vector2):
	var from := cam.project_ray_origin(screen)
	var dir := cam.project_ray_normal(screen)
	var best = null
	for i in range(0, tris.size(), 3):
		var hit = Geometry3D.ray_intersects_triangle(from, dir, verts[tris[i]], verts[tris[i + 1]], verts[tris[i + 2]])
		if hit != null and (best == null or from.distance_squared_to(hit) < from.distance_squared_to(best)):
			best = hit
	return best

func sculpt(screen: Vector2, relative: Vector2):
	var hit = pick(screen)
	if hit == null:
		return
	if not sculpting:
		sculpting = true
		history.append(verts.duplicate())
		if history.size() > 20:
			history.pop_front()
	var move := (cam.basis.x * relative.x - cam.basis.y * relative.y) * dist * 0.001
	brush(hit, move)
	if mirror and absf(hit.x) > 0.02:
		brush(hit * Vector3(-1, 1, 1), move * Vector3(-1, 1, 1))
	update_mesh()

func brush(center: Vector3, move: Vector3):
	var picked := {}
	var mid := Vector3.ZERO
	var up := Vector3.ZERO
	for i in verts.size():
		var d := verts[i].distance_to(center)
		if d < radius:
			picked[i] = pow(1.0 - d / radius, 2)
			mid += verts[i]
			up += normals[i]
	if picked.is_empty():
		return
	mid /= picked.size()
	up = up.normalized()
	for i in picked:
		var w: float = picked[i]
		if mode == 0:
			verts[i] += normals[i] * strength * direction * w
		elif mode == 1:
			var avg := Vector3.ZERO
			for n in near[i]:
				avg += verts[n]
			verts[i] = verts[i].lerp(avg / near[i].size(), minf(w, 0.6))
		elif mode == 2:
			verts[i] += move * w
		else:
			verts[i] -= up * up.dot(verts[i] - mid) * w * 0.5

func undo():
	if not history.is_empty():
		verts = history.pop_back()
		update_mesh()

func export_obj():
	var f := FileAccess.open("user://model.obj", FileAccess.WRITE)
	if f == null:
		return
	for v in verts:
		f.store_line("v %f %f %f" % [v.x, v.y, v.z])
	for i in range(0, tris.size(), 3):
		f.store_line("f %d %d %d" % [tris[i] + 1, tris[i + 1] + 1, tris[i + 2] + 1])

func update_camera():
	var basis := Basis.from_euler(Vector3(pitch, yaw, 0))
	cam.transform = Transform3D(basis, basis.z * dist)

# One finger sculpts, two fingers orbit and pinch-zoom.
func _unhandled_input(event):
	if event is InputEventScreenTouch:
		if event.pressed:
			touches[event.index] = event.position
		else:
			touches.erase(event.index)
			sculpting = false
	elif event is InputEventScreenDrag:
		if touches.size() == 1:
			sculpt(event.position, event.relative)
		elif touches.size() == 2 and touches.has(event.index):
			var other: Vector2 = touches.values()[0] if touches.keys()[0] != event.index else touches.values()[1]
			var before: float = touches[event.index].distance_to(other)
			var after: float = event.position.distance_to(other)
			dist = clamp(dist * before / max(after, 1.0), 1.8, 8.0)
			yaw -= event.relative.x * 0.004
			pitch = clamp(pitch - event.relative.y * 0.004, -1.5, 1.5)
			update_camera()
		touches[event.index] = event.position

func play():
	if keys.size() < 2:
		status.text = "Add at least 2 keyframes first"
		return
	var keep := verts.duplicate()
	var tween := create_tween()
	for k in keys.size() - 1:
		tween.tween_method(func(t: float):
			for i in verts.size():
				verts[i] = keys[k][i].lerp(keys[k + 1][i], t)
			update_mesh(), 0.0, 1.0, 1.0)
	tween.tween_callback(func():
		verts = keep
		update_mesh())

func add_data(gltf: Dictionary, bytes: PackedByteArray, data: PackedByteArray, type: String, count: int, component := 5126) -> Dictionary:
	gltf.bufferViews.append({"buffer": 0, "byteOffset": bytes.size(), "byteLength": data.size()})
	var acc := {"bufferView": gltf.bufferViews.size() - 1, "componentType": component, "count": count, "type": type}
	gltf.accessors.append(acc)
	return acc

func add_positions(gltf: Dictionary, bytes: PackedByteArray, points: PackedVector3Array) -> PackedByteArray:
	var data := PackedFloat32Array()
	var low := points[0]
	var high := points[0]
	for p in points:
		data.append_array([p.x, p.y, p.z])
		low = low.min(p)
		high = high.max(p)
	var raw := data.to_byte_array()
	var acc := add_data(gltf, bytes, raw, "VEC3", points.size())
	acc["min"] = [low.x, low.y, low.z]
	acc["max"] = [high.x, high.y, high.z]
	bytes.append_array(raw)
	return bytes

# glTF 2.0: each later keyframe is a morph target, animated by its weight.
func export_anim():
	if keys.size() < 2:
		status.text = "Add at least 2 keyframes first"
		return
	var gltf := {"asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}], "bufferViews": [], "accessors": []}
	var bytes := tris.to_byte_array()
	gltf.bufferViews.append({"buffer": 0, "byteOffset": 0, "byteLength": bytes.size()})
	gltf.accessors.append({"bufferView": 0, "componentType": 5125, "count": tris.size(), "type": "SCALAR"})
	bytes = add_positions(gltf, bytes, keys[0])
	var targets := []
	var count := keys.size() - 1
	for k in range(1, keys.size()):
		var delta := PackedVector3Array()
		for i in verts.size():
			delta.append(keys[k][i] - keys[0][i])
		targets.append({"POSITION": gltf.accessors.size()})
		bytes = add_positions(gltf, bytes, delta)
	var times := PackedFloat32Array()
	var weights := PackedFloat32Array()
	for k in keys.size():
		times.append(k)
		for t in count:
			weights.append(1.0 if t == k - 1 else 0.0)
	var input: int = gltf.accessors.size()
	var acc := add_data(gltf, bytes, times.to_byte_array(), "SCALAR", times.size())
	acc["min"] = [0]
	acc["max"] = [count]
	bytes.append_array(times.to_byte_array())
	add_data(gltf, bytes, weights.to_byte_array(), "SCALAR", weights.size())
	bytes.append_array(weights.to_byte_array())
	gltf["meshes"] = [{"primitives": [{"attributes": {"POSITION": 1}, "indices": 0, "targets": targets}]}]
	gltf["animations"] = [{"samplers": [{"input": input, "output": input + 1}], "channels": [{"sampler": 0, "target": {"node": 0, "path": "weights"}}]}]
	gltf["buffers"] = [{"byteLength": bytes.size(), "uri": "data:application/octet-stream;base64," + Marshalls.raw_to_base64(bytes)}]
	var file_name := "animation_%d.gltf" % int(Time.get_unix_time_from_system())
	var path := "user://" + file_name
	var f: FileAccess = null
	if OS.get_name() == "Android":
		path = OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS).path_join(file_name)
		f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		path = "user://" + file_name
		f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		status.text = "Export failed"
		return
	f.store_string(JSON.stringify(gltf))
	status.text = "Saved " + (file_name if OS.get_name() == "iOS" else path)
