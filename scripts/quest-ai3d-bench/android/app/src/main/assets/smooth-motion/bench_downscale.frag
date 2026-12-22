#version 300 es
// The decoded frame shrunk to the depth model's input. Output row 0 is the picture's top, so the
// read back rows are top down, as the model wants them. Averages taps x taps bilinear samples.
precision highp float;
uniform sampler2D frame;     // upright in GL's convention (row 0 = bottom)
uniform vec2 footprint;      // one output pixel in frame uv
uniform int taps;
in vec2 uv;
out vec4 color;
void main() {
    vec3 sum = vec3(0.0);
    for (int y = 0; y < taps; y++) {
        for (int x = 0; x < taps; x++) {
            vec2 offset = ((vec2(float(x), float(y)) + 0.5) / float(taps) - 0.5) * footprint;
            sum += textureLod(frame, vec2(uv.x, 1.0 - uv.y) + offset, 0.0).rgb;
        }
    }
    color = vec4(sum / float(taps * taps), 1.0);
}
