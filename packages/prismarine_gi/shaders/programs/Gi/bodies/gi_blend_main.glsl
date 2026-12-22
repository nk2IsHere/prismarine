// Weighs the rays of each probe of this frame into the inner texels of its
// tiles and blends them with the old values. One group of 16 by 16 is one
// probe. The irradiance holds pi times the cosine-weighted mean radiance with
// the share of the sky in alpha. The distance holds the mean distance to a
// hit and its square, weighted towards each texel's direction.
precision highp float;
precision highp int;
layout(local_size_x = 16, local_size_y = 16, local_size_z = 1) in;
#include "Gi/bodies/probe_block.glsl"
#ifndef GI_SAMPLER
#define GI_SAMPLER s5
#endif

uniform textureBuffer giProbes; // t0
uniform texture2D giRays; // t1
uniform sampler s5;
#define giRays_S s5
uniform texture2D giIrradiance; // t2
#define giIrradiance_S s5
uniform texture2D giDistance; // t3
#define giDistance_S s5
layout(rgba16f) uniform writeonly image2D giIrradianceNext;
layout(rgba16f) uniform writeonly image2D giDistanceNext;

void main() {
  int row = int(gl_WorkGroupID.x);
  if (float(row) >= cb4.trace.y) return;
  ivec2 t = ivec2(gl_LocalInvocationID.xy);
  if (any(lessThan(t, ivec2(1))) || any(greaterThan(t, ivec2(14)))) return;
  ivec3 pc = ivec3(cb4.probeCounts.xyz);
  int listed = (int(cb4.trace.x) + row) % int(cb4.trace.z);
  int probe = int(texelFetch(giProbes, pc.x * pc.y * pc.z + listed).x);
  int tiles = int(cb4.probeCounts.w);
  ivec2 tile = ivec2(probe % tiles, probe / tiles);
  bool irradiance = all(lessThanEqual(t, ivec2(6)));
  vec3 di = octDecode((vec2(t - 1) + 0.5) / 6.0 * 2.0 - 1.0);
  vec3 dd = octDecode((vec2(t - 1) + 0.5) / 14.0 * 2.0 - 1.0);
  int rays = int(cb4.trace.w);
  mat3 rotation = rayRotation();
  float far = cb4.voxelCounts.w;
  vec4 sum = vec4(0.0);
  float weights = 0.0;
  vec2 moments = vec2(0.0);
  float distanceWeights = 0.0;
  for (int r = 0; r < rays; r++) {
    vec4 ray = texelFetch(sampler2D(giRays, GI_SAMPLER), ivec2(r, row), 0);
    vec3 d = rotation * fibonacci(r, rays);
    float miss = ray.a < 0.0 ? 1.0 : 0.0;
    if (irradiance) {
      float w = max(dot(di, d), 0.0);
      sum += vec4(ray.rgb, miss) * w;
      weights += w;
    }
    float wd = pow(max(dot(dd, d), 0.0), 50.0);
    float dist = ray.a < 0.0 ? far : min(ray.a, far);
    moments += vec2(dist, dist * dist) * wd;
    distanceWeights += wd;
  }
  float h = cb4.probeParams.x;
  if (irradiance) {
    ivec2 at = tile * 8 + t;
    vec4 now = weights > 0.0 ? vec4(sum.rgb * PI, sum.a) / weights : vec4(0.0);
    // The lamps follow the rays, each with its light and its direction.
    for (int i = 0; i < int(cb4.probeLamps.x); i++) {
      vec3 light = texelFetch(sampler2D(giRays, GI_SAMPLER), ivec2(rays + 2 * i, row), 0).rgb;
      vec3 d = texelFetch(sampler2D(giRays, GI_SAMPLER), ivec2(rays + 2 * i + 1, row), 0).rgb;
      now.rgb += light * max(dot(di, d), 0.0);
    }
    vec4 old = texelFetch(sampler2D(giIrradiance, GI_SAMPLER), at, 0);
    // A first update does not read the old texels, which hold no value yet.
    imageStore(giIrradianceNext, at, h > 0.0 ? mix(now, old, h) : now);
  }
  ivec2 at = tile * 16 + t;
  vec2 now = distanceWeights > 0.0 ? moments / distanceWeights : vec2(far, far * far);
  vec2 old = texelFetch(sampler2D(giDistance, GI_SAMPLER), at, 0).rg;
  imageStore(giDistanceNext, at, vec4(h > 0.0 ? mix(now, old, h) : now, 0.0, 1.0));
}
