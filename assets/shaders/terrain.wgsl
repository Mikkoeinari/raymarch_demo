#import bevy_pbr::{
    mesh_view_bindings::view,
    mesh_functions::{get_world_from_local, mesh_position_local_to_world},
}
struct TerrainMaterial {
    chunk_data: vec4<f32>,
};
@group(3) @binding(0) var<uniform> material: TerrainMaterial;

// Biome Colors
const COL_ROCK_DARK: vec3<f32> = vec3<f32>(0.15, 0.12, 0.10);
const COL_ROCK_LIGHT: vec3<f32> = vec3<f32>(0.4, 0.35, 0.3);
const COL_GRASS: vec3<f32> = vec3<f32>(0.15, 0.35, 0.12);
const COL_SNOW: vec3<f32> = vec3<f32>(0.9, 0.95, 1.0);

// --- Vertex Shader ---
struct VertexInput {
    @location(0) position: vec3<f32>,
    @builtin(instance_index) instance_index: u32,
};

struct VertexOutput {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) world_pos: vec3<f32>,
};

@vertex
fn vertex(in: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    let local_pos = vec4<f32>(in.position, 1.0);
    let model_matrix = get_world_from_local(in.instance_index);
    let world_pos = mesh_position_local_to_world(model_matrix, local_pos);

    out.clip_position = view.clip_from_world * vec4<f32>(world_pos.xyz, 1.0);
    out.world_pos = world_pos.xyz;
    return out;
}
fn extract_frustum_planes(view_proj: mat4x4<f32>) -> array<vec4<f32>, 6> {
    var planes: array<vec4<f32>, 6>;

    // Note: WGSL matrices are column-major, so we access [col][row]
    // Left plane: row4 + row1
    planes[0] = vec4<f32>(
        view_proj[0][3] + view_proj[0][0],
        view_proj[1][3] + view_proj[1][0],
        view_proj[2][3] + view_proj[2][0],
        view_proj[3][3] + view_proj[3][0]
    );

    // Right plane: row4 - row1
    planes[1] = vec4<f32>(
        view_proj[0][3] - view_proj[0][0],
        view_proj[1][3] - view_proj[1][0],
        view_proj[2][3] - view_proj[2][0],
        view_proj[3][3] - view_proj[3][0]
    );

    // Bottom plane: row4 + row2
    planes[2] = vec4<f32>(
        view_proj[0][3] + view_proj[0][1],
        view_proj[1][3] + view_proj[1][1],
        view_proj[2][3] + view_proj[2][1],
        view_proj[3][3] + view_proj[3][1]
    );

    // Top plane: row4 - row2
    planes[3] = vec4<f32>(
        view_proj[0][3] - view_proj[0][1],
        view_proj[1][3] - view_proj[1][1],
        view_proj[2][3] - view_proj[2][1],
        view_proj[3][3] - view_proj[3][1]
    );

    // Near plane: row4 + row3
    planes[4] = vec4<f32>(
        view_proj[0][3] + view_proj[0][2],
        view_proj[1][3] + view_proj[1][2],
        view_proj[2][3] + view_proj[2][2],
        view_proj[3][3] + view_proj[3][2]
    );

    // Far plane: row4 - row3
    planes[5] = vec4<f32>(
        view_proj[0][3] - view_proj[0][2],
        view_proj[1][3] - view_proj[1][2],
        view_proj[2][3] - view_proj[2][2],
        view_proj[3][3] - view_proj[3][2]
    );

    // Normalize planes with safety check
    for (var i = 0; i < 6; i++) {
        let length_sq = dot(planes[i].xyz, planes[i].xyz);
        if (length_sq > 0.000001) {
            let inv_length = 1.0 / sqrt(length_sq);
            planes[i] = planes[i] * inv_length;
        }
    }

    return planes;
}

