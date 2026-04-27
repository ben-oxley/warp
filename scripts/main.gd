extends Node3D

@onready var display_rect = $CanvasLayer/ColorRect
@onready var camera = $Camera3D

var rd: RenderingDevice
var shader: RID
var pipeline: RID
var texture_rid: RID
var mass_buffer: RID
var light_buffer: RID
var uniform_set: RID

var screen_width: int
var screen_height: int

var masses = []
var lights = []
var mouse_sensitivity = 0.002
var move_speed = 5.0
var ship_velocity = Vector3.ZERO
var rotation_velocity = Vector3.ZERO
var roll_speed = 2.0
var acceleration = 0.5

var projectiles = [] # Array of {pos, vel, color, life}
var target_beta = 0.0
var hud_label: Label
var show_grid: bool = false

func _ready():
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	screen_width = get_viewport().size.x
	screen_height = get_viewport().size.y
	if screen_width == 0 or screen_height == 0:
		screen_width = 1280
		screen_height = 720
	
	display_rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	
	# Create HUD
	hud_label = Label.new()
	hud_label.position = Vector2(20, 20)
	hud_label.add_theme_font_size_override("font_size", 24)
	hud_label.add_theme_color_override("font_color", Color.CYAN)
	$CanvasLayer.add_child(hud_label)
	
	# Create Target Overlay
	var hud_overlay = Control.new()
	hud_overlay.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	hud_overlay.set_script(load("res://scripts/hud_overlay.gd"))
	$CanvasLayer.add_child(hud_overlay)
	hud_overlay.main = self
	
	# Create Crosshair
	var cross = ColorRect.new()
	cross.size = Vector2(4, 4)
	cross.position = Vector2(screen_width/2 - 2, screen_height/2 - 2)
	cross.color = Color.WHITE
	$CanvasLayer.add_child(cross)
	
	# Initial masses (Scaled for better visual/distance ratio)
	masses.append({"position": Vector3(0, 0, -10), "mass": 30.0, "radius": 1.0})
	masses.append({"position": Vector3(15, 5, -30), "mass": 60.0, "radius": 2.0})
	
	# Initial lights
	lights.append({
		"position": Vector3(10, 10, -15),
		"intensity": 8.0,
		"color": Color(0.2, 0.5, 1.0), # Blue star
		"radius": 4.0
	})
	lights.append({
		"position": Vector3(-20, -10, -40),
		"intensity": 15.0,
		"color": Color(1.0, 0.4, 0.1), # Red giant
		"radius": 12.0
	})
	lights.append({
		"position": Vector3(30, 20, -80),
		"intensity": 30.0,
		"color": Color(0.8, 0.9, 1.0), # Pulsar
		"radius": 5.0
	})
	lights.append({
		"position": Vector3(-40, 40, -100),
		"intensity": 50.0,
		"color": Color(1.0, 1.0, 1.0), # Distant Quasar
		"radius": 8.0
	})
	
	_init_compute()

func _input(event):
	if event is InputEventMouseMotion:
		camera.rotate_y(-event.relative.x * mouse_sensitivity)
		camera.rotate_object_local(Vector3.RIGHT, -event.relative.y * mouse_sensitivity)
	
	if event is InputEventKey:
		if event.pressed and event.keycode == KEY_SPACE:
			_fire_laser()
		if event.pressed and event.keycode == KEY_G:
			show_grid = !show_grid
		if event.pressed and event.keycode == KEY_R:
			_reset_ship()
		if event.pressed and event.keycode == KEY_ESCAPE:
			get_tree().quit()

func _reset_ship():
	camera.global_position = Vector3.ZERO
	camera.rotation = Vector3.ZERO
	ship_velocity = Vector3.ZERO
	projectiles.clear()

func _fire_laser():
	projectiles.append({
		"pos": camera.global_position,
		"vel": -camera.global_transform.basis.z * 10.0, # High speed
		"color": Color(1.0, 0.0, 0.0), # Red laser
		"life": 5.0
	})

