#import bevy_pbr::{
    mesh_view_bindings::view,
    mesh_functions::{get_world_from_local, mesh_position_local_to_world},
}

struct TerrainMaterial {
    chunk_data: vec4<f32>,
};
@group(3) @binding(0) var<uniform> material: TerrainMaterial;

const K_SUN_DIR: vec3<f32> = vec3<f32>(-0.624695, 0.468521, -0.624695);
const MAX_TREE_HEIGHT: f32 = 4.8;
const MAX_SHADOW_STEPS: i32 = 8;
const MAX_TERRAIN_STEPS: i32 = 128;
const MAX_TREE_STEPS: i32 = 32;
const V_FOG: vec3<f32> = vec3<f32>(1.0, 1.5, 4.0);
const COL_FOG: vec3<f32> = vec3<f32>(0.55, 0.55, 0.58);
const LIGHT_SCALE: f32 = 0.2;
const TREE_LIGHT_SCALE: f32 = 1.0;
const TERRAIN_RISE: f32 = 20.0;
const TERRAIN_MULT: f32 = 90.0;
const TERRAIN_OCT: i32 = 9;
const COL_TREE_MAIN: vec3<f32> = vec3<f32>(0.18, 0.15, 0.06);
const COL_TREE_SHADE: vec3<f32> = vec3<f32>(0.14, 0.11, 0.06);

struct VertexInput {
    @location(0) position: vec3<f32>,
    @builtin(instance_index) instance_index: u32,
};

struct VertexOutput {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) world_pos: vec3<f32>,
};

fn vertex_occlusion_test(ray_origin: vec3<f32>, vertex_pos: vec3<f32>) -> bool {
    let ray_dir = normalize(vertex_pos - ray_origin);
    let dist = length(vertex_pos - ray_origin);

    // Skip test for nearby vertices
    if (dist < 400.0) { return false; }

    // Sample terrain at a few points along the ray
    let num_samples = 3;
    let step_size = dist / f32(num_samples + 1);

    for (var i = 1; i <= num_samples; i++) {
        let t = step_size * f32(i);
        let p = ray_origin + ray_dir * t;
        let terrain_h = map_terrain_height(p.xz, 2);
        // If ANY point is visible (above terrain), not occluded
        if (p.y >= terrain_h - 5.0) {
            return false;
        }
    }
    // All samples were below terrain - occluded
    return true;
}

@vertex
fn vertex(in: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    let local_pos = vec4<f32>(in.position, 1.0);
    let model = get_world_from_local(in.instance_index);
    let world_pos = mesh_position_local_to_world(model, local_pos);
    if (vertex_occlusion_test(view.world_position, world_pos.xyz)) {
        out.clip_position = vec4<f32>(0.0, 0.0, -1.0, 0.0);
        out.world_pos = vec3<f32>(0.0);
        return out;
    }
    out.clip_position = view.clip_from_world * vec4<f32>(world_pos.xyz, 1.0);
    out.world_pos = world_pos.xyz;
    return out;
}

fn extract_frustum_planes(view_proj: mat4x4<f32>) -> array<vec4<f32>, 6> {
    var planes: array<vec4<f32>, 6>;
    planes[0] = vec4<f32>(view_proj[0][3] + view_proj[0][0], view_proj[1][3] + view_proj[1][0], view_proj[2][3] + view_proj[2][0], view_proj[3][3] + view_proj[3][0]);
    planes[1] = vec4<f32>(view_proj[0][3] - view_proj[0][0], view_proj[1][3] - view_proj[1][0], view_proj[2][3] - view_proj[2][0], view_proj[3][3] - view_proj[3][0]);
    planes[2] = vec4<f32>(view_proj[0][3] + view_proj[0][1], view_proj[1][3] + view_proj[1][1], view_proj[2][3] + view_proj[2][1], view_proj[3][3] + view_proj[3][1]);
    planes[3] = vec4<f32>(view_proj[0][3] - view_proj[0][1], view_proj[1][3] - view_proj[1][1], view_proj[2][3] - view_proj[2][1], view_proj[3][3] - view_proj[3][1]);
    planes[4] = vec4<f32>(view_proj[0][3] + view_proj[0][2], view_proj[1][3] + view_proj[1][2], view_proj[2][3] + view_proj[2][2], view_proj[3][3] + view_proj[3][2]);
    planes[5] = vec4<f32>(view_proj[0][3] - view_proj[0][2], view_proj[1][3] - view_proj[1][2], view_proj[2][3] - view_proj[2][2], view_proj[3][3] - view_proj[3][2]);

    for (var i = 0; i < 6; i++) {
        let len_sq = dot(planes[i].xyz, planes[i].xyz);
        if (len_sq > 0.000001) {
            planes[i] = planes[i] * inverseSqrt(len_sq);
        }
    }
    return planes;
}

