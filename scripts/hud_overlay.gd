extends Control

var main: Node
var font = ThemeDB.fallback_font

func _process(_delta):
	queue_redraw()

func _draw():
	if not main or not main.camera: return
	
	var cam = main.camera
	var vel = main.ship_velocity
	var beta = vel.length()
	var v_dir = vel.normalized() if beta > 0.001 else Vector3.FORWARD
	
	for m in main.masses:
		var pos = m.position
		var to_obj = pos - cam.global_position
		var dist = to_obj.length()
		var dir = to_obj / dist
		
		# --- RELATIVISTIC ABERRATION ON HUD ---
		# We must warp the HUD points the same way the shader warps the stars
		if beta > 0.001:
			var cos_theta = dir.dot(v_dir)
			var new_cos = (cos_theta + beta) / (1.0 + beta * cos_theta)
			var orthogonal = dir - cos_theta * v_dir
			if orthogonal.length() > 0.0001:
				var new_sin = sqrt(max(0.0, 1.0 - new_cos * new_cos))
				dir = new_cos * v_dir + orthogonal.normalized() * new_sin
			else:
				dir = v_dir * (1.0 if cos_theta > 0.0 else -1.0)
		
		# Now transform 'dir' into Camera Local Space
		var local_dir = cam.global_transform.basis.inverse() * dir
		
		# Clip if behind camera
		if local_dir.z > 0: continue
		
		# Standard perspective projection
		var focal_len = 1.0 / tan(deg_to_rad(cam.fov) * 0.5)
		var screen_pos = Vector2(
			(local_dir.x / -local_dir.z) * focal_len,
			(local_dir.y / -local_dir.z) * focal_len
		)
		
		var viewport_size = get_viewport_rect().size
		var aspect = viewport_size.x / viewport_size.y
		
		# Convert to pixels
		var center = Vector2(
			(screen_pos.x / aspect + 1.0) * 0.5 * viewport_size.x,
			(-screen_pos.y + 1.0) * 0.5 * viewport_size.y
		)
		
		# Draw targeting point
		draw_circle(center, 4 * (1.0 + beta), Color.WHITE) # Slightly bigger at high speed
		
		# Draw horizon ring
		var screen_radius = (m.radius / dist) * focal_len * (viewport_size.y * 0.5)
		draw_arc(center, max(10, screen_radius), 0, TAU, 32, Color.CYAN, 2.0)
		
		# Draw label
		draw_string(font, center + Vector2(15, 5), "BH-%d | %.1f ly" % [main.masses.find(m), dist], HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color.CYAN)
	
	# --- PROGRADE / RETROGRADE MARKERS ---
	if beta > 0.01:
		_draw_vector_marker(v_dir, Color.GREEN, "PROGRADE")
		_draw_vector_marker(-v_dir, Color.RED, "RETROGRADE")

func _draw_vector_marker(dir_world: Vector3, color: Color, label: String):
	var cam = main.camera
	var vel = main.ship_velocity
	var beta = vel.length()
	var v_dir = vel.normalized() if beta > 0.001 else Vector3.FORWARD
	var dir = dir_world
	
	# Relativistic Aberration for the HUD marker
	if beta > 0.001:
		var cos_theta = dir.dot(v_dir)
		var new_cos = (cos_theta + beta) / (1.0 + beta * cos_theta)
		var orthogonal = dir - cos_theta * v_dir
		if orthogonal.length() > 0.0001:
			var new_sin = sqrt(max(0.0, 1.0 - new_cos * new_cos))
			dir = new_cos * v_dir + orthogonal.normalized() * new_sin
		else:
			dir = v_dir * (1.0 if cos_theta > 0.0 else -1.0)
	
	var local_dir = cam.global_transform.basis.inverse() * dir
	if local_dir.z > 0: return # Behind camera
	
	var focal_len = 1.0 / tan(deg_to_rad(cam.fov) * 0.5)
	var screen_pos = Vector2((local_dir.x / -local_dir.z) * focal_len, (local_dir.y / -local_dir.z) * focal_len)
	var viewport_size = get_viewport_rect().size
	var center = Vector2((screen_pos.x / (viewport_size.x / viewport_size.y) + 1.0) * 0.5 * viewport_size.x, (-screen_pos.y + 1.0) * 0.5 * viewport_size.y)
	
	# Draw Icon
	draw_arc(center, 15, 0, TAU, 16, color, 2.0)
	if label == "PROGRADE":
		draw_line(center + Vector2(-5, 0), center + Vector2(0, -10), color, 2.0)
		draw_line(center + Vector2(5, 0), center + Vector2(0, -10), color, 2.0)
	else:
		draw_line(center + Vector2(-5, -5), center + Vector2(5, 5), color, 2.0)
		draw_line(center + Vector2(5, -5), center + Vector2(-5, 5), color, 2.0)
	
	draw_string(font, center + Vector2(20, 5), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, color)