func _init_compute():
	rd = RenderingServer.create_local_rendering_device()
	if not rd:
		set_process(false)
		printerr("RD fail")
		return
		
	var shader_file = load("res://shaders/ray_marcher.glsl")
	if not shader_file:
		printerr("Shader load fail")
		return
	var shader_spirv = shader_file.get_spirv()
	shader = rd.shader_create_from_spirv(shader_spirv)
	pipeline = rd.compute_pipeline_create(shader)
	
	# Output Texture
	var fmt = RDTextureFormat.new()
	fmt.width = screen_width
	fmt.height = screen_height
	fmt.format = RenderingDevice.DATA_FORMAT_R32G32B32A32_SFLOAT
	fmt.usage_bits = RenderingDevice.TEXTURE_USAGE_CAN_UPDATE_BIT | RenderingDevice.TEXTURE_USAGE_STORAGE_BIT | RenderingDevice.TEXTURE_USAGE_CAN_COPY_FROM_BIT
	texture_rid = rd.texture_create(fmt, RDTextureView.new())
	
	var tex_uniform = RDUniform.new()
	tex_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	tex_uniform.binding = 0
	tex_uniform.add_id(texture_rid)
	
	# Mass Buffer
	var m_bytes = PackedByteArray()
	for m in masses:
		m_bytes.append_array(PackedFloat32Array([m.position.x, m.position.y, m.position.z, m.mass]).to_byte_array())
		m_bytes.append_array(PackedFloat32Array([m.radius, 0, 0, 0]).to_byte_array())
	mass_buffer = rd.storage_buffer_create(m_bytes.size(), m_bytes)
	var m_uniform = RDUniform.new()
	m_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	m_uniform.binding = 1
	m_uniform.add_id(mass_buffer)
	
	# Light Buffer (Pre-allocate for up to 100 sources)
	var l_bytes = PackedByteArray()
	for l in lights:
		l_bytes.append_array(PackedFloat32Array([l.position.x, l.position.y, l.position.z, l.intensity]).to_byte_array())
		l_bytes.append_array(PackedFloat32Array([l.color.r, l.color.g, l.color.b, l.radius]).to_byte_array())
	
	# Ensure byte array is at least large enough for initial lights but capacity is 100
	var total_capacity_bytes = 100 * 32
	var buffer_data = l_bytes
	buffer_data.resize(total_capacity_bytes) # Efficient zero-padding
		
	light_buffer = rd.storage_buffer_create(total_capacity_bytes, buffer_data)
	var l_uniform = RDUniform.new()
	l_uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_STORAGE_BUFFER
	l_uniform.binding = 2
	l_uniform.add_id(light_buffer)
	
	uniform_set = rd.uniform_set_create([tex_uniform, m_uniform, l_uniform], shader, 0)

func _process(delta):
	_handle_movement(delta)
	_render(delta)

func _handle_movement(delta):
	# Rotation (Roll)
	var roll = 0.0
	if Input.is_key_pressed(KEY_Q): roll += 1.0
	if Input.is_key_pressed(KEY_E): roll -= 1.0
	camera.rotate_object_local(Vector3.FORWARD, roll * roll_speed * delta)
	
	# Gravity pull on ship
	var ship_accel = Vector3.ZERO
	for m in masses:
		var to_mass = m.position - camera.global_position
		var d2 = to_mass.length_squared()
		var d = sqrt(d2)
		if d > 0.1:
			# Use the same G constant as the shader (0.05)
			ship_accel += (0.05 * m.mass / (d2 * d + 0.1)) * to_mass
	
	ship_velocity += ship_accel * delta
	
	# Linear Thrust (User Input)
	var thrust_dir = 0.0
	if Input.is_key_pressed(KEY_W): thrust_dir += 1.0
	if Input.is_key_pressed(KEY_S): thrust_dir -= 1.0
	
	var forward = -camera.global_transform.basis.z
	ship_velocity += forward * thrust_dir * acceleration * delta
	
	# Limit speed to 0.999c
	if ship_velocity.length() > 0.999:
		ship_velocity = ship_velocity.normalized() * 0.999
		
	# Update position
	camera.global_position += ship_velocity * move_speed * delta

	# Process Projectiles
	var active_projectiles = []
	for p in projectiles:
		p.pos += p.vel * delta
		p.life -= delta
		if p.life > 0:
			active_projectiles.append(p)
	projectiles = active_projectiles