fn should_cull_vertex(world_pos: vec3<f32>) -> bool {
    let planes = extract_frustum_planes(view.clip_from_world);
    for (var i = 0; i < 6; i++) {
        if (dot(planes[i].xyz, world_pos) + planes[i].w < -5.0) { return true; }
    }
    return false;
}

fn hash1(n: f32) -> f32 { return fract(n * 17.0 * fract(n * 0.3183099)); }
fn hash2(p: vec2<f32>) -> vec2<f32> {
    let k = vec2<f32>(0.3183099, 0.3678794);
    let n = 111.0 * p.x + 113.0 * p.y;
    return fract(n * fract(k * n));
}

fn sd_ellipsoid_y(p: vec3<f32>, r: vec2<f32>) -> f32 {
    let rr = vec3<f32>(r.x, r.y, r.x);
    let rr2 = rr * rr;
    let k0 = length(p / rr);
    let k1 = length(p / rr2);
    return k0 * (k0 - 1.0) / k1;
}

fn noised(x: vec3<f32>) -> vec4<f32> {
    let p = floor(x);
    let w = fract(x);
    let u = w * w * w * (w * (w * 6.0 - 15.0) + 10.0);
    let du = 30.0 * w * w * (w * (w - 2.0) + 1.0);
    let n = p.x + 317.0 * p.y + 157.0 * p.z;
    let a = hash1(n + 0.0); let b = hash1(n + 1.0);
    let c = hash1(n + 317.0); let d = hash1(n + 318.0);
    let e = hash1(n + 157.0); let f = hash1(n + 158.0);
    let g = hash1(n + 474.0); let h = hash1(n + 475.0);
    let k0 = a; let k1 = b - a; let k2 = c - a; let k3 = e - a;
    let k4 = a - b - c + d; let k5 = a - c - e + g;
    let k6 = a - b - e + f; let k7 = -a + b + c - d + e - f - g + h;
    let val = -1.0 + 2.0 * (k0 + k1 * u.x + k2 * u.y + k3 * u.z + k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x + k7 * u.x * u.y * u.z);
    let der = 2.0 * du * vec3<f32>(k1 + k4 * u.y + k6 * u.z + k7 * u.y * u.z, k2 + k5 * u.z + k4 * u.x + k7 * u.z * u.x, k3 + k6 * u.x + k5 * u.y + k7 * u.x * u.y);
    return vec4<f32>(val, der);
}

fn noise(x: vec2<f32>) -> f32 {
    let p = floor(x);
    let w = fract(x);
    let u = w * w * (3.0 - 2.0 * w);
    let a = hash1(p.x + 317.0 * p.y);
    let b = hash1(p.x + 1.0 + 317.0 * p.y);
    let c = hash1(p.x + 317.0 * (p.y + 1.0));
    let d = hash1(p.x + 1.0 + 317.0 * (p.y + 1.0));
    return -1.0 + 2.0 * (a + (b - a) * u.x + (c - a) * u.y + (a - b - c + d) * u.x * u.y);
}

