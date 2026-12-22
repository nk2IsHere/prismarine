// The body of a program that traces the rays of this frame's probes through
// the voxel copy of the scene. A hit returns the light that leaves the cell
// towards the probe, a miss the sky. Each row of giRays holds the rays of one
// probe, the radiance in rgb and the distance to the hit in alpha, negative
// for a miss.
//
// The program includes probe_block.glsl, declares giProbes, giIrradiance,
// giDistance and the image giRays, includes gi_probes.glsl and gi_voxels.glsl
// and defines the light of its host.
//   vec3 giSky(vec3 d)  the radiance of the sky towards d
//   vec3 giDirect(vec3 p, vec3 n, bool twoSided)  the irradiance of the lights
//       at p on a surface with normal n, or on both of its sides
// With GI_LAMPS it also defines
//   vec3 giLamp(int i, vec3 p, out vec3 towards)  the irradiance of lamp i at
//       p on a surface that faces it
// for lamps that no surface takes as a direct light. The probes then hold
// their light at each surface and their bounces.
void main() {
  int ray = int(gl_GlobalInvocationID.x);
  int row = int(gl_GlobalInvocationID.y);
  int rays = int(cb4.trace.w);
  if (float(row) >= cb4.trace.y) return;
  ivec3 pc = probeGrid();
  int listed = (int(cb4.trace.x) + row) % int(cb4.trace.z);
  int probe = int(texelFetch(giProbes, pc.x * pc.y * pc.z + listed).x);
  vec3 origin = probePosition(probe);
#ifdef GI_LAMPS
  // Two texels for each lamp follow the rays, its light at the probe and the
  // direction towards it.
  int lamp = (ray - rays) >> 1;
  if (ray >= rays && lamp < int(cb4.probeLamps.x)) {
    vec3 towards = vec3(0.0, 1.0, 0.0);
    vec3 light = giLamp(lamp, origin, towards);
    imageStore(giRays, ivec2(ray, row), vec4((ray - rays & 1) == 0 ? light : towards, 0.0));
  }
#endif
  if (ray >= rays) return;
  vec3 dir = rayRotation() * fibonacci(ray, rays);

  float cell = cb4.voxelOrigin.w;
  vec3 start = (origin - cb4.voxelOrigin.xyz) / cell;
  float t;
  int hit = voxelMarch(start, dir, 1e9, t);
  vec4 result;
  if (hit == -2) {
    result = vec4(giSky(dir), -1.0);
  } else if (hit == -1) {
    // Out of steps. The ray counts as a far hit without light.
    result = vec4(0.0, 0.0, 0.0, cb4.voxelCounts.w);
  } else {
    uint w0 = voxels.words[hit * 2];
    uint w1 = voxels.words[hit * 2 + 1];
    uint flags = (w1 >> 16) & 255u;
    float distance = t * cell;
    if ((flags & 2u) != 0u) {
      // Inside a closed part, which no light reaches.
      result = vec4(0.0, 0.0, 0.0, distance * 0.2);
    } else {
      vec3 albedo = vec3(float(w0 & 255u), float((w0 >> 8) & 255u), float((w0 >> 16) & 255u)) / 255.0;
      albedo *= albedo;
      vec2 o = vec2(float(int(w1 << 24) >> 24), float(int(w1 << 16) >> 24)) / 127.0;
      vec3 normal = octDecode(clamp(o, -1.0, 1.0));
      bool twoSided = (flags & 1u) != 0u;
      if (dot(normal, dir) > 0.0) {
        if (twoSided) {
          normal = -normal;
        } else {
          // The back of a surface. The probe sees into a part.
          imageStore(giRays, ivec2(ray, row), vec4(0.0, 0.0, 0.0, distance * 0.2));
          return;
        }
      }
      vec3 p = origin + dir * (distance - 0.5 * cell) + normal * (0.5 * cell);
      vec3 light = giDirect(p, normal, twoSided);
      // The first round of updates has no old light to read.
      if (cb4.probeParams.x > 0.0) {
        light += probeIrradiance(p, normal, -dir).rgb * cb4.probeParams.y;
      }
      // The emission of a cell is a factor of its colour.
      float emits = float(w1 >> 24) / 255.0;
      result = vec4(albedo / PI * light + albedo * (emits * emits * 16.0), distance);
    }
  }
  imageStore(giRays, ivec2(ray, row), result);
}
