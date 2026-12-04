#version 460
#extension GL_EXT_samplerless_texture_functions : require
// A pixel stage whose one resource is a texture declared apart, read without a
// sampler.
uniform texture2D source;

out vec4 frag_color;

void main() {
  frag_color = texelFetch(source, ivec2(1, 2), 0);
}