fn noise_3d(x: vec3<f32>) -> f32 {
    let p = floor(x);
    let w = fract(x);
    let u = w * w * (3.0 - 2.0 * w);
    let n = p.x + 317.0 * p.y + 157.0 * p.z;
    let a = hash1(n + 0.0); let b = hash1(n + 1.0);
    let c = hash1(n + 317.0); let d = hash1(n + 318.0);
    let e = hash1(n + 157.0); let f = hash1(n + 158.0);
    let g = hash1(n + 474.0); let h = hash1(n + 475.0);
    let k0 = a; let k1 = b - a; let k2 = c - a; let k3 = e - a;
    let k4 = a - b - c + d; let k5 = a - c - e + g;
    let k6 = a - b - e + f; let k7 = -a + b + c - d + e - f - g + h;
    return -1.0 + 2.0 * (k0 + k1 * u.x + k2 * u.y + k3 * u.z + k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x + k7 * u.x * u.y * u.z);
}

fn fbm_4(x_in: vec2<f32>) -> f32 {
    var x = x_in; var f = 1.9; var s = 0.55; var a = 0.0; var b = 0.5;
    let m2 = mat2x2<f32>(0.8, -0.6, 0.6, 0.8);
    for (var i = 0; i < 4; i++) { a += b * noise(x); b *= s; x = f * m2 * x; }
    return a;
}

fn fbm_4_3d(x_in: vec3<f32>) -> f32 {
    var x = x_in; var f = 2.0; var s = 0.5; var a = 0.0; var b = 0.5;
    let m3 = mat3x3<f32>(0.00, 0.80, 0.60, -0.80, 0.36, -0.48, -0.60, -0.48, 0.64);
    for (var i = 0; i < 2; i++) { a += b * noise_3d(x); b *= s; x = f * m3 * x; }
    return a;
}

fn fbmd_adaptive(x_in: vec3<f32>, t: f32) -> vec4<f32> {
    var x = x_in; var f = 1.92; var s = 0.5; var a = 0.0; var b = 0.5;
    var d = vec3<f32>(0.0); var m = mat3x3<f32>(1.0,0.0,0.0, 0.0,1.0,0.0, 0.0,0.0,1.0);
    let m3 = mat3x3<f32>(0.00, 0.80, 0.60, -0.80, 0.36, -0.48, -0.60, -0.48, 0.64);
    let m3i = mat3x3<f32>(0.00, -0.80, -0.60, 0.80, 0.36, -0.48, 0.60, -0.48, 0.64);

    let iters = select(7, select(5, 3, t > 200.0), t > 100.0);

    for (var i = 0; i < iters; i++) {
        let n = noised(x); a += b * n.x; d += b * m * n.yzw; b *= s; x = f * m3 * x; m = f * m3i * m;
    }
    return vec4<f32>(a, d);
}

fn fbm_9(x_in: vec2<f32>, iters: i32) -> f32 {
    var x = x_in; var f = 1.9; var s = 0.55; var a = 0.0; var b = 0.5;
    let m2 = mat2x2<f32>(0.80, 0.60, -0.60, 0.80);
    for (var i = 0; i < iters; i++) { a += b * noise(x); b *= s; x = f * m2 * x; }
    return a;
}

fn map_terrain_height(p: vec2<f32>, lod: i32) -> f32 {
    var e_raw = 0.0;
    let p_scaled = p / 100.0 + vec2<f32>(1.0, -2.0);
    let iters: i32 = TERRAIN_OCT - lod;
    e_raw = fbm_9(p_scaled, iters);

    var e = TERRAIN_MULT * e_raw + TERRAIN_RISE;
    e += 4.5 * smoothstep(27.0, 300.0, e);
    return e;
}

fn map_terrain_height_scaled(s: vec2<f32>, lod: i32) -> f32 {
    var e_raw = 0.0;
    let iters: i32 = TERRAIN_OCT - lod;
    e_raw = fbm_9(s, iters);

    var e = 30.0 * e_raw + 20.0;
    e += 4.5 * smoothstep(27.0, 30.0, e);
    return e;
}

fn calc_terrain_normal(pos: vec2<f32>, lod: i32) -> vec3<f32> {
    let s = pos / 20.0 + vec2<f32>(1.0, -2.0);
    let e_s = 0.1;

    let h_xm = map_terrain_height_scaled(s - vec2<f32>(e_s, 0.0), lod);
    let h_xp = map_terrain_height_scaled(s + vec2<f32>(e_s, 0.0), lod);
    let h_zm = map_terrain_height_scaled(s - vec2<f32>(0.0, e_s), lod);
    let h_zp = map_terrain_height_scaled(s + vec2<f32>(0.0, e_s), lod);

    let dx = h_xm - h_xp;
    let dz = h_zm - h_zp;
    let ex_world = 2.0 * (e_s * 20.0);

    var g = vec3<f32>(dx, ex_world, dz);
    return g * inverseSqrt(dot(g, g));
}

