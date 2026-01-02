#import bevy_pbr::{
    mesh_view_bindings::view,
    mesh_functions::{get_world_from_local, mesh_position_local_to_world},
}

struct SkyMaterial {
    sky_data: vec4<f32>,
};

@group(3) @binding(0) var<uniform> material: SkyMaterial;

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
    // Standard MVP transform, but we will ignore translation in fragment
    // to make it look infinite, while keeping world_pos for direction.
    // Center sky around camera position (material.sky_data.xyz) and push to far plane
    let world_pos = in.position * 1200000000.0 + material.sky_data.xyz;
    out.clip_position = view.clip_from_world * vec4<f32>(world_pos, 1.0);
    // Force far-plane depth so sky draws behind everything
//    out.clip_position.z = out.clip_position.w;
    out.world_pos = world_pos;
    return out;
}

// --- NOISE FUNCTIONS (Ported from IQ) ---
fn hash1(n: f32) -> f32 { return fract(n * 17.0 * fract(n * 0.3183099)); }

fn hash3d(p: vec3<f32>) -> f32 {
    var p3 = fract(p * 0.1031);
    p3 = p3 + dot(p3, p3.yzx + 33.33);
    return fract((p3.x + p3.y) * p3.z);
}

fn noise(x: vec3<f32>) -> f32 {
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

// FBM with derivatives support approximation for clouds
fn fbm_clouds(x_in: vec3<f32>) -> f32 {
    var x = x_in;
    var f = 2.0;
    var s = 0.5;
    var a = 0.0;
    var b = 0.5;
    let m3 = mat3x3<f32>(0.00, 0.80, 0.60, -0.80, 0.36, -0.48, -0.60, -0.48, 0.64);
    for (var i = 0; i < 2; i++) {
        a += b * noise(x);
        b *= s;
        x = f * m3 * x;
    }
    return a;
}

// --- CLOUD LOGIC ---

// Map function that defines the cloud shape
fn map_clouds(p: vec3<f32>) -> vec4<f32> {
    // Cloud layer geometry: A flat layer between Y=600 and Y=1000 roughly
    let height_diff = abs(p.y - 700.0);
    // Basic slab shape with soft edges
    var d = height_diff - 150.0;

    // Add detail noise
    // Animate the noise with time
    let movement = vec3<f32>(material.sky_data.w * 15.0, material.sky_data.w * 5.0, material.sky_data.w * 5.0);
    let noise_val = fbm_clouds((p + movement) * 0.003); // Scale coordinate for large clouds

    // Carve the density
    d += 200.0 * noise_val;

    // Invert d because we want density where d is negative
    // Clamp density
    let dens = clamp(-d * 0.02, 0.0, 1.0);

    return vec4<f32>(dens, 0.0, 0.0, 0.0);
}

fn render_sky_color(rd: vec3<f32>) -> vec3<f32> {
    var col = vec3<f32>(0.42, 0.62, 1.1) - rd.y * 0.4;

    // Sun Glare
    let sun_dir = normalize(vec3<f32>(-0.624695, 0.468521, -0.624695));
    let sun = clamp(dot(sun_dir, rd), 0.0, 1.0);
    col += 0.2 * vec3<f32>(1.0, 0.6, 0.3) * pow(sun, 32.0) *sun;

    return col;
}

// Volumetric March
fn render_clouds(ro: vec3<f32>, rd: vec3<f32>, bg_col: vec3<f32>) -> vec3<f32> {
    var col = bg_col;

    // Intersect the cloud layer (plane intersection approx)
    // Cloud layer is roughly y=500 to y=900
    // We only care if looking up
    if (rd.y < 0.01) { return col; }

    let cloud_bottom = 500.0;
    let cloud_top = 900.0;

    // Distance to enter the cloud layer
    let t_enter = (cloud_bottom - ro.y) / rd.y;
    let t_exit = (cloud_top - ro.y) / rd.y;

    var t = max(0.0, t_enter);
    let t_max = max(0.0, t_exit);

    if (t > t_max) { return col; }

    var sum = vec4<f32>(0.0);

    // Raymarch loop
    for (var i = 0; i < 10; i++) {
        if (sum.a > 0.99 || t > t_max) { break; }

        let p = ro + rd * t;
        let dens_vec = map_clouds(p);
        let dens = dens_vec.x;

        if (dens > 0.001) {
            // Lighting
            let sun_dir = normalize(vec3<f32>(-0.624695, 0.468521, -0.624695));
            // Simple directional derivative for lighting? Or just gradient
            let dif = clamp(dens + 0.2, 0.0, 1.0);

            // Cloud Color (White/Grey) + Sun tint
            var lin = vec3<f32>(0.65, 0.68, 0.7) * 1.0 + vec3<f32>(1.0, 0.6, 0.3) * dif * 0.5;

            // Beer's law alpha
            let alpha = dens * 0.4;
            let cloud_col = vec4<f32>(lin * alpha, alpha);

            // Front-to-back blending
            sum = sum + cloud_col * (1.0 - sum.a);
        }

        // Adaptive stepping: bigger steps if no density
        t += max(3.0, 10.0 * (1.0 - dens));
    }

    // Blend clouds on top of background
    return mix(col, sum.rgb, sum.a);
}

@fragment
fn fragment(in: VertexOutput) -> @location(0) vec4<f32> {
    let rd = normalize(in.world_pos - material.sky_data.xyz);
    let ro = material.sky_data.xyz;

    // 1. Base Sky
    var col = render_sky_color(rd);

    // 2. Clouds
    col = render_clouds(ro, rd, col);

    // 3. Simple Fog integration (fade to horizon color)
    // Matches terrain fog
    let horizon_col = vec3<f32>(0.55, 0.55, 0.58);
    let horizon_mix = pow(1.0 - max(rd.y, 0.0), 8.0);
    col = mix(col, horizon_col, horizon_mix * 0.5);

    // 4. Tonemapping (Must match terrain to look consistent)
    col = pow(clamp(col * 1.1 - 0.02, vec3<f32>(0.0), vec3<f32>(1.0)), vec3<f32>(0.4545));
    col = col * col * (3.0 - 2.0 * col);
    col = pow(col, vec3<f32>(1.0, 0.92, 1.0));
    col *= vec3<f32>(1.02, 0.99, 0.9);

    return vec4<f32>(col, 1.0);
}