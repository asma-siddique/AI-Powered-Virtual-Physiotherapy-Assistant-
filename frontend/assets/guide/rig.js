// Moving the guide's body: small helpers every exercise uses to put bones in
// place. A point or direction is [x, y, z], in metres. In the scene the floor
// is y = 0 and the body's right side is towards +z.
const { Matrix4, Vector3 } = globalThis.THREE;

export const V = (x, y, z) => [x, y, z];
export const add = (a, b, s = 1) => [a[0] + b[0] * s, a[1] + b[1] * s, a[2] + b[2] * s];
export const sub = (a, b) => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
export const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
export const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
export const length = a => Math.hypot(a[0], a[1], a[2]);
export const unit = a => add([0, 0, 0], a, 1 / (length(a) || 1));
export const lerp = (a, b, t) => a + (b - a) * t;
export const mix = (a, b, t) => a.map((x, i) => lerp(x, b[i], t));
/** The same point on the other side of the resting body. */
export const flip = p => [-p[0], p[1], p[2]];
/** `v` with whatever part of it runs along `d` taken away. */
export const across = (v, d) => unit(add(v, d, -dot(v, d)));

export const ease = t => t * t * (3 - 2 * t);
export const clamp = (x, low = 0, high = 1) => Math.min(high, Math.max(low, x));
/** 0 before `a`, 1 after `b`, and smoothly from one to the other. */
export const ramp = (a, b, t) => ease(clamp((t - a) / (b - a)));

export const UPRIGHT = [V(1, 0, 0), V(0, 1, 0), V(0, 0, 1)];

/** Three directions for a bone that points along `dir` and hinges on `hinge`. */
export function frame(dir, hinge) {
  const y = unit(dir), z = across(hinge, y);
  return [cross(y, z), y, z];
}

/** Carries the point `from`, on a bone facing `rest`, to `to`, facing `now`. */
export function carry(rest, from, now, to) {
  const m = [0, 1, 2].map(r => [0, 1, 2].map(c => now[0][r] * rest[0][c] + now[1][r] * rest[1][c] + now[2][r] * rest[2][c]));
  const t = [0, 1, 2].map(r => to[r] - dot(m[r], from));
  return new Matrix4().set(...m[0], t[0], ...m[1], t[1], ...m[2], t[2], 0, 0, 0, 1);
}

/** Where a point of the resting body is once `matrix` has moved it. */
export const moved = (matrix, p) => new Vector3(...p).applyMatrix4(matrix).toArray();

/** The elbow or knee between `a` and `b`, bent towards `pole`. */
export function joint(a, b, first, second, pole) {
  const between = sub(b, a), reach = Math.min(length(between), (first + second) * 0.9995), d = unit(between);
  const along = (reach * reach + first * first - second * second) / (2 * reach);
  return add(add(a, d, along), across(pole, d), Math.sqrt(Math.max(0, first * first - along * along)));
}

/** Where `f` crosses zero between `a` and `b`. */
export function solve(f, a, b) {
  const positive = f(a) > 0;
  for (let i = 0; i < 34; i++) {
    const middle = (a + b) / 2;
    if (f(middle) > 0 === positive) a = middle;
    else b = middle;
  }
  return (a + b) / 2;
}