func _render(delta):
	if not rd: return
	
	# Build Light/Projectile Buffer
	var l_bytes = PackedByteArray()
	var total_lights = []
	total_lights.append_array(lights)
	for p in projectiles:
		total_lights.append({
			"position": p.pos,
			"intensity": 5.0 * (p.life / 5.0), # Fade with life
			"color": p.color,
			"radius": 0.5
		})
	
	for l in total_lights:
		l_bytes.append_array(PackedFloat32Array([l.position.x, l.position.y, l.position.z, l.intensity]).to_byte_array())
		l_bytes.append_array(PackedFloat32Array([l.color.r, l.color.g, l.color.b, l.radius]).to_byte_array())
	
	# Update Light Buffer
	var upload_bytes = l_bytes.slice(0, min(l_bytes.size(), 100 * 32))
	rd.buffer_update(light_buffer, 0, upload_bytes.size(), upload_bytes)
	
	var dir = -camera.global_transform.basis.z
	var right = camera.global_transform.basis.x
	var up = camera.global_transform.basis.y
	
	# 7 vec4s = 112 bytes
	var push_constants = PackedFloat32Array([
		camera.global_position.x, camera.global_position.y, camera.global_position.z, 0.0, # 1: pos
		dir.x, dir.y, dir.z, 0.0, # 2: forward
		right.x, right.y, right.z, 0.0, # 3: right
		up.x, up.y, up.z, 0.0, # 4: up
		float(screen_width) / float(screen_height), deg_to_rad(camera.fov), float(masses.size()), float(total_lights.size()), # 5: misc
		ship_velocity.x, ship_velocity.y, ship_velocity.z, 0.0, # 6: velocity
		ship_velocity.length(), Time.get_ticks_msec() / 1000.0, 1.0 if show_grid else 0.0, 0.0 # 7: speed/time/grid
	])
	
	var compute_list = rd.compute_list_begin()
	rd.compute_list_bind_compute_pipeline(compute_list, pipeline)
	rd.compute_list_bind_uniform_set(compute_list, uniform_set, 0)
	rd.compute_list_set_push_constant(compute_list, push_constants.to_byte_array(), push_constants.size() * 4)
	rd.compute_list_dispatch(compute_list, ceil(screen_width / 8.0), ceil(screen_height / 8.0), 1)
	rd.compute_list_end()
	
	rd.submit()
	rd.sync()
	
	var byte_data = rd.texture_get_data(texture_rid, 0)
	if byte_data.is_empty():
		printerr("ERROR: Got empty texture data from GPU.")
	else:
		if Time.get_ticks_msec() % 1000 < 20: 
			print("Received: ", byte_data.size(), " bytes")
	
	if not byte_data.is_empty():
		var image = Image.create_from_data(screen_width, screen_height, false, Image.FORMAT_RGBAF, byte_data)
		display_rect.texture = ImageTexture.create_from_image(image)
		
		# Update HUD
		var beta = ship_velocity.length()
		var gamma = 1.0 / sqrt(1.0 - beta * beta) if beta < 0.999 else 22.36
		hud_label.text = "VELOCITY: %.2fc\nTIME DILATION: %.2fx" % [beta, gamma]

func _exit_tree():
	if rd:
		rd.free_rid(shader)
		rd.free_rid(pipeline)
		rd.free_rid(texture_rid)
		rd.free_rid(mass_buffer)
		rd.free_rid(light_buffer)
