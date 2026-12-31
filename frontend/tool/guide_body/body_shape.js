// The see-through body of the exercise guides: its skin, bones and muscles,
// built from simple shapes. No outside model or picture is used.
//
// This is NOT part of the app. Building the body takes seconds, so it is done
// once, by build.py, and the app loads the finished file
// (assets/guide/body.bin). Change something here, then run build.py again.
//
// Body space: standing, in metres, y up, facing +z, the left side at +x.
const GuideBody = (() => {
  const V = (x, y, z) => [x, y, z];
  const add = (a, b, s = 1) => [a[0] + b[0] * s, a[1] + b[1] * s, a[2] + b[2] * s];
  const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
  const mul = (a, s) => [a[0] * s, a[1] * s, a[2] * s];
  const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  const len = a => Math.hypot(a[0], a[1], a[2]);
  const norm = a => mul(a, 1 / (len(a) || 1));
  const lerp = (a, b, t) => a + (b - a) * t;
  const mix = (a, b, t) => [lerp(a[0], b[0], t), lerp(a[1], b[1], t), lerp(a[2], b[2], t)];
  const orth = (v, d) => norm(add(v, d, -dot(v, d)));
  const smooth = (a, b, x) => { const t = Math.min(1, Math.max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t); };
  const flip = p => [-p[0], p[1], p[2]];

  // ---- Bones of the rig -------------------------------------------------
  const PELVIS = 0, CHEST = 1, HEAD = 2, UA = 3, FA = 4, HA = 5, TH = 6, SH = 7, FO = 8, TO = 9;
  const SIDE = 7, COUNT = 17; // the right side's bones are the left's + SIDE
  const UPPER = 0.30, FORE = 0.26, THIGH = 0.43, SHIN = 0.42;
  const S = V(0.185, 1.42, -0.01), D = norm(V(0.35, -0.35, 0.87));
  const POLE = orth(V(0.64, -0.77, 0), D), ASIDE = cross(POLE, D);
  const E = add(S, D, UPPER), W = add(E, D, FORE), DORSAL = orth(V(0, 1, 0), D);
  const H = V(0.09, 0.93, 0), LD = norm(V(0.09, -1, 0));
  const K = add(H, LD, THIGH), A = add(K, LD, SHIN);
  const BALL = add(A, V(0.012, -0.063, 0.13)), HEEL = add(A, V(0, -0.045, -0.045));
  const SPINE = V(0, 1.10, -0.03), NECK = V(0, 1.50, -0.03), MID = V(0, 1.42, -0.01);
  // A point on the arm: how far down it, towards the elbow's tip, and aside.
  const arm = (t, p = 0, q = 0) => add(add(add(S, D, t), POLE, p), ASIDE, q);
  const leg = (t, front = 0, out = 0) => add(add(H, LD, t), V(out, 0, front));

  // ---- Soft shapes, melted together, turned into a surface ---------------
  const cone = (a, b, r1, r2 = r1, k = 0.03) => ({ a, b, r1, r2, k, ba: sub(b, a) });
  const ell = (c, r, k = 0.03, turn = 0, cut = false) => ({ c, r, k, s: Math.sin(turn), o: Math.cos(turn), cut });
  function shape(p, q) {
    if (p.c) {
      let x = q[0] - p.c[0], z = q[2] - p.c[2]; const y = q[1] - p.c[1];
      if (p.s) { const t = x * p.o - z * p.s; z = x * p.s + z * p.o; x = t; }
      const [a, b, c] = p.r, k0 = Math.hypot(x / a, y / b, z / c);
      const k1 = Math.hypot(x / a / a, y / b / b, z / c / c);
      return k1 < 1e-6 ? -Math.min(a, b, c) : (k0 * (k0 - 1)) / k1;
    }
    const x = q[0] - p.a[0], y = q[1] - p.a[1], z = q[2] - p.a[2], b = p.ba;
    const t = Math.min(1, Math.max(0, (x * b[0] + y * b[1] + z * b[2]) / (b[0] * b[0] + b[1] * b[1] + b[2] * b[2] || 1)));
    return Math.hypot(x - b[0] * t, y - b[1] * t, z - b[2] * t) - (p.r1 + (p.r2 - p.r1) * t);
  }
  const melt = (a, b, k) => { const h = Math.max(k - Math.abs(a - b), 0) / k; return Math.min(a, b) - h * h * k * 0.25; };
  function field(prims) {
    return q => {
      let d = 9;
      for (const p of prims) d = p.cut ? -melt(-d, shape(p, q), p.k) : melt(d, shape(p, q), p.k);
      return d;
    };
  }
  // Surface nets: one point in every cell the surface passes through.
  function surface(f, lo, hi, h, fine = true) {
    const n = [0, 1, 2].map(i => Math.ceil((hi[i] - lo[i]) / h) + 1), [nx, ny, nz] = n;
    const g = new Float32Array(nx * ny * nz), B = 4, at = (x, y, z) => x + nx * (y + ny * z);
    for (let z = 0; z < nz; z += B) for (let y = 0; y < ny; y += B) for (let x = 0; x < nx; x += B) {
      const c = f([lo[0] + (x + 1.5) * h, lo[1] + (y + 1.5) * h, lo[2] + (z + 1.5) * h]), far = Math.abs(c) > h * 5;
      for (let k = z; k < Math.min(z + B, nz); k++) for (let j = y; j < Math.min(y + B, ny); j++) for (let i = x; i < Math.min(x + B, nx); i++)
        g[at(i, j, k)] = far ? c : f([lo[0] + i * h, lo[1] + j * h, lo[2] + k * h]);
    }
    const ids = new Int32Array(g.length).fill(-1), pos = [], nor = [], idx = [];
    for (let z = 0; z < nz - 1; z++) for (let y = 0; y < ny - 1; y++) for (let x = 0; x < nx - 1; x++) {
      let m = 0, cnt = 0, sx = 0, sy = 0, sz = 0; const v = [];
      for (let c = 0; c < 8; c++) { v[c] = g[at(x + (c & 1), y + ((c >> 1) & 1), z + (c >> 2))]; if (v[c] < 0) m++; }
      if (m === 0 || m === 8) continue;
      for (let c = 0; c < 8; c++) for (const b of [1, 2, 4]) {
        if (c & b || (v[c] < 0) === (v[c | b] < 0)) continue;
        const t = v[c] / (v[c] - v[c | b]);
        sx += (c & 1) + (b === 1 ? t : 0); sy += ((c >> 1) & 1) + (b === 2 ? t : 0); sz += (c >> 2) + (b === 4 ? t : 0); cnt++;
      }
      const p = [lo[0] + (x + sx / cnt) * h, lo[1] + (y + sy / cnt) * h, lo[2] + (z + sz / cnt) * h], e = h * 0.5;
      ids[at(x, y, z)] = pos.length / 3; pos.push(...p);
      if (fine) nor.push(...norm([0, 1, 2].map(i => { const a = [...p], b = [...p]; a[i] += e; b[i] -= e; return f(a) - f(b); })));
      else {
        const s = [x, y, z], G = o => g[at(s[0] + o[0], s[1] + o[1], s[2] + o[2])], u = [sx / cnt, sy / cnt, sz / cnt], n = [0, 0, 0];
        for (let c = 0; c < 8; c++) { const o = [c & 1, (c >> 1) & 1, c >> 2], w = o.reduce((a, q, i) => a * (q ? u[i] : 1 - u[i]), 1); for (let i = 0; i < 3; i++) { const A = [...o], C = [...o]; A[i]++; C[i]--; n[i] += w * ((s[i] + A[i] < 0 || s[i] + A[i] >= [nx, ny, nz][i] ? 0 : G(A)) - (s[i] + C[i] < 0 ? 0 : G(C))); } }
        nor.push(...norm(n));
      }
    }
    const quad = (a, b, c, d, out) => { if (Math.min(a, b, c, d) >= 0) out ? idx.push(a, b, c, a, c, d) : idx.push(a, c, b, a, d, c); };
    for (let z = 1; z < nz - 1; z++) for (let y = 1; y < ny - 1; y++) for (let x = 1; x < nx - 1; x++) {
      const s = g[at(x, y, z)] < 0;
      if (s !== g[at(x + 1, y, z)] < 0) quad(ids[at(x, y - 1, z - 1)], ids[at(x, y, z - 1)], ids[at(x, y, z)], ids[at(x, y - 1, z)], s);
      if (s !== g[at(x, y + 1, z)] < 0) quad(ids[at(x - 1, y, z - 1)], ids[at(x - 1, y, z)], ids[at(x, y, z)], ids[at(x, y, z - 1)], s);
      if (s !== g[at(x, y, z + 1)] < 0) quad(ids[at(x - 1, y - 1, z)], ids[at(x, y - 1, z)], ids[at(x, y, z)], ids[at(x - 1, y, z)], s);
    }
    return { pos, nor, idx };
  }

  // ---- The body's outline -----------------------------------------------
  const finger = (i, r = 0.0095) => {
    const med = mul(cross(D, DORSAL), 1), side = [0.030, 0.011, -0.009, -0.028][i], l = [0.165, 0.178, 0.170, 0.148][i];
    return [add(add(W, D, 0.08), med, side), add(add(W, D, l), med, side * 1.45), r];
  };
  const THUMB = (() => { const med = cross(D, DORSAL); return [add(add(W, D, 0.025), med, 0.026), add(add(W, D, 0.098), med, 0.068)]; })();
  const both = list => list.flatMap(p => [p, p.c ? { ...p, c: flip(p.c), s: -p.s } : cone(flip(p.a), flip(p.b), p.r1, p.r2, p.k)]);
  const torso = [
    ell(V(0, 1.27, -0.010), V(0.158, 0.21, 0.122)),
    cone(V(-0.115, 1.405, -0.015), V(0.115, 1.405, -0.015), 0.068, 0.068, 0.05),
    ell(V(0, 1.10, 0), V(0.132, 0.16, 0.104), 0.07),
    ell(V(0, 0.975, -0.005), V(0.160, 0.105, 0.108), 0.06),
    ...both([
      ell(V(0.078, 1.335, 0.07), V(0.090, 0.082, 0.060), 0.04),
      ell(V(0.112, 1.27, -0.045), V(0.066, 0.16, 0.074), 0.05), ell(V(0.075, 1.40, -0.055), V(0.095, 0.08, 0.074), 0.05),
      ell(V(0.074, 0.935, -0.062), V(0.086, 0.098, 0.090), 0.04),
      cone(V(0.01, 1.51, -0.035), V(0.15, 1.445, -0.02), 0.042, 0.038, 0.05),
    ]),
    cone(V(0, 1.43, -0.025), V(0, 1.56, -0.002), 0.058, 0.052, 0.05),
    ell(V(0, 1.668, 0.006), V(0.079, 0.104, 0.100), 0.03),
    ell(V(0, 1.605, 0.042), V(0.054, 0.058, 0.056), 0.04),
    cone(V(0, 1.665, 0.098), V(0, 1.632, 0.113), 0.008, 0.011, 0.02),
    ...both([ell(V(0.078, 1.645, 0.0), V(0.010, 0.030, 0.019), 0.012)]),
  ];
  const armL = [
    ell(arm(0.015, 0.0, 0.0), V(0.066, 0.064, 0.066), 0.03),
    cone(S, E, 0.054, 0.040), cone(arm(0.09, 0.02), arm(0.21, 0.018), 0.038, 0.034), cone(arm(0.10, -0.018), arm(0.20, -0.018), 0.036, 0.034),
    cone(E, W, 0.042, 0.026), cone(arm(0.32, 0.004, 0.012), arm(0.43, 0, 0.004), 0.037, 0.028), cone(arm(0.32, -0.004, -0.012), arm(0.43, 0, -0.004), 0.036, 0.028),
    cone(add(add(W, D, 0.02), cross(D, DORSAL), 0.014), add(add(W, D, 0.08), cross(D, DORSAL), 0.020), 0.020, 0.016, 0.02),
    cone(add(add(W, D, 0.02), cross(D, DORSAL), -0.012), add(add(W, D, 0.078), cross(D, DORSAL), -0.020), 0.020, 0.015, 0.02),
    ...[0, 1, 2, 3].map(i => { const [a, b, r] = finger(i); return cone(a, b, r + 0.002, r, 0.008); }),
    cone(...THUMB, 0.015, 0.0105, 0.014),
  ];
  const legL = [
    cone(leg(0.0, 0.0, 0.005), K, 0.088, 0.054), cone(leg(0.10, 0.018), leg(0.32, 0.016), 0.068, 0.048), cone(leg(0.12, -0.018), leg(0.33, -0.012), 0.062, 0.046),
    cone(K, A, 0.050, 0.034), ell(leg(0.42, 0.030), V(0.036, 0.044, 0.036), 0.03), cone(leg(0.50, -0.022), leg(0.62, -0.014), 0.046, 0.036),
    ell(HEEL, V(0.034, 0.036, 0.042), 0.03), cone(add(A, V(0, -0.012, 0.012)), add(BALL, V(0, 0.018, -0.02)), 0.036, 0.024),
    cone(add(HEEL, V(0.012, -0.004, 0.02)), add(BALL, V(0.026, 0.004, -0.01)), 0.028, 0.021), cone(add(HEEL, V(-0.008, 0, 0.02)), add(BALL, V(-0.022, 0.006, 0)), 0.028, 0.024),
    ...[-0.032, -0.010, 0.008, 0.024, 0.038].map((x, i) => cone(add(BALL, V(x, 0, 0.005)), add(BALL, V(x * 1.1, -0.004, 0.062 - i * 0.008)), i ? 0.012 : 0.016, i ? 0.010 : 0.014, 0.012)),
  ];
  const fTorso = field(torso), fArm = field(armL), fLeg = field(legL);
  // Far from a part its simple outline is near enough, and much quicker.
  const rough = { torso: [cone(V(0, 0.95, 0), V(0, 1.66, 0), 0.20)], arm: [cone(S, add(W, D, 0.17), 0.085)], leg: [cone(H, A, 0.115), cone(HEEL, add(BALL, V(0, 0, 0.05)), 0.07)] };
  const near = (f, q, outline) => { let d = 9; for (const p of outline) d = Math.min(d, shape(p, q)); return d > 0.1 ? d : f(q); };
  const parts = q => { const m = flip(q); return [near(fTorso, q, rough.torso), near(fArm, q, rough.arm), near(fArm, m, rough.arm), near(fLeg, q, rough.leg), near(fLeg, m, rough.leg)]; };
  const whole = q => {
    const [t, a, b, c, d] = parts(q), legs = Math.min(c, d);
    return melt(melt(melt(t, a, 0.045), b, 0.045), legs, 0.05);
  };
  // Which rig bones a point of the body follows, and how much.
  function weights(q) {
    const d = parts(q), low = Math.min(...d), w = {}, put = (b, v) => { if (v > 0.004) w[b] = (w[b] || 0) + v; };
    const e = d.map(v => Math.exp(-(v - low) / 0.022)), sum = e.reduce((a, b) => a + b);
    e.forEach((v, i) => {
      const part = v / sum; if (part < 0.01) return;
      if (i === 0) {
        const up = smooth(1.0, 1.2, q[1]), top = smooth(1.485, 1.575, q[1]);
        put(PELVIS, part * (1 - up)); put(CHEST, part * up * (1 - top)); put(HEAD, part * top); return;
      }
      const o = i % 2 ? 0 : SIDE, p = o ? flip(q) : q;
      if (i < 3) {
        const t = dot(sub(p, S), D), f = smooth(UPPER - 0.045, UPPER + 0.045, t), h = smooth(UPPER + FORE - 0.022, UPPER + FORE + 0.022, t);
        put(UA + o, part * (1 - f)); put(FA + o, part * f * (1 - h)); put(HA + o, part * f * h);
      } else {
        const t = dot(sub(p, H), LD), s = smooth(THIGH - 0.05, THIGH + 0.05, t), f = smooth(0.80, 0.86, t + Math.max(0, p[2]) * 0.9), tt = smooth(BALL[2] - 0.012, BALL[2] + 0.018, p[2]) * f;
        put(TH + o, part * (1 - s)); put(SH + o, part * s * (1 - f)); put(FO + o, part * s * (f - tt)); put(TO + o, part * s * tt);
      }
    });
    const top = Object.entries(w).sort((a, b) => b[1] - a[1]).slice(0, 4), all = top.reduce((a, b) => a + b[1], 0);
    while (top.length < 4) top.push([0, 0]);
    return [top.map(t => +t[0]), top.map(t => t[1] / all)];
  }

  // ---- Putting pieces into one drawable mesh ----------------------------
  class Pile {
    constructor() { this.pos = []; this.nor = []; this.idx = []; this.si = []; this.sw = []; this.info = []; }
    // bone: a rig bone it is fixed to, or null to follow the body's surface.
    add(m, bone = null, info = null, mirror = false) {
      const base = this.pos.length / 3, count = m.pos.length / 3, s = mirror ? -1 : 1;
      for (let i = 0; i < count; i++) {
        const p = [m.pos[i * 3] * s, m.pos[i * 3 + 1], m.pos[i * 3 + 2]];
        this.pos.push(...p); this.nor.push(m.nor[i * 3] * s, m.nor[i * 3 + 1], m.nor[i * 3 + 2]);
        const [a, b] = bone === null ? weights(p) : [[bone + (mirror && bone > 2 ? SIDE : 0), 0, 0, 0], [1, 0, 0, 0]];
        this.si.push(...a); this.sw.push(...b);
        this.info.push(...(info ? info(i) : [0, 0, 0, 0]));
      }
      for (let i = 0; i < m.idx.length; i += 3) this.idx.push(base + m.idx[i], base + m.idx[i + (mirror ? 2 : 1)], base + m.idx[i + (mirror ? 1 : 2)]);
    }
    pair(m, bone, info) { this.add(m, bone, info); this.add(m, bone, info, true); }
  }
  function box(prims) {
    const lo = [9, 9, 9], hi = [-9, -9, -9];
    for (const p of prims) if (!p.cut) for (const [c, r] of p.c ? [[p.c, Math.max(...p.r)]] : [[p.a, p.r1], [p.b, p.r2]])
      for (let i = 0; i < 3; i++) { lo[i] = Math.min(lo[i], c[i] - r - 0.02); hi[i] = Math.max(hi[i], c[i] + r + 0.02); }
    return [lo, hi];
  }
  const solid = (prims, h = 0.006) => surface(field(prims), ...box(prims), h);
  const curve = (pts, u) => {
    const n = pts.length - 1, x = Math.min(n - 1e-6, u * n), i = Math.floor(x), t = x - i, P = j => pts[Math.min(n, Math.max(0, j))];
    const [a, b, c, d] = [P(i - 1), P(i), P(i + 1), P(i + 2)];
    return [0, 1, 2].map(k => 0.5 * (2 * b[k] + (c[k] - a[k]) * t + (2 * a[k] - 5 * b[k] + 4 * c[k] - d[k]) * t * t + (3 * b[k] - a[k] - 3 * c[k] + d[k]) * t * t * t));
  };
  // A tube along a curve; r(u) gives its half width and half thickness, and
  // `out` the way its thin side faces.
  function tube(pts, r, out = V(0, 0, 1), rings = 18, round = 9) {
    const m = { pos: [], nor: [], idx: [], uv: [] };
    for (let i = 0; i <= rings; i++) {
      const u = i / rings, c = curve(pts, u), t = norm(sub(curve(pts, Math.min(1, u + 0.02)), curve(pts, Math.max(0, u - 0.02))));
      const n = orth(out, t), w = cross(t, n), [a, b] = r(u);
      for (let j = 0; j <= round; j++) {
        const g = (j / round) * 2 * Math.PI, x = Math.cos(g), y = Math.sin(g);
        m.pos.push(...add(add(c, w, x * a), n, y * b)); m.nor.push(...norm(add(mul(w, x / a), n, y / b))); m.uv.push(u, j / round);
        if (i < rings && j < round) { const q = i * (round + 1) + j, s = q + round + 1; m.idx.push(q, q + 1, s, q + 1, s + 1, s); }
      }
    }
    return m;
  }

  // ---- Skeleton ---------------------------------------------------------
  const spineAt = y => V(0, y, lerp(-0.045, -0.078, smooth(1.02, 1.28, y)) + 0.05 * smooth(1.36, 1.56, y));
  function skeleton() {
    const s = new Pile();
    s.add(solid([ // skull and jaw
      ell(V(0, 1.678, 0.0), V(0.063, 0.070, 0.079), 0.02), cone(V(-0.03, 1.645, 0.058), V(0.03, 1.645, 0.058), 0.026, 0.026, 0.03),
      cone(V(0, 1.635, 0.066), V(0, 1.604, 0.07), 0.024, 0.021, 0.02),
      ...both([cone(V(0.054, 1.64, 0.018), V(0.044, 1.64, 0.062), 0.008, 0.012, 0.012), cone(V(0.05, 1.63, 0.005), V(0.046, 1.588, 0.02), 0.010, 0.010, 0.012), cone(V(0.046, 1.588, 0.02), V(0.006, 1.572, 0.078), 0.010, 0.012, 0.012)]),
      ...both([ell(V(0.028, 1.662, 0.083), V(0.017, 0.015, 0.020), 0.008, 0, true)]), ell(V(0, 1.634, 0.092), V(0.009, 0.014, 0.014), 0.006, 0, true),
      ell(V(0, 1.597, 0.088), V(0.026, 0.0035, 0.02), 0.004, 0, true),
    ], 0.0048), HEAD);
    for (let i = 0; i < 24; i++) { // the spine: 5 lower, 12 rib and 7 neck bones
      const y = i < 5 ? 1.015 + i * 0.036 : i < 17 ? 1.19 + (i - 5) * 0.0245 : 1.482 + (i - 17) * 0.0165, big = i < 5 ? 1 : i < 17 ? 0.8 : 0.58, c = spineAt(y);
      s.add(tube([add(c, V(0, -0.012 * big, 0)), add(c, V(0, 0.012 * big, 0))], () => [0.024 * big, 0.019 * big], V(0, 0, 1), 3, 10));
      s.add(tube([add(c, V(0, 0, -0.012)), add(c, V(0, -0.016 * big, -0.046 * big))], u => [0.006, 0.010 - 0.005 * u], V(1, 0, 0), 4, 6));
      s.pair(tube([c, add(c, V(0.040 * big, 0.002, -0.014))], u => [0.007 - 0.003 * u, 0.006], V(0, 0, 1), 4, 6), null);
    }
    for (let i = 0; i < 11; i++) { // ribs
      const y = 1.435 - i * 0.0235, g = Math.sin(((i + 1.6) / 13) * Math.PI), a = 0.062 + 0.078 * Math.pow(g, 0.7), b = 0.050 + 0.040 * Math.pow(g, 0.7), end = i < 8 ? Math.PI * 0.96 : Math.PI * (0.96 - (i - 7) * 0.13), pts = [];
      for (let j = 0; j <= 9; j++) { const t = (j / 9) * end; pts.push(V(Math.sin(t) * a + 0.008, y - 0.055 * smooth(0, 2.4, t) + (i > 4 ? 0.05 : 0.018) * smooth(2.1, 3.1, t), -0.004 - Math.cos(t) * b)); }
      s.pair(tube(pts, () => [0.0062, 0.0036], V(1, 0, 0.3), 26, 7), null);
    }
    s.add(solid([cone(V(0, 1.415, 0.078), V(0, 1.375, 0.086), 0.016, 0.012, 0.01), cone(V(0, 1.375, 0.086), V(0, 1.27, 0.092), 0.012, 0.011, 0.01)], 0.006), CHEST);
    s.pair(tube([V(0.014, 1.418, 0.074), V(0.07, 1.432, 0.076), V(0.125, 1.452, 0.035), V(0.175, 1.462, 0.0)], () => [0.0085, 0.0075], V(0, 1, 0), 20, 8), null);
    const blade = { ...tube([V(0.062, 1.44, -0.095), V(0.075, 1.36, -0.105), V(0.10, 1.27, -0.095)], u => [0.050 * (1 - u) + 0.006, 0.0045], V(0.35, 0, -1), 12, 10) };
    s.pair(blade, CHEST); s.pair(tube([V(0.05, 1.42, -0.11), V(0.12, 1.445, -0.095), V(0.178, 1.468, -0.03), V(0.19, 1.462, 0.0)], () => [0.009, 0.007], V(0, 0, -1), 14, 8), CHEST);
    s.add(solid([ // pelvis
      ...both([
        ell(V(0.080, 1.015, -0.035), V(0.062, 0.062, 0.013), 0.02, 0.75), cone(V(0.045, 1.045, -0.075), V(0.10, 1.068, -0.035), 0.012, 0.012, 0.015), cone(V(0.10, 1.068, -0.035), V(0.125, 1.02, 0.035), 0.012, 0.012, 0.015),
        ell(V(0.088, 0.935, 0.0), V(0.033, 0.034, 0.032), 0.03), cone(V(0.07, 0.945, 0.02), V(0.006, 0.915, 0.055), 0.013, 0.013, 0.02), cone(V(0.075, 0.91, -0.02), V(0.052, 0.862, -0.022), 0.016, 0.017, 0.02), cone(V(0.052, 0.862, -0.018), V(0.010, 0.90, 0.052), 0.010, 0.011, 0.015),
      ]), cone(V(0, 1.0, -0.062), V(0, 0.905, -0.085), 0.036, 0.010, 0.02),
    ]), PELVIS);
    // Arm
    s.pair(solid([ell(arm(0.002, 0, 0), V(0.026, 0.026, 0.026), 0.012), cone(arm(0.0), arm(0.05), 0.020, 0.012, 0.012), cone(arm(0.05), arm(0.26), 0.0115, 0.0115, 0.01), cone(arm(0.26), arm(0.294, 0, 0.020), 0.011, 0.013, 0.012), cone(arm(0.26), arm(0.294, 0, -0.020), 0.011, 0.013, 0.012)]), UA);
    s.pair(solid([cone(arm(0.288, 0.018, -0.008), arm(0.34, 0.006, -0.010), 0.013, 0.010, 0.01), cone(arm(0.34, 0.006, -0.010), arm(0.55, 0, -0.014), 0.009, 0.0065, 0.01), ell(arm(0.316, -0.004, 0.012), V(0.013, 0.012, 0.013), 0.008), cone(arm(0.32, -0.004, 0.012), arm(0.52, 0, 0.012), 0.0075, 0.009, 0.01), cone(arm(0.52, 0, 0.012), arm(0.552, 0, 0.012), 0.011, 0.014, 0.01)], 0.0055), FA);
    const med = cross(D, DORSAL), hand = [];
    for (const [t, q] of [[0.012, 0.016], [0.012, 0], [0.012, -0.015], [0.027, 0.018], [0.027, 0.003], [0.027, -0.012]]) hand.push(ell(add(add(W, D, t), med, q), V(0.0088, 0.0088, 0.0088), 0.003));
    const joint = (a, b, r) => hand.push(cone(a, b, r, r * 0.8, 0.003), ell(a, V(r * 1.45, r * 1.45, r * 1.45), 0.004));
    for (let i = 0; i < 4; i++) { const [a, b] = finger(i), root = add(add(W, D, 0.036), med, [0.018, 0.006, -0.006, -0.016][i]); joint(root, mix(root, a, 0.88), 0.0042); joint(a, mix(a, b, 0.42), 0.0038); joint(mix(a, b, 0.5), mix(a, b, 0.72), 0.0033); joint(mix(a, b, 0.79), mix(a, b, 0.97), 0.003); }
    joint(THUMB[0], mix(...THUMB, 0.45), 0.0048); joint(mix(...THUMB, 0.55), mix(...THUMB, 0.95), 0.004);
    s.pair(solid(hand, 0.0036), HA);
    // Leg
    s.pair(solid([ell(H, V(0.0245, 0.0245, 0.0245), 0.008), cone(H, leg(0.035, 0, 0.040), 0.015, 0.019, 0.015), cone(leg(0.025, 0, 0.044), leg(0.09, 0, 0.028), 0.018, 0.015, 0.02), cone(leg(0.09, 0.002, 0.026), leg(0.36, 0.004, 0.0), 0.0145, 0.014, 0.02), cone(leg(0.36), leg(0.412, -0.006, 0.022), 0.015, 0.021, 0.02), cone(leg(0.36), leg(0.412, -0.006, -0.022), 0.015, 0.021, 0.02)]), TH);
    s.pair(solid([ell(leg(0.415, 0.040, 0), V(0.020, 0.022, 0.010), 0.01)]), TH);
    s.pair(solid([cone(leg(0.452, 0, 0.018), leg(0.452, 0, -0.022), 0.019, 0.019, 0.02), cone(leg(0.455, 0.004, -0.004), leg(0.55, 0.006, -0.006), 0.019, 0.0125, 0.02), cone(leg(0.55, 0.006, -0.006), leg(0.82, 0, -0.006), 0.0125, 0.012, 0.02), cone(leg(0.82, 0, -0.006), leg(0.843, 0, -0.018), 0.015, 0.013, 0.02), cone(leg(0.47, -0.014, 0.030), leg(0.83, -0.008, 0.024), 0.0075, 0.0075, 0.006), cone(leg(0.82, -0.008, 0.024), leg(0.852, -0.004, 0.025), 0.0095, 0.0105, 0.01)]), SH);
    s.pair(solid([ell(add(A, V(0, -0.012, 0.004)), V(0.018, 0.014, 0.022), 0.01), cone(add(A, V(0, -0.028, -0.014)), HEEL, 0.017, 0.021, 0.015), cone(add(A, V(-0.004, -0.02, 0.02)), add(A, V(-0.010, -0.026, 0.048)), 0.014, 0.013, 0.01), cone(add(A, V(0.008, -0.032, 0.015)), add(A, V(0.018, -0.040, 0.048)), 0.013, 0.012, 0.01),
      ...[-0.028, -0.011, 0.006, 0.020, 0.034].flatMap((x, i) => [cone(add(A, V(-0.012 + i * 0.008, -0.028 - i * 0.004, 0.056)), add(BALL, V(x, 0.004, -0.008)), i ? 0.0052 : 0.0078, i ? 0.005 : 0.0072, 0.004), ell(add(BALL, V(x, 0.003, -0.005)), V(0.0085, 0.0085, 0.0085), 0.005)])], 0.005), FO);
    s.pair(solid([-0.030, -0.011, 0.007, 0.022, 0.036].flatMap((x, i) => { const a = add(BALL, V(x, 0.002, 0.008)), b = add(BALL, V(x * 1.08, -0.003, 0.058 - i * 0.008)); return [cone(a, mix(a, b, 0.5), i ? 0.0048 : 0.007, i ? 0.004 : 0.006, 0.003), cone(mix(a, b, 0.64), b, i ? 0.0045 : 0.007, i ? 0.004 : 0.006, 0.003)]; }), 0.0042), TO);
    return s;
  }

  // ---- Muscles ----------------------------------------------------------
  // Each has a number, so it can light up by itself. Only muscles some guide
  // may light up are built: the others are never seen in the see-through body.
  const MUSCLES = ['chest', 'triceps', 'frontShoulder', 'sideShoulder', 'neckShoulder', 'abs', 'lowerBack',
    'glutes', 'outerHip', 'thighs', 'hamstrings', 'calves'];
  const M = Object.fromEntries(MUSCLES.map((name, i) => [name, i]));
  function muscles() {
    const s = new Pile();
    // peak: where along its length the belly is thickest.
    const put = (id, pts, w, t, out, { peak = 0.5, swell = 0.006, mirror = true } = {}) => {
      const pow = Math.log(0.5) / Math.log(peak), belly = u => Math.pow(Math.max(0, Math.sin(Math.PI * Math.pow(u, pow))), 0.72);
      const m = tube(pts, u => { const b = belly(u); return [0.0028 + w * b, 0.0022 + t * b]; }, out, 26, 14);
      const info = i => [id, m.uv[i * 2], m.uv[i * 2 + 1], belly(m.uv[i * 2]) * swell];
      mirror ? s.pair(m, null, info) : s.add(m, null, info);
    };
    const F = V(0, 0, 1), BACK = V(0, 0, -1), OUT = V(1, 0, 0);
    for (let i = 0; i < 7; i++) { // chest: a fan from the breastbone to the arm
      const u = i / 6, y = lerp(1.412, 1.268, u), from = i === 0 ? V(0.05, 1.425, 0.082) : V(0.013, y, 0.094);
      put(M.chest, [from, V(0.075, lerp(1.405, 1.305, u), 0.112), V(0.135, lerp(1.41, 1.355, u), 0.088), arm(0.085, -0.006 + 0.004 * u, -0.022)], 0.0165, 0.0125, V(0.3, 0.1, 1), { peak: 0.42 });
    }
    put(M.triceps, [arm(-0.005, 0.030, 0.0), arm(0.09, 0.044, 0.018), arm(0.18, 0.040, 0.016), arm(0.288, 0.022, 0.002)], 0.0195, 0.0165, POLE, { peak: 0.45 });
    put(M.triceps, [arm(0.035, 0.026, -0.012), arm(0.11, 0.041, -0.018), arm(0.19, 0.036, -0.013), arm(0.288, 0.022, -0.002)], 0.0185, 0.0165, POLE, { peak: 0.48 });
    put(M.triceps, [arm(0.13, 0.024, 0), arm(0.21, 0.034, 0.0), arm(0.29, 0.022, 0)], 0.017, 0.011, POLE);
    const cap = [ // shoulder cap: front and side
      [M.frontShoulder, V(0.115, 1.452, 0.045), V(0.172, 1.462, 0.058)], [M.frontShoulder, V(0.150, 1.466, 0.022), V(0.205, 1.474, 0.040)],
      [M.sideShoulder, V(0.180, 1.472, 0.0), V(0.240, 1.462, 0.018)], [M.sideShoulder, V(0.182, 1.468, -0.025), V(0.246, 1.432, -0.010)]];
    cap.forEach(([id, a, b], i) => put(id, [a, b, add(arm(0.075), norm(sub(b, S)), 0.052), add(arm(0.135), norm(add(sub(b, S), POLE, 0.0)), 0.026)], 0.0185, 0.0125, sub(b, S), { peak: 0.45 }));
    for (let r = 0; r < 4; r++) put(M.abs, [V(0.034, 1.232 - r * 0.064, 0.090 - r * 0.001), V(0.036, 1.202 - r * 0.064, 0.094 - r * 0.001), V(0.034, 1.172 - r * 0.064, 0.090 - r * 0.001)], 0.027, 0.0095, F, { swell: 0.003 });
    put(M.abs, [V(0.028, 0.985, 0.090), V(0.024, 0.95, 0.088), V(0.012, 0.915, 0.070)], 0.022, 0.009, F, { swell: 0.003 });
    for (let i = 0; i < 4; i++) put(M.abs, [V(0.132 - i * 0.002, 1.20 - i * 0.035, 0.022), V(0.112, 1.135 - i * 0.03, 0.060), V(0.078, 1.075 - i * 0.028, 0.078)], 0.020, 0.008, V(0.8, 0, 0.7), { swell: 0.002 });
    put(M.neckShoulder, [V(0.010, 1.51, -0.075), V(0.068, 1.475, -0.119), V(0.145, 1.452, -0.082)], 0.022, 0.008, BACK);
    put(M.lowerBack, [V(0.030, 0.985, -0.092), V(0.036, 1.10, -0.096), V(0.034, 1.20, -0.106), V(0.026, 1.34, -0.110)], 0.021, 0.015, BACK, { peak: 0.36 });
    put(M.lowerBack, [V(0.060, 1.035, -0.088), V(0.066, 1.12, -0.090), V(0.070, 1.22, -0.098)], 0.018, 0.010, BACK);
    for (let i = 0; i < 5; i++) { const u = i / 4; put(M.glutes, [V(lerp(0.035, 0.012, u), lerp(1.03, 0.915, u), -0.092), V(0.080, lerp(0.985, 0.885, u), -0.128), V(0.138, lerp(0.945, 0.860, u), -0.072), V(0.138, lerp(0.90, 0.815, u), -0.022)], 0.0235, 0.0165, BACK, { peak: 0.45 }); }
    for (const [top, mid] of [[V(0.112, 1.050, 0.022), V(0.146, 0.985, 0.022)], [V(0.108, 1.060, -0.012), V(0.152, 0.995, -0.008)], [V(0.092, 1.055, -0.050), V(0.142, 0.990, -0.040)]])
      put(M.outerHip, [top, mid, V(0.140, 0.905, 0.0)], 0.021, 0.013, OUT); // a fan down to the thigh bone
    const thigh = [[0.066, 0.004, 0.020], [0.050, 0.044, 0.020], [0.052, -0.030, 0.019]];
    thigh.forEach(([z, x, w], i) => put(M.thighs, [leg(i === 2 ? 0.12 : 0.02, z * 0.75, x * 0.9), leg(0.17, z + 0.008, x), leg(0.29, z - 0.004, x * 0.95), leg(0.405, 0.044, x * 0.35)], w + 0.004, 0.0175, V(x * 12, 0, 1), { peak: i === 2 ? 0.68 : 0.46 }));
    for (const x of [0.026, -0.022]) put(M.hamstrings, [leg(0.05, -0.050, x * 0.6), leg(0.18, -0.062, x), leg(0.30, -0.050, x * 1.1), leg(0.455, -0.022, x * 1.3)], 0.0225, 0.0175, BACK);
    for (const x of [0.021, -0.022]) put(M.calves, [leg(0.405, -0.034, x * 0.8), leg(0.50, -0.052, x), leg(0.60, -0.040, x * 0.7), leg(0.72, -0.034, 0), add(HEEL, V(0, 0.02, -0.030))], 0.0205, 0.0165, BACK, { peak: 0.30 });
    return s;
  }

  function skin(detail) {
    const s = new Pile();
    s.add(surface(whole, [-0.52, -0.02, -0.17], [0.52, 1.80, 0.70], detail, false));
    return s;
  }

  // What the poses need to know about the body at rest: where the left
  // side's joints are, and which way its arm and leg point.
  const RIG = {
    shoulder: S, elbow: E, wrist: W, hip: H, knee: K, ankle: A, ball: BALL, heel: HEEL,
    spine: SPINE, neck: NECK, chest: MID, armAlong: D, armPole: POLE, handBack: DORSAL, legAlong: LD,
  };
  // The bones each point follows, by number.
  const LIMBS = ['upperArm', 'forearm', 'hand', 'thigh', 'shin', 'foot', 'toes'];
  const BONES = ['pelvis', 'chest', 'head', ...LIMBS.map(n => `${n}L`), ...LIMBS.map(n => `${n}R`)];
  if (BONES.length !== COUNT) throw new Error('A bone has no name');

  return { MUSCLES, BONES, RIG, skin, skeleton, muscles };
})();
