#version 460
#extension GL_EXT_samplerless_texture_functions : require
// The pixel stage of fetch.frag with a uniform block that it declares and
// never reads. On Vulkan an engine before release prismarine7 gave the block a
// dynamic uniform buffer in the pipeline's layout. A draw that left the block
// unbound crashed NVIDIA's driver 610 in vkCmdBindDescriptorSets.
uniform texture2D source;

uniform Unused {
  vec4 value;
} unused;

out vec4 frag_color;

void main() {
  frag_color = texelFetch(source, ivec2(1, 2), 0);
}