fn should_cull_vertex(world_position: vec3<f32>) -> bool {
    let planes = extract_frustum_planes(view.clip_from_world);

    let margin = 4.0;

    for (var i = 0; i < 6; i++) {
        let distance = dot(planes[i].xyz, world_position.xyz) + planes[i].w;
        if (distance < -margin) {
            return true;
        }
    }
    return false;
}
fn hash(p: vec3<f32>) -> vec3<f32> {
    var p3 = fract(p * vec3<f32>(.1031, .1030, .0973));
    p3 += dot(p3, p3.yxz + 33.33);
    return fract((p3.xxy + p3.yxx) * p3.zyx);
}
fn hash3d(p: vec3<f32>) -> f32 {
    var p3 = fract(p * 0.1031);
    p3 = p3 + dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

fn value_noise2d(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let u = f * f * (3.0 - 2.0 * f);

    let a = hash3d(vec3<f32>(i.x, i.y, 0.0));
    let b = hash3d(vec3<f32>(i.x + 1.0, i.y, 0.0));
    let c = hash3d(vec3<f32>(i.x, i.y + 1.0, 0.0));
    let d = hash3d(vec3<f32>(i.x + 1.0, i.y + 1.0, 0.0));

    let ab = mix(a, b, u.x);
    let cd = mix(c, d, u.x);
    return mix(ab, cd, u.y);
}

fn fbm_3(xz: vec2<f32>, lod: f32) -> f32 {
    let scale = 0.0025;
    var p = xz * scale;
    var a: f32 = 0.0;
    var b: f32 = 1.0;
    var d = vec2<f32>(0.0, 0.0);
    let m2 = mat2x2<f32>(0.8, -0.6, 0.6, 0.8);
    let octaves = 9 - i32(lod);
    for (var i: i32 = 0; i < octaves; i = i + 1) {
        let n = value_noise2d(p);
        let dx = value_noise2d(p + vec2<f32>(0.01, 0.0)) - n;
        let dy = value_noise2d(p + vec2<f32>(0.0, 0.01)) - n;
        d = d + vec2<f32>(dx, dy);
        a = a + b * n / (1.0 + dot(d, d));
        b = b * 0.5;
        p = m2 * p * 2.0;
    }
    return  ( 120.0+lod )* a;
}

fn fbm(p: vec2<f32>, lod: f32) -> f32 {
    var f = 0.0;
    var amp = 0.5;
    var freq = 1.0;
    for (var i = 0; i < 2; i = i + 1) {
        f = f + amp * value_noise2d(p * freq);
        freq = freq * 2.0;
        amp = amp * 0.5;
    }
    return f;
}

fn triplanar_fbm(p: vec3<f32>, n: vec3<f32>, lod: f32) -> f32 {
    let weights = abs(n);
    let total = weights.x + weights.y + weights.z;
    let w = weights / total;
    let scale = 0.15;
    let v_x = fbm((p.yz) * scale, lod);
    let v_y = fbm((p.xz) * scale, lod);
    let v_z = fbm((p.xy) * scale, lod);
    return v_x * w.x + v_y * w.y + v_z * w.z;
}

fn aces_tonemap(color: vec3<f32>) -> vec3<f32> {
    let a = 2.51; let b = 0.03; let c = 2.43; let d = 0.59; let e = 0.14;
    return clamp((color * (a * color + b)) / (color * (c * color + d) + e), vec3<f32>(0.0), vec3<f32>(1.0));
}

fn sky_color(view_dir: vec3<f32>) -> vec3<f32> {
    let t = clamp(view_dir.y * 0.5 + 0.5, 0.0, 1.0);
    return mix(vec3<f32>(0.68, 0.85, 1.0), vec3<f32>(0.3, 0.5, 0.85), t);
}

fn cloud_mask(pos: vec3<f32>) -> f32 {
    return smoothstep(0.5, 0.8, fbm(pos.xz * 0.0005, 100.0));
}

fn map_terrain(p: vec3<f32>, lod: f32) -> f32 {
    let q = fbm_3(p.xz, lod);
    return p.y - q + 40.0;
}

fn calc_normal(p: vec3<f32>, lod: f32) -> vec3<f32> {
    let e = vec2<f32>(0.1 * max(1.0, lod), 0.03 * max(1.0, lod));
    return normalize(vec3<f32>(
        map_terrain(p + e.xyy, lod) - map_terrain(p - e.xyy, lod),
        map_terrain(p + e.yxy, lod) - map_terrain(p - e.yxy, lod),
        map_terrain(p + e.yyx, lod) - map_terrain(p - e.yyx, lod)
    ));
}

fn ray_box_intersection(ro: vec3<f32>, inv_rd: vec3<f32>, box_min: vec3<f32>, box_max: vec3<f32>) -> vec2<f32> {
    let t0 = (box_min - ro) * inv_rd;
    let t1 = (box_max - ro) * inv_rd;
    let tmin = min(t0, t1);
    let tmax = max(t0, t1);
    return vec2<f32>(max(max(tmin.x, tmin.y), tmin.z), min(min(tmax.x, tmax.y), tmax.z));
}

// --- Fragment Shader ---
struct FragmentOutput {
    @location(0) color: vec4<f32>,
    @builtin(frag_depth) depth: f32,
};

@fragment
fn fragment(in: VertexOutput) -> FragmentOutput {
    if should_cull_vertex(in.world_pos){
    discard;
    }
    let chunk_pos = material.chunk_data.xyz;
    let chunk_size = material.chunk_data.w;
    let ray_origin_cam = view.world_position;
    let ray_dir = normalize(in.world_pos - ray_origin_cam);
    let ray_origin = ray_origin_cam - (ray_dir * 1000.0);
    let half_size = chunk_size * 0.5;
    let box_min = chunk_pos - vec3<f32>(half_size);
    let box_max = chunk_pos + vec3<f32>(half_size);

    let lod_level = clamp((chunk_size / 100.0), 0.0,  4.0);

    let inv_dir = 1.0 / ray_dir;
    let box_hits = ray_box_intersection(ray_origin, inv_dir, box_min, box_max);

    let t_enter = max(1.0, box_hits.x);
    let t_exit = box_hits.y;

    if (t_enter > t_exit) { discard; }

    var t = t_enter;
    var hit = false;
    var p = vec3<f32>(0.0);

    let max_steps = clamp(128 - i32(lod_level * 20.0), 32, 128);

    for (var i = 0; i < max_steps; i++) {
        if (i >= max_steps || t >= t_exit) { break; }

        p = ray_origin + (ray_dir * t);
        let dist = map_terrain(p, lod_level);

        let threshold = 0.01 + (lod_level * 0.01);

        if (dist < threshold) { hit = true; break; }
        let step_multiplier = 1.0 + (lod_level * 0.3);
                t += dist * step_multiplier;

    }

    if (!hit) { discard; }

    let normal = calc_normal(p, lod_level);
    let slope = dot(normal, vec3<f32>(0.0, 1.0, 0.0));
    let height = p.y;
    let n = triplanar_fbm(p, normal, lod_level);

    var albedo = mix(COL_ROCK_DARK, COL_ROCK_LIGHT, n * 0.5 + 0.5);

    let grass_mask = smoothstep(0.7, 0.95, slope) * smoothstep(80.0, 20.0, height + n * 20.0);
    albedo = mix(albedo, COL_GRASS, grass_mask);

    let snow_mask = smoothstep(120.0, 180.0, height + n * 20.0) * smoothstep(0.3, 0.8, slope + n * 0.2);
    albedo = mix(albedo, COL_SNOW, snow_mask);

    let sun_dir = normalize(vec3<f32>(-0.5, 0.8, -0.4));
    let diff = max(dot(normal, sun_dir), 0.0);
    let ambient = vec3<f32>(0.1, 0.15, 0.2);
    let light = ambient + vec3<f32>(1.0, 0.95, 0.8) * diff;

    var color = albedo * light;

    let view_vec = normalize(p - view.world_position);
    let sky = sky_color(view_vec);
    let clouds = mix(sky, vec3<f32>(1.0, 0.98, 1.0), 0.5 * cloud_mask(p + vec3<f32>(0.0, 200.0, 0.0)));
    let sky_factor = smoothstep(0.0, 0.2, normal.y);
    color = mix(clouds, color, sky_factor);

    let fog_density = 0.002;
    let fog_dist = t*0.05;
    let fog_factor = 1.0 / exp(pow(fog_dist * fog_density, 2.0));
    color = mix(vec3<f32>(0.03, 0.03, 0.03), color, clamp(fog_factor, 0.0, 1.0));

    let clip_pos = view.clip_from_world * vec4<f32>(p, 1.0);
    let depth_out = clip_pos.z / clip_pos.w;

    var out: FragmentOutput;
    out.color = vec4<f32>(aces_tonemap(color), 1.0);
    out.depth = depth_out;
    return out;
}