fn map_trees(p_in: vec3<f32>, rt: f32) -> vec4<f32> {
    var p = p_in;
    let base = map_terrain_height(p.xz, 0);

    let rel_y = p.y - base;
    if (rel_y > 12.0 || rel_y < -1.0) {
        return vec4<f32>(20.0, 0.0, 0.0, 0.0);
    }

    let bb = fbm_4(p.xz * 0.15);
    var d = 20.0;
    var mat_id = 0.0;
    var hei_factor = 1.0;
    var oDis = 0.0;
    let cell_size = 3.0;
    let inv_cell = 1.0 / cell_size;
    let pxz_scaled = p.xz * inv_cell;
    let n = floor(pxz_scaled);
    let f = fract(pxz_scaled);

    let width_scale = select(1.0, 0.5, bb < 0.0);
    let height_scale = select(0.7, 1.0, bb < 0.0);
    let mat_offset = select(0.0, 0.5, bb > 0.0);

    for (var j = -1; j <= 1; j++) {
        for (var i = -1; i <= 1; i++) {
            let g = vec2<f32>(f32(i), f32(j));
            let r = g - f;

            let cell_dist_sq = dot(r, r);
            if (cell_dist_sq > 4.0) { continue; }

            let cell = n + g;
            let o = hash2(cell);
            let v = hash2(cell + vec2<f32>(13.1, 71.7));

            let tree_pos_xz = (cell + o) * cell_size;
            let tree_root_y = map_terrain_height(tree_pos_xz, 2);

            if (tree_root_y < 5.0 || tree_root_y > 35.0) { continue; }

            var height = MAX_TREE_HEIGHT * (0.4 + 0.8 * v.x) * height_scale;
            var width = (0.5 + 0.2 * v.x + 0.3 * v.y) * width_scale;

            let r_world = (r + o) * cell_size;
            let q = vec3<f32>(r_world.x, p.y - tree_root_y - height * 0.5, r_world.y);

            let k = sd_ellipsoid_y(q, vec2<f32>(width, 0.5 * height));

            if (k < d) {
                d = k;
                mat_id = 0.5 * hash1(cell.x + cell.y * 111.0) + mat_offset;
                hei_factor = (p.y - tree_root_y) / height;
                hei_factor *= 0.5 + 0.5 * length(q) / width;
            }
        }
    }

    if (rt < 400.0 && d < 2.0) {
        let p_distort = vec3<f32>(p.x % 100.0, p.z % 100.0, p.y % 100.0 - 6.0);
        var s = fbm_4_3d(p_distort * 10.0);
        s = s * s;
        let att = 1.0 - smoothstep(10.0, 400.0, rt);
        d += 1.5 * s * att;
        oDis = s * att;
    }

    return vec4<f32>(d, mat_id, hei_factor, oDis);
}

fn calc_shadow(ro: vec3<f32>, rd: vec3<f32>, nor: vec3<f32>, lod: i32) -> f32 {
    if (dot(nor, rd) < 0.1) { return 0.3; }

    let max_steps = select(
        select(
            select(2, 4, lod < 3),
            6,
            lod < 2
        ),
        MAX_SHADOW_STEPS,
        lod < 1
    );

    var res = 1.0; var t = 0.2;
    for (var i = 0; i < MAX_SHADOW_STEPS; i++) {
        if (i >= max_steps) { break; }
        let pos = ro + rd * t;
        let h = pos.y - map_terrain_height(pos.xz, lod);
        res = min(res, 16.0 * h / t);
        if (res < 0.01) { break; }
        t += clamp(h, 0.5, 8.0);
    }
    return clamp(res, 0.05, 1.0);
}

