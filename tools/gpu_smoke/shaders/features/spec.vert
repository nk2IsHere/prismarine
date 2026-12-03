#version 460
// A quad moved right by the specialization constant shift.
layout(constant_id = 1) const float shift = 0.0;

in vec2 position;

void main() {
  gl_Position = vec4(position.x + shift, position.y, 0.0, 1.0);
}
