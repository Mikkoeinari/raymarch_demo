use bevy::{
    prelude::*,
    reflect::TypePath,
    render::render_resource::AsBindGroup,
};
use bevy::input::mouse::MouseMotion;
use bevy::platform::collections::HashMap;
use bevy::shader::ShaderRef;



const LOD_0_DIST: i32 = 8;
const LOD_1_DIST: i32 = 12;
const LOD_2_DIST: i32 = 16;
const LOD_3_DIST: i32 = 24;
const LOD_4_DIST: i32 = 32;




fn main() {
    App::new()
        .add_plugins((DefaultPlugins, MaterialPlugin::<TerrainMaterial>::default()))
        .init_resource::<ChunkMap>()
        .add_systems(Startup, setup)
        .add_systems(Update, (update_camera, update_chunks))
        .run();
}

#[derive(Resource, Default)]
struct ChunkMap {
    chunks: HashMap<(i32, i32, i32, usize), Entity>,
}

#[derive(Asset, TypePath, AsBindGroup, Debug, Clone)]
#[bind_group_data(TerrainMaterialKey)]
struct TerrainMaterial {
    #[uniform(0)]
    chunk_data: Vec4,
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct TerrainMaterialKey;

impl From<&TerrainMaterial> for TerrainMaterialKey {
    fn from(_: &TerrainMaterial) -> Self {
        Self
    }
}

impl Material for TerrainMaterial {
    fn fragment_shader() -> ShaderRef {
        "shaders/terrain.wgsl".into()
    }
    fn vertex_shader() -> ShaderRef {
        "shaders/terrain.wgsl".into()
    }
    fn alpha_mode(&self) -> AlphaMode {
        AlphaMode::Opaque
    }
}

fn setup(
    mut commands: Commands,
) {
    // Camera
    commands.spawn((
        Camera3d::default(),
        Transform::from_xyz(0.0, 300.0, 400.0).looking_at(Vec3::new(0.0, 100.0, 0.0), Vec3::Y),
    ));
}

fn update_chunks(
    mut commands: Commands,
    mut chunk_map: ResMut<ChunkMap>,
    mut meshes: ResMut<Assets<Mesh>>,
    mut materials: ResMut<Assets<TerrainMaterial>>,
    camera_query: Query<&Transform, With<Camera3d>>,
) {

    let camera_transform = match camera_query.single() {
        Ok(t) => t,
        Err(_) => return,
    };

    let cam_pos = camera_transform.translation;

    let lods = vec![
        (100.0, LOD_0_DIST),
        (150.0, LOD_1_DIST),
        (200.0, LOD_2_DIST),
        (300.0, LOD_3_DIST),
        (400.0, LOD_4_DIST),
    ];

    let mut needed = HashMap::new();

    for (lod_idx, (size, radius)) in lods.iter().enumerate() {
        let cx = (cam_pos.x / size).floor() as i32;
        let cz = (cam_pos.z / size).floor() as i32;
        for x in (cx - radius)..=(cx + radius) {
            for z in (cz - radius)..=(cz + radius) {

                if lod_idx > 0 {
                    let world_x = x as f32 * size;
                    let world_z = z as f32 * size;
                    let prev_size = lods[lod_idx - 1].0;
                    let prev_radius = lods[lod_idx - 1].1 as f32;
                    let prev_dist_x = (world_x - cam_pos.x).abs() / prev_size;
                    let prev_dist_z = (world_z - cam_pos.z).abs() / prev_size;


                    if prev_dist_x < prev_radius && prev_dist_z < prev_radius {
                        continue;
                    }
                }

                let y_range = if lod_idx == 0 { -1..=2 } else { -1..=1 };

                for y in y_range {
                     needed.insert((x,y, z, lod_idx), *size);
                }
            }
        }
    }

    chunk_map.chunks.retain(|key, &mut entity| {
        if !needed.contains_key(key) {
            commands.entity(entity).despawn();
            return false;
        }
        true
    });

    let mesh_handle = meshes.add(Cuboid::from_length(1.0));
    for ((x, y, z, lod_idx), size) in needed.iter() {
        if !chunk_map.chunks.contains_key(&(*x, *y, *z, *lod_idx)) {
            let chunk_pos = Vec3::new(
                *x as f32 * *size,
                *y as f32 * *size,
                *z as f32 * *size
            );

            let entity = commands.spawn((
                Mesh3d(mesh_handle.clone()),
                MeshMaterial3d(materials.add(TerrainMaterial {
                    chunk_data: Vec4::new(
                        chunk_pos.x,
                        chunk_pos.y,
                        chunk_pos.z,
                        *size
                    )})),
                Transform::from_translation(chunk_pos).with_scale(Vec3::splat(*size)),
            )).id();
            chunk_map.chunks.insert((*x, *y, *z, *lod_idx), entity);
        }
    }
}

fn update_camera(
    mut camera_query: Query<&mut Transform, With<Camera3d>>,
    time: Res<Time>,
    keys: Res<ButtonInput<KeyCode>>,
    mut mouse_motion_events: MessageReader<MouseMotion>,
) {
    let mut transform = match camera_query.single_mut() {
        Ok(t) => t,
        Err(_) => return,
    };

    let speed = if keys.pressed(KeyCode::ShiftLeft) { 600.0 } else { 100.0 };
    let move_speed = speed * time.delta_secs();

    let forward = transform.forward();
    let right = transform.right();
    let mut proposed = transform.translation;

    if keys.pressed(KeyCode::KeyW) { proposed += forward * move_speed; }
    if keys.pressed(KeyCode::KeyS) { proposed -= forward * move_speed; }
    if keys.pressed(KeyCode::KeyA) { proposed -= right * move_speed; }
    if keys.pressed(KeyCode::KeyD) { proposed += right * move_speed; }
    if keys.pressed(KeyCode::Space) { proposed.y += move_speed; }
    if keys.pressed(KeyCode::ControlLeft) { proposed.y -= move_speed; }

    let mut mouse_delta = Vec2::ZERO;
    for event in mouse_motion_events.read() {
        mouse_delta += event.delta;
    }

    if mouse_delta.length_squared() > 0.0 {
        let sensitivity = 0.003;
        let (mut yaw, mut pitch, _) = transform.rotation.to_euler(EulerRot::YXZ);
        yaw -= mouse_delta.x * sensitivity;
        pitch -= mouse_delta.y * sensitivity;
        pitch = pitch.clamp(-1.5, 1.5);
        transform.rotation = Quat::from_euler(EulerRot::YXZ, yaw, pitch, 0.0);
    }
    transform.translation = proposed;
}