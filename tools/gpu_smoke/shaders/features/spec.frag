#version 460
// Red where the specialization constant red is 1, else green.
layout(constant_id = 0) const float red = 0.0;

out vec4 frag_color;

void main() {
  frag_color = vec4(red, 1.0 - red, 0.0, 1.0);
}
