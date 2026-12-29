// Copyright 2026 The Tsubasa Authors
// Use of this source code is governed by a GPL-3.0 license.
//
// The tour's sky (tsubasa_tour_sky.mm): air, sun or moon, stars, and heaps of cumulus made of round
// puffs, stippled like the built-in wallpaper. Drawn a pixel a point: the stipple is meant to be seen.
// `front` 1 draws only the nearest clouds, over nothing, for what stands behind them.
#include <metal_stdlib>
using namespace metal;

struct Sky {
  float4 zenith, middle, horizon;     // the air, from the top
  float4 lit, shade, rim;             // the clouds: in the light, out of it, and edges against it
  float4 light;                       // the sun or the moon
  float2 size;                        // in points
  float2 sun;                         // from the bottom left, in heights
  float2 camera;                      // where we've flown to, in heights
  float time, stars, moon, front;
  float rise;                         // how far up the clouds have come (0; 1 covers everything)
  float back;                         // how much the light is behind the clouds
  float warp;                         // flying fast: the clouds stream
  float pad;
};

struct Out {
  float4 at [[position]];
};
vertex Out sky_vertex(uint i [[vertex_id]]) {
  Out o;
  o.at = float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1);
  return o;
}

static float hash(float2 p) {
  float3 q = fract(float3(p.xyx) * 0.1031);
  q += dot(q, q.yzx + 33.33);
  return fract((q.x + q.y) * q.z);
}
static float hash1(float n) { return hash(float2(n, n * 1.7 + 3.1)); }
static float noise1(float x) {
  float i = floor(x), f = fract(x);
  f = f * f * (3 - 2 * f);
  return mix(hash1(i), hash1(i + 1), f);
}
static float noise(float2 p) {
  float2 i = floor(p), f = fract(p);
  f = f * f * (3 - 2 * f);
  return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + 1), f.x), f.y);
}
// Noise with little low frequency in it, so the stipple is even.
static float stipple(float2 p) {
  float h = hash(p);
  float round = hash(p + float2(1, 0)) + hash(p - float2(1, 0)) + hash(p + float2(0, 1)) + hash(p - float2(0, 1));
  return clamp(0.5 + (h - round * 0.25) * 0.72, 0.0, 1.0);
}

// A bank of cloud is heaped of round puffs along its towers: big ones, and small ones round their
// edges. Outside, each keeps its own round edge; inside they melt into one another, so the body is
// soft and only here and there does one stand out.
struct Bank {
  float base, tall, cell, seed;
};
struct Heap {
  float on;
  float2 lean;   // which way the cloud's surface faces there, all its puffs together
  float2 front;  // and the one puff in front
  float body;    // how far in (0 at an edge)
  float under;   // how far below its bank's top, in puffs
};
static float tower(float x, float seed) {
  float a = noise1(x * 1.35 + seed * 17.0), b = noise1(x * 3.1 + seed * 5.0);
  a = smoothstep(0.22, 0.90, a);
  return a * (0.66 + 0.34 * b) + 0.20 * b * b;
}
static Heap heap(float2 q, Bank b, float rough) {
  Heap h = {0, 0, 0, 0, 0};
  float2 lean = 0;
  float weight = 0, order = -10;
  for (int size = 0; size < 3; ++size) {
    float c = b.cell * (size == 0 ? 1.0 : size == 1 ? 0.55 : 0.27);
    int rows = size == 0 ? 4 : size == 1 ? 3 : 2;
    float i0 = floor(q.x / c);
    for (int row = 0; row < rows; ++row) {
      for (int i = -1; i <= 1; ++i) {
        float id = i0 + i, s = b.seed * 31.0 + size * 7.0 + row * 13.0;
        float r1 = hash(float2(id, s)), r2 = hash(float2(id + 0.5, s + 2.0)), r3 = hash(float2(id * 1.3, s + 5.0));
        float cx = (id + 0.5 + (r1 - 0.5) * 0.8) * c;
        // The large hang from the tower's top; the small ride on their upper edges.
        float cy = b.base + b.tall * tower(cx, b.seed) - (size == 0 ? b.cell * (0.10 + 0.78 * row + 0.40 * r2) : b.cell * (0.42 * row + 0.85 * r2 - (size == 1 ? 0.26 : 0.40)));
        float R = c * (0.60 + 0.42 * r3) * (1 + rough * (size == 0 ? 1.0 : 1.8));
        float2 d = (q - float2(cx, cy)) / R;
        float l = dot(d, d);
        if (l >= 1) continue;
        float w = (1 - l) * (1 - l) * (size == 0 ? 1.0 : size == 1 ? 0.55 : 0.30);
        lean += d * w;
        weight += w;
        float o = -cy + (size ? b.cell * 0.25 : 0);
        if (o > order) {
          order = o;
          h.front = d;
        }
        h.on = 1;
      }
    }
  }
  float top = b.base + b.tall * tower(q.x, b.seed);
  h.under = (top - q.y) / b.cell;
  h.lean = weight > 0 ? lean / weight : float2(0);
  h.body = clamp(weight * 0.9, 0.0, 1.0);
  if (h.on < 0.5 && h.under > 1.2) {
    h.on = 1;
    h.body = 1;
  }
  return h;
}

