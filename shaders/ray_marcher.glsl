#[compute]
#version 450

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;

layout(rgba32f, binding = 0) uniform image2D output_image;

layout(push_constant) uniform PushConstants {
    vec4 cam_pos;
    vec4 cam_forward;
    vec4 cam_right;
    vec4 cam_up;
    vec4 misc; // x: aspect_ratio, y: fov, z: mass_count, w: light_count
    vec4 velocity;
    vec4 speed; // x: beta, y: time, zw: padding
} pc;

struct Mass {
    vec4 pos_mass; // xyz: position, w: mass
    vec4 params;   // x: radius, yzw: dummy
};

layout(std430, set = 0, binding = 1) buffer Masses {
    Mass masses[];
} b_masses;

struct Light {
    vec4 pos_intensity; // xyz: position, w: intensity
    vec4 color_radius;  // rgb: color, w: radius
};

layout(std430, set = 0, binding = 2) buffer Lights {
    Light lights[];
} b_lights;

const float G = 0.05; // Reduced for more realistic/localized lensing
const float MAX_DIST = 1000.0;
const int MAX_STEPS = 250; // Increased to capture subtle lensing
const float MIN_STEP = 0.05;
const float PI = 3.14159265;

vec3 get_sky_color(vec3 dir) {
    float t = 0.5 * (dir.y + 1.0);
    vec3 sky = mix(vec3(0.005, 0.01, 0.04), vec3(0.02, 0.05, 0.15), t);
    
    // Starfield
    float star_noise = fract(sin(dot(dir, vec3(12.9898, 78.233, 45.164))) * 43758.5453);
    if (star_noise > 0.9996) {
        sky += vec3(pow(fract(star_noise * 1000.0), 3.0) * 3.0);
    }
    return sky;
}

void main() {
    ivec2 screen_size = imageSize(output_image);
    ivec2 uv = ivec2(gl_GlobalInvocationID.xy);
    if (uv.x >= screen_size.x || uv.y >= screen_size.y) return;
    
    vec2 n_uv = (vec2(uv) / vec2(screen_size) * 2.0 - 1.0);
    n_uv.y = -n_uv.y; // Flip Y to match standard screen/HUD coordinates
    n_uv.x *= pc.misc.x;
    float tan_fov = tan(pc.misc.y * 0.5);
    vec3 ray_dir = normalize(pc.cam_forward.xyz + n_uv.x * tan_fov * pc.cam_right.xyz + n_uv.y * tan_fov * pc.cam_up.xyz);
    
    // Relativistic Aberration
    float beta = pc.speed.x;
    if (beta > 0.001) {
        vec3 v_dir = pc.velocity.xyz / beta;
        float cos_theta = dot(ray_dir, v_dir);
        float new_cos = (cos_theta + beta) / (1.0 + beta * cos_theta);
        vec3 orthogonal = ray_dir - cos_theta * v_dir;
        float sin_theta_sq = 1.0 - cos_theta * cos_theta;
        if (sin_theta_sq > 0.0001) {
            float new_sin = sqrt(max(0.0, 1.0 - new_cos * new_cos));
            ray_dir = new_cos * v_dir + normalize(orthogonal) * new_sin;
        } else {
            ray_dir = v_dir * (cos_theta > 0.0 ? 1.0 : -1.0);
        }
    }
    
    vec3 ray_pos = pc.cam_pos.xyz;
    vec3 color = vec3(0.0);
    bool hit = false;
    float total_dist = 0.0;
    
    for (int i = 0; i < MAX_STEPS; i++) {
        vec3 accel = vec3(0.0);
        float min_dist_to_obj = MAX_DIST;
        
        for (int m = 0; m < int(pc.misc.z); m++) {
            vec3 to_mass = b_masses.masses[m].pos_mass.xyz - ray_pos;
            float d2 = dot(to_mass, to_mass);
            float d = sqrt(d2);
            float mass = b_masses.masses[m].pos_mass.w;
            float rad = b_masses.masses[m].params.x;
            
            if (d < rad) { hit = true; break; }
            accel += (G * mass / (d2 * d + 0.1)) * to_mass;
            min_dist_to_obj = min(min_dist_to_obj, d - rad);
        }
        if (hit) break;

        float step_size = max(MIN_STEP, min(2.0, min_dist_to_obj * 0.4));
        
        // --- Analytic Accretion Disk (Smoother) ---
        if (pc.misc.z > 0.0) {
            vec3 mbh = b_masses.masses[0].pos_mass.xyz;
            vec3 to_bh = ray_pos - mbh;
            
            // Intersection with the Y-plane containing the disk
            float d_plane = -to_bh.y / ray_dir.y;
            if (d_plane > 0.0 && d_plane < step_size) {
                vec3 p = ray_pos + ray_dir * d_plane;
                float r = length(p - mbh);
                if (r > 1.8 && r < 4.5) {
                    vec3 p_to_bh = p - mbh;
                    vec3 tangent = normalize(vec3(-p_to_bh.z, 0.0, p_to_bh.x));
                    float doppler = 1.0 / (1.2 * (1.0 - 0.6 * dot(ray_dir, tangent)));
                    
                    float angle = atan(p_to_bh.z, p_to_bh.x) + pc.speed.y * 1.5;
                    float noise = sin(angle * 12.0 + r * 6.0) * 0.5 + 0.5;
                    vec3 disk_base = mix(vec3(1.0, 0.3, 0.0), vec3(1.0, 0.8, 0.2), noise);
                    color += disk_base * pow(doppler, 4.0) * 0.5; // Single-hit surface brightness
                }
            }
        }
        
        // --- Spacetime Grid Plane ---
        if (pc.speed.z > 0.5) {
            float plane_y = -5.0; 
            float d_plane = (plane_y - ray_pos.y) / ray_dir.y;
            if (d_plane > 0.0 && d_plane < step_size) {
                vec3 p = ray_pos + ray_dir * d_plane;
                float grid_size = 5.0;
                float line_thick = 0.05;
                if (fract(p.x / grid_size) < line_thick || fract(p.z / grid_size) < line_thick) {
                    float dist_fade = exp(-d_plane * 0.05);
                    color += vec3(0.0, 0.4, 1.0) * dist_fade * 0.5;
                }
            }
        }
        
        // --- Point Lights (Stars & Projectiles) ---
        for (int l = 0; l < int(pc.misc.w); l++) {
            vec3 lpos = b_lights.lights[l].pos_intensity.xyz;
            float lint = b_lights.lights[l].pos_intensity.w;
            float lrad = b_lights.lights[l].color_radius.w;
            float d_light = length(lpos - ray_pos);
            if (d_light < lrad) {
                color += b_lights.lights[l].color_radius.rgb * lint * (1.0 - d_light/lrad) * step_size;
            }
        }

        vec3 next_v = ray_dir + accel * step_size;
        ray_dir = normalize(next_v);
        ray_pos += ray_dir * step_size;
        total_dist += step_size;
        
        if (total_dist > MAX_DIST) break;
    }
    
    if (!hit) {
        color += get_sky_color(ray_dir);
    }
    
    // Tonemapping
    color = color / (color + vec3(1.0));
    color = pow(color, vec3(0.7)); 
    
    imageStore(output_image, uv, vec4(color, 1.0));
}