fn apply_fog(col: vec3<f32>, t: f32) -> vec3<f32> {
    let s = -t * 0.0005;
    let ext = exp(vec3<f32>(s, 1.5 * s, 4.0 * s));
    return col * ext + (1.0 - ext) * COL_FOG;
}

fn ray_box_intersection(ro: vec3<f32>, inv_rd: vec3<f32>, box_min: vec3<f32>, box_max: vec3<f32>) -> vec2<f32> {
    let t0 = (box_min - ro) * inv_rd; let t1 = (box_max - ro) * inv_rd;
    let tmin = min(t0, t1); let tmax = max(t0, t1);
    return vec2<f32>(max(max(tmin.x, tmin.y), tmin.z), min(min(tmax.x, tmax.y), tmax.z));
}

fn occlusion_test(ray_origin: vec3<f32>, ray_dir: vec3<f32>, t_max: f32) -> bool {
    let num_samples = 4;
    let step_size = t_max / f32(num_samples);

    for (var i = 1; i < num_samples; i++) {
        let t = step_size * f32(i);
        let p = ray_origin + ray_dir * t;
        let terrain_h = map_terrain_height(p.xz, 4);
        if (p.y < terrain_h) {
            return true;
        }
    }
    return false;
}

struct FragmentOutput {
    @location(0) color: vec4<f32>,
    @builtin(frag_depth) depth: f32,
};