static float3 cloud(constant Sky& u, Bank b, Heap h, float2 p, float2 q, float far, float grain) {
  float2 to = normalize(u.sun - p + float2(0, 0.35));
  to = normalize(float2(to.x, max(to.y, 0.35)));
  float whole = dot(h.lean, to), one = dot(h.front, to);
  float fold = noise(q / b.cell * float2(0.9, 1.3) + b.seed * 9.0) * 0.6 + noise(q / b.cell * float2(2.6, 3.4) + b.seed) * 0.4;
  float deep = smoothstep(-0.4, 4.2, h.under);
  float l = 0.76 + 0.46 * whole + 0.13 * one * (1 - 0.6 * deep) + (fold - 0.5) * 0.74 * smoothstep(0.0, 0.8, h.body) - 0.66 * deep;
  l = clamp(l, 0.0, 1.0);
  // Stippled from tone to tone.
  float tones = 5;
  float even = clamp(floor(l * tones + (grain - 0.5) * 1.6 + 0.5) / tones, 0.0, 1.0);
  float3 c = mix(u.shade.rgb, u.lit.rgb, mix(l, even, 0.6));
  // Its edges against the light: a bright rim, and with the light behind the clouds they burn.
  float edge = smoothstep(0.42, 0.0, h.body) * smoothstep(-0.15, 0.75, dot(normalize(h.lean + 1e-4), to)) * smoothstep(2.6, 0.2, h.under);
  c = mix(c, u.rim.rgb, clamp(edge * mix(0.55, 1.0, u.back) * (0.72 + 0.56 * grain), 0.0, 1.0));
  // Farther banks are in the air's colour, and every bank sinks into haze at its foot.
  c = mix(c, mix(u.horizon.rgb, u.middle.rgb, 0.20), far);
  c = mix(c, mix(u.shade.rgb, u.horizon.rgb, 0.5), smoothstep(1.8, 5.5, h.under) * 0.40);
  // Up through them: there's nothing but bright mist, streaming down past.
  float in = smoothstep(1.2, 4.5, h.under) * smoothstep(0.15, 0.6, u.rise);
  if (in > 0.001) {
    float2 m = float2(p.x * 1.3, p.y * 0.55 + u.rise * 2.6);
    float v = 0, much = 0.5;
    for (int i = 0; i < 4; ++i) {
      v += much * noise(m);
      m = float2(m.x * 1.6 - m.y * 1.2, m.x * 1.2 + m.y * 1.6) + 5.3;
      much *= 0.5;
    }
    float3 mist = mix(mix(u.shade.rgb, u.horizon.rgb, 0.45), mix(u.lit.rgb, u.rim.rgb, 0.35), smoothstep(0.18, 0.80, v + (grain - 0.5) * 0.10));
    c = mix(c, mist, in);
  }
  return c;
}
static float3 lighten(float3 c, float3 light, float much) { return 1 - (1 - c) * (1 - light * clamp(much, 0.0, 1.0)); }

