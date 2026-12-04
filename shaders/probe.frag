// A 4-quadrant probe for texture orientation. Impeller's GLES backend reads
// image samplers bottom-up (or mirrored) on some devices, which turns the
// liquid glass backdrop upside down. Rendering a known swatch through the same
// sampler path and reading one pixel tells us what to compensate.
#version 460 core
#include <flutter/runtime_effect.glsl>

uniform vec2 uSize;
uniform sampler2D uTex;

out vec4 fragColor;

void main() {
  vec4 c = texture(uTex, FlutterFragCoord().xy / uSize);
  fragColor = c;
}
