// The block of the irradiance probes in the std140 layout that ProbeBlock
// writes. A host's program declares it with this file, thus the probes work
// without the other blocks of the renderer.
uniform Probes {
  // xyz the place of the first probe, w the spacing of the probes
  vec4 probeOrigin;
  // xyz the probe counts, w the tiles per row of the atlases
  vec4 probeCounts;
  // xy the texel size of the irradiance atlas, zw the one of the distance
  // atlas
  vec4 atlas;
  // x the first probe of this frame in the list, y the probes of this
  // frame, z the probes in the list, w the rays per probe
  vec4 trace;
  // The rows of the rotation of this frame's rays
  vec4 rayRotation[3];
  // xyz the corner of the voxel grid, w the side of a cell
  vec4 voxelOrigin;
  // xyz the cell counts, w the longest distance that a probe records
  vec4 voxelCounts;
  // x the hysteresis, y the bounce factor, z the normal bias and w the view
  // bias of a probe read, both in shares of the spacing
  vec4 probeParams;
  // x the count of the lamps whose light the probes hold
  // (gi_trace_main.glsl), yzw free for the host
  vec4 probeLamps;
} cb4;

#include "Gi/bodies/gi_common.glsl"

mat3 rayRotation() {
  return transpose(mat3(cb4.rayRotation[0].xyz, cb4.rayRotation[1].xyz, cb4.rayRotation[2].xyz));
}