fragment float4 sky_fragment(Out in [[stage_in]], constant Sky& u [[buffer(0)]]) {
  float2 px = float2(in.at.x, u.size.y - in.at.y);
  float H = u.size.y;
  float2 p = px / H;
  float grain = stipple(floor(in.at.xy));
  float wind = u.time * 0.0035;

  float up = u.rise * 1.7;
  // Lower in the middle, where the words and the pages are.
  float aside = smoothstep(0.10, 0.62, abs(p.x - 0.5 * u.size.x / H) / (u.size.x / H) * 1.35);
  float rough = (grain - 0.5) * 0.11;
  // The nearest banks, over everything.
  if (u.front > 0.5) {
    for (int k = 1; k >= 0; --k) {
      Bank b = {k ? -0.045 : -0.030, mix(0.05, 0.15, aside), k ? 0.088 : 0.070, 8.0 + k};
      float2 q = p + float2(u.camera.x * (1.35 + 0.35 * k) + wind * (2.4 + k), -u.camera.y * (1.3 + 0.3 * k) - up * (1.05 + 0.1 * k));
      if (q.y > b.base + b.tall * 1.2 + b.cell * 1.5) continue;
      Heap h = heap(q, b, rough);
      if (h.on > 0.5) return float4(cloud(u, b, h, p, q, 0, grain), 1);
    }
    return 0;
  }

  // The air.
  float y = clamp(p.y + (grain - 0.5) * 0.055 + 0.012 * noise(p * float2(3, 9) + wind), 0.0, 1.0);
  float3 c = mix(u.horizon.rgb, u.middle.rgb, smoothstep(0.08, 0.50, y));
  c = mix(c, u.zenith.rgb, smoothstep(0.38, 1.02, y));

  // The stars, more of them the higher.
  if (u.stars > 0.01) {
    for (int k = 0; k < 2; ++k) {
      float cell = k ? 38 : 21;
      float2 g = (px + u.camera * H * (k ? 0.10 : 0.05)) / cell, id = floor(g);
      float r = hash(id + k * 91.0);
      if (r > (k ? 0.80 : 0.70)) {
        float2 at = 0.2 + 0.6 * float2(hash(id + 7.0), hash(id + 19.0));
        float d = length((g - id - at) * cell);
        float bright = pow(hash(id + 3.0), k ? 2.0 : 4.0);
        float twinkle = 0.72 + 0.28 * sin(u.time * (0.8 + 2.4 * hash(id + 5.0)) + 40 * r);
        float star = smoothstep(k ? 1.5 : 0.95, 0.25, d) * (0.25 + 0.75 * bright) * twinkle;
        c += star * u.stars * smoothstep(0.12, 0.62, p.y) * float3(0.92, 0.95, 1.0);
      }
    }
    // A band of them too fine to tell apart.
    float2 m = float2(p.x * 0.80 + p.y * 0.60, p.y * 0.80 - p.x * 0.40);
    float band = exp(-pow((m.y - 0.20 + 0.10 * noise(m * 1.7)) * 3.6, 2));
    float dust = 0.55 + 0.30 * noise(m * 4.0 + 3.0) + 0.15 * noise(m * 11.0);
    c = lighten(c, mix(float3(0.34, 0.40, 0.95), float3(0.72, 0.50, 0.95), noise(m * 1.9)), band * dust * u.stars * 0.26 * (0.75 + 0.5 * grain) * smoothstep(0.10, 0.55, p.y));
    float fine = hash(floor(in.at.xy) + 5.0);
    c += step(0.9955, fine) * band * u.stars * 0.42 * smoothstep(0.2, 0.6, p.y);
  }

  // The sun, or the moon.
  float2 to = p - u.sun;
  float d = length(to);
  float glow = exp(-d * mix(2.7, 5.5, u.moon)) * mix(0.40, 0.24, u.moon) + exp(-d * 13) * mix(0.55, 0.26, u.moon);
  c = lighten(c, u.light.rgb, glow * u.light.a * (1 + (grain - 0.5) * 0.22));
  float disc = smoothstep(0.0375, 0.0355, d);
  disc *= mix(1.0, smoothstep(0.0335, 0.0362, length(to - float2(-0.0175, 0.0125))), u.moon);
  c = mix(c, mix(u.light.rgb, float3(1), 0.55), disc * u.light.a);

  // Thin high cloud, brushed.
  {
    float2 q = float2(p.x * 1.1 + u.camera.x * 0.10 + wind * 0.6, p.y * 5.2 - p.x * 0.9);
    float v = noise(q * 1.7) * 0.6 + noise(q * 4.3 + 7.0) * 0.28 + noise(q * 11.0) * 0.12;
    float veil = smoothstep(0.60, 0.92, v + (grain - 0.5) * 0.14) * smoothstep(0.30, 0.55, p.y) * smoothstep(0.98, 0.70, p.y);
    c = mix(c, mix(u.lit.rgb, u.horizon.rgb, 0.35), veil * 0.20 * (1 - 0.6 * u.moon));
  }

  // Banks of cumulus, the nearest first: the first that covers a place is what's seen there.
  for (int k = 0; k < 5; ++k) {
    float n = 1 - k / 4.0;  // near 1 … far 0
    Bank b = {mix(0.120, -0.020, n), mix(0.10, 0.40, n) * mix(0.26, 1.0, aside), mix(0.026, 0.078, n), 1.0 + k};
    float2 q = p + float2(u.camera.x * mix(0.16, 0.95, n) + wind * mix(0.5, 1.7, n), -u.camera.y * mix(0.40, 1.1, n) - up * mix(0.62, 1.0, n));
    if (q.y > b.base + b.tall * 1.2 + b.cell * 1.5) continue;
    Heap h = heap(q, b, rough);
    if (h.on > 0.5) {
      c = cloud(u, b, h, p, q, 0.62 * (1 - n) * (1 - n * 0.4), grain);
      break;
    }
  }
  return float4(c, 1);
}
