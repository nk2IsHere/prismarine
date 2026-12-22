// The rays through the voxel copy of the scene. It needs the Probes block.
layout(std430) readonly buffer RawVoxels {
  uint words[];
} voxels;

// Moves along [dir] from [start], both in cells, for at most [most] cells.
// Returns the index of the first marked or solid cell, -2 for a ray that left
// the grid and -1 for one that ended before. [t] is the way so far.
int voxelMarch(vec3 start, vec3 dir, float most, out float t) {
  ivec3 n = ivec3(cb4.voxelCounts.xyz);
  vec3 safeInv = vec3(dir.x == 0.0 ? 1e6 : 1.0 / dir.x, dir.y == 0.0 ? 1e6 : 1.0 / dir.y, dir.z == 0.0 ? 1e6 : 1.0 / dir.z);
  t = 0.0;
  for (int i = 0; i < 384; i++) {
    vec3 p = start + dir * t;
    ivec3 c = ivec3(floor(p));
    if (any(lessThan(c, ivec3(0))) || any(greaterThanEqual(c, n))) return -2;
    int index = c.x + n.x * (c.y + n.y * c.z);
    uint d = voxels.words[index * 2] >> 24;
    if (d == 0u) return index;
    if (d > 1u) {
      t += float(d - 1u);
    } else {
      // To the next cell boundary along the ray.
      vec3 next = (floor(p) + step(vec3(0.0), dir) - p) * safeInv;
      next = mix(next, vec3(1e9), lessThanEqual(abs(dir), vec3(1e-6)));
      t += max(min(next.x, min(next.y, next.z)), 0.0) + 1e-3;
    }
    if (t >= most) return -1;
  }
  return -1;
}

// Whether no cell stands between [from] and the place [most] world units
// along [dir]. A host without shadow maps of its own lights a hit with it.
bool voxelClear(vec3 from, vec3 dir, float most) {
  float t;
  float cell = cb4.voxelOrigin.w;
  return voxelMarch((from - cb4.voxelOrigin.xyz) / cell, dir, most / cell, t) < 0;
}
