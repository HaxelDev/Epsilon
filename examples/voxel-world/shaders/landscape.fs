#version 330

in vec3 worldPosition;
in vec3 worldNormal;

uniform vec4 colDiffuse;
uniform vec3 eyePosition;
uniform vec3 sunDirection;
uniform float time;

out vec4 finalColor;

const vec3 HAZE = vec3(153.0, 201.0, 222.0) / 255.0;

float hash2(vec2 p) {
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

float meadowNoise(vec2 p) {
    vec2 cell = floor(p);
    vec2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = mix(hash2(cell), hash2(cell + vec2(1.0, 0.0)), f.x);
    float b = mix(hash2(cell + vec2(0.0, 1.0)),
                  hash2(cell + vec2(1.0, 1.0)), f.x);
    return mix(a, b, f.y);
}

vec3 grass(vec3 p, float detail) {
    vec2 grid = p.xz + vec2(0.5);
    vec2 cell = floor(grid);
    vec2 pixel = floor(grid * 9.0);
    float meadow = meadowNoise(grid * 0.22);
    float speckle = hash2(pixel);

    // Low-frequency meadow variation, high-frequency pixel texture.
    vec3 base = mix(vec3(0.30, 0.52, 0.29),
                    vec3(0.52, 0.71, 0.36), meadow);
    base *= colDiffuse.rgb * 1.35;
    base *= 0.94 + 0.12 * hash2(cell);

    float breeze = sin(time * 1.25 + cell.x * 0.38 + cell.y * 0.29);
    base *= 1.0 + detail * (0.10 * (speckle - 0.5) + 0.018 * breeze);

    // Small procedurally painted wildflowers: no image assets needed.
    float flowers = hash2(cell + 71.0);
    vec2 tilePixel = floor(fract(grid) * 9.0);
    vec2 d = abs(tilePixel - vec2(4.0));
    if (flowers > 0.952 && d.x + d.y <= 1.0) {
        vec3 petal = flowers > 0.977
            ? vec3(0.96, 0.63, 0.69)
            : vec3(1.0, 0.85, 0.43);
        base = mix(base, petal, detail * 0.85);
    }
    return base;
}

vec3 stone(vec3 p, vec3 n, float detail) {
    // Project the color pattern onto the active cube face. The pattern
    // remains anchored to the voxel instead of moving with the camera.
    vec2 uv = p.xz + vec2(0.5);
    if (abs(n.x) > 0.5) uv = vec2(p.z + 0.5, p.y);
    else if (abs(n.z) > 0.5) uv = vec2(p.x + 0.5, p.y);

    vec2 cell = floor(uv);
    vec2 face = fract(uv);
    vec2 grain = floor(face * 12.0);
    float variation = hash2(grain + cell * 13.0);

    // Stylized natural stone, with delicate darker seams and light edges.
    float edge = min(min(face.x, 1.0 - face.x),
                     min(face.y, 1.0 - face.y));
    float bevel = smoothstep(0.015, 0.085, edge);
    float seam = mix(0.82, 1.0, bevel);
    float layer = 0.97 + 0.06 * hash2(vec2(floor(face.y * 5.0), cell.x));
    float shade = mix(1.0, seam * layer * (0.94 + variation * 0.12), detail);

    vec3 base = colDiffuse.rgb * shade;
    float highlight = (1.0 - smoothstep(0.02, 0.065, 1.0 - face.y))
                    * detail;
    return mix(base, min(base * 1.15 + 0.025, vec3(1.0)), highlight * 0.45);
}

void main() {
    vec3 n = normalize(worldNormal);
    float distanceToEye = length(worldPosition - eyePosition);
    float detail = 1.0 - smoothstep(9.0, 26.0, distanceToEye);

    // The base plane is slightly below y = 0. Everything at or above
    // zero uses the voxel material.
    bool terrain = worldPosition.y < -0.01;
    vec3 base = terrain ? grass(worldPosition, detail)
                        : stone(worldPosition, n, detail);

    float lambert = max(dot(n, normalize(sunDirection)), 0.0);
    float hemisphere = n.y * 0.5 + 0.5;
    vec3 ambient = mix(vec3(0.48, 0.58, 0.72),
                       vec3(0.78, 0.85, 0.91), hemisphere);
    vec3 sunlight = vec3(1.0, 0.89, 0.72) * (0.35 * lambert);
    vec3 shaded = base * (ambient + sunlight);

    // Atmospheric perspective softens distant terrain and the horizon.
    float fog = smoothstep(15.0, 46.0, distanceToEye);
    finalColor = vec4(mix(clamp(shaded, 0.0, 1.0), HAZE, fog), colDiffuse.a);
}