@fragment
fn fragment(in: VertexOutput) -> FragmentOutput {
    if should_cull_vertex(in.world_pos) { discard; }

    let ray_origin = view.world_position;
    let rd_tmp = in.world_pos - ray_origin;
    let rd_inv = inverseSqrt(dot(rd_tmp, rd_tmp));
    let ray_dir = rd_tmp * rd_inv;
    let chunk_pos = material.chunk_data.xyz;
    let chunk_size = material.chunk_data.w;

    let lod_val = clamp(i32(chunk_size / 100.0), 0, 8);

    let box_min = chunk_pos - vec3<f32>(chunk_size * 0.5);
    let box_max = chunk_pos + vec3<f32>(chunk_size * 0.5);
    let hits = ray_box_intersection(ray_origin, 1.0 / ray_dir, box_min, box_max);

    let t_enter = max(1.0, hits.x);
    let t_exit = hits.y;
    if (t_enter > t_exit) { discard; }
    if (t_enter > 50.0 && occlusion_test(ray_origin, ray_dir, t_enter)) {
        discard;
    }
    var t = t_enter;
    var hit_obj = 0;
    var p = vec3<f32>(0.0);
    var tree_info = vec4<f32>(0.0);
    var t_terr = -1.0;

    var t_prev = t;
    var d_prev = 1e10;
    var found_bracket = false;

    for (var i = 0; i < MAX_TERRAIN_STEPS; i++) {
        if (t > t_exit) { break; }
        p = ray_origin + ray_dir * t;
        let d = p.y - map_terrain_height(p.xz, lod_val);

        if (d < 0.0 && d_prev >= 0.0) {
            found_bracket = true;
            break;
        }

        if (d < 0.002 * t) {
            t_terr = t;
            hit_obj = 1;
            break;
        }

        t_prev = t;
        d_prev = d;
        t += max(d * 0.6, 0.5);
    }

    if (found_bracket) {
        var t_lo = t_prev;
        var t_hi = t;

        for (var j = 0; j < 8; j++) {
            let t_mid = 0.5 * (t_lo + t_hi);
            let p_mid = ray_origin + ray_dir * t_mid;
            let d_mid = p_mid.y - map_terrain_height(p_mid.xz, lod_val);

            if (d_mid < 0.0) { t_hi = t_mid; } else { t_lo = t_mid; }
        }

        t = 0.5 * (t_lo + t_hi);
        p = ray_origin + ray_dir * t;
        t_terr = t;
        hit_obj = 1;
    }

    if (lod_val < 0) {
        let t_max_tree = select(t_exit, t_terr, t_terr > 0.0);
        var t_tree = t_enter;
        var t_tree_prev = t_tree;
        var d_tree_prev = 1e10;
        var found_tree_bracket = false;

        for (var i = 0; i < MAX_TREE_STEPS; i++) {
            if (t_tree > t_max_tree) { break; }
            let pt = ray_origin + ray_dir * t_tree;
            let d_tree_vec = map_trees(pt, t_tree);
            let d_tree = d_tree_vec.x;

            if (d_tree < 0.0 && d_tree_prev >= 0.0) {
                found_tree_bracket = true;
                tree_info = d_tree_vec;
                break;
            }

            if (d_tree < 0.002 * t_tree) {
                t = t_tree; hit_obj = 2; tree_info = d_tree_vec; p = pt; break;
            }

            t_tree_prev = t_tree;
            d_tree_prev = d_tree;
            t_tree += max(d_tree, 0.1);
        }

        if (found_tree_bracket) {
            var t_lo = t_tree_prev;
            var t_hi = t_tree;

            for (var j = 0; j < 6; j++) {
                let t_mid = 0.5 * (t_lo + t_hi);
                let p_mid = ray_origin + ray_dir * t_mid;
                let d_mid = map_trees(p_mid, t_mid).x;

                if (d_mid < 0.0) { t_hi = t_mid; } else { t_lo = t_mid; }
            }

            t = 0.5 * (t_lo + t_hi);
            p = ray_origin + ray_dir * t;
            tree_info = map_trees(p, t);
            hit_obj = 2;
        }
    }

    if (hit_obj == 0) { discard; }

    var col = vec3<f32>(0.0);
    var nor = vec3<f32>(0.0);
    let tnor = calc_terrain_normal(p.xz, lod_val);

    let sun_dot_tnor = dot(tnor, K_SUN_DIR);

    if (hit_obj == 1) {
        if (t < 100.0) {
            let noise_det = fbmd_adaptive((p - vec3<f32>(0.0, 600.0, 0.0)) * 0.15, t).yzw;
            let n_tmp = tnor + 0.8 * (1.0 - abs(tnor.y)) * 0.8 * noise_det;
            nor = n_tmp * inverseSqrt(dot(n_tmp, n_tmp));
        } else if (t < 400.0) {
            let noise_det = fbmd_adaptive((p - vec3<f32>(0.0, 600.0, 0.0)) * 0.15, t).yzw;
            let n_tmp = tnor + 0.4 * (1.0 - abs(tnor.y)) * 0.4 * noise_det;
            nor = n_tmp * inverseSqrt(dot(n_tmp, n_tmp));
        } else {
            nor = tnor;
        }

        var sha = 1.0;
        if (t > 8000.0) {
            sha = 0.7;
        } else{
            sha = calc_shadow(p + vec3<f32>(0.0, 0.1, 0.0), K_SUN_DIR, nor, lod_val);
        }

        let h = p.y;
        let slope = 1.0 - clamp(nor.y, 0.0, 1.0);
        let rock_col = vec3<f32>(0.14, 0.10, 0.08);
        let grass_col = COL_TREE_MAIN;
        let dirt_col = COL_TREE_SHADE;
        let snow_col = vec3<f32>(0.92, 0.94, 0.96);

        let grass_factor = 1.0 - smoothstep(10.0, 40.0, h);
        let slope_rock = smoothstep(0.2, 0.6, slope);

        let height_mix = mix(dirt_col, grass_col, grass_factor);
        var base_col = mix(height_mix, rock_col, slope_rock);

        let snow_line = 35.0;
        let snow_full = 50.0;
        let snow_amt = smoothstep(snow_line, snow_full, h);
        let snow_slope_mask = smoothstep(0.0, 0.7, nor.y);
        base_col = mix(base_col, snow_col, snow_amt * snow_slope_mask);

        let dif = clamp(dot(nor, K_SUN_DIR), 0.0, 1.0) * sha * 1.5;
        let dom = clamp(0.5 + 0.5 * nor.y, 0.0, 1.0);
        let bac = clamp(dot(normalize(vec3<f32>(-K_SUN_DIR.x, 0.0, -K_SUN_DIR.z)), nor), 0.0, 1.0);

        var lin = vec3<f32>(0.0);
        lin += 8.5 * vec3<f32>(1.0, 0.9, 0.8) * dif;
        lin += 0.2 * vec3<f32>(0.7, 0.9, 1.5) * dom;
        lin += 0.27 * vec3<f32>(1.1, 1.0, 0.9) * bac;
        lin *= LIGHT_SCALE;
        col = base_col * lin;
    } else {
        let e = 0.02;
        let d_center = tree_info.x;
        let d_px = map_trees(p + vec3<f32>(e, 0.0, 0.0), t).x;
        let d_py = map_trees(p + vec3<f32>(0.0, e, 0.0), t).x;
        let d_pz = map_trees(p + vec3<f32>(0.0, 0.0, e), t).x;
        let gn_tmp = vec3<f32>(d_px - d_center, d_py - d_center, d_pz - d_center);
        let gnor = gn_tmp * inverseSqrt(dot(gn_tmp, gn_tmp));

        let n2_tmp = gnor + 1.5 * tnor;
        nor = n2_tmp * inverseSqrt(dot(n2_tmp, n2_tmp));

        var sha = 1.0;
        if (lod_val < 2) {
            sha = calc_shadow(p + vec3<f32>(0.0, 0.1, 0.0), K_SUN_DIR, nor, lod_val);
        }

        let mat_id = tree_info.y;
        let hei_factor = tree_info.z;
        let displa = tree_info.w;
        let c = 1.0 - 2.0 * displa;
        let c2 = c * c;
        let occ = clamp(hei_factor, 0.0, 1.0) * (c2 * c);

        let dif = clamp(0.1 + 0.9 * dot(nor, K_SUN_DIR), 0.0, 1.0) * sha;

        var a_trans = clamp(0.5 + 0.5 * sun_dot_tnor, 0.0, 1.0);
        a_trans = a_trans * a_trans * occ * 0.16;
        let tree_light_factor = dif + a_trans;

        let dom = clamp(0.5 + 0.5 * nor.y, 0.0, 1.0);
        let bac = clamp(0.5 + 0.5 * dot(normalize(vec3<f32>(-K_SUN_DIR.x, 0.0, -K_SUN_DIR.z)), nor), 0.0, 1.0);
        let fre = clamp(1.0 + dot(nor, ray_dir), 0.0, 1.0) * 0.1;
        let fre2 = fre * fre;
        let fre5 = fre2 * fre2 * fre;

        var lin = vec3<f32>(0.0);
        lin += 1.0 * vec3<f32>(1.2, 1.0, 0.7) * tree_light_factor * occ;
        lin += 0.55 * vec3<f32>(0.6, 1.0, 1.0) * dom * occ;
        lin += 0.07 * vec3<f32>(1.0, 1.0, 0.9) * bac * occ;
        lin += 1.10 * vec3<f32>(0.9, 1.0, 0.8) * fre5 * occ;
        lin *= TREE_LIGHT_SCALE;

        var t_col = COL_TREE_MAIN;
        let mat_mix = smoothstep(0.2, 0.9, fract(2.0 * mat_id));
        t_col = mix(t_col, COL_TREE_SHADE, mat_mix);
        if (mat_id < 0.5) { t_col *= 0.95; }

        col = t_col * lin;
        let refl = reflect(ray_dir, nor) * 0.33;
        let d = clamp(dot(refl, K_SUN_DIR), 0.0, 1.0);
        let d2 = d * d; let d4 = d2 * d2; let d8 = d4 * d4;
        let spe = 3.0 * (d8 * d) * (0.05 + 0.95 * fre5);
        col += spe * dif * vec3<f32>(1.0, 1.1, 1.5);
    }

    col = apply_fog(col, t * 0.6);
    col = pow(clamp(col * 1.1 - 0.02, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(0.4545));
    col = col * col * (3.0 - 2.0 * col);
    col = pow(col, vec3<f32>(1.0, 0.92, 1.0));
    col *= vec3<f32>(1.02, 0.99, 0.9);

    var out: FragmentOutput;
    out.color = vec4<f32>(col, 1.0);
    let clip = view.clip_from_world * vec4<f32>(p, 1.0);
    out.depth = clip.z / clip.w;
    return out;
}
