// How the body moves in a squat, and what the camera shows. No words here.
import { UPRIGHT, V, add, carry, cross, across, ease, flip, frame, joint, length, lerp, mix, moved, ramp, solve, sub, unit } from './rig.js';

// The body faces +x. How far each ankle is from the middle with the feet
// shoulder-width apart, and together; how far the toes turn out and how far
// out the knees point, in radians; how far back the hips go.
const FEET_OUT = 0.19, FEET_TOGETHER = 0.085, TOES_OUT = 0.21, KNEES_OUT = 0.33, HIPS_BACK = 0.215;
/** The trunk upright, leaning forward by `a` radians. */
const leaning = a => [V(0, 0, -1), V(Math.sin(a), Math.cos(a), 0), V(Math.cos(a), -Math.sin(a), 0)];
/** Straight ahead, turned `a` radians out to `side`. */
const ahead = (a, side) => V(Math.cos(a), 0, side * Math.sin(a));

/** Prepares the movement for a body whose joints at rest are `rig`. */
export function squats(rig) {
  const { shoulder, elbow, wrist, hip, knee, ankle, ball, spine, neck, heel } = rig;
  const upper = length(sub(elbow, shoulder)), fore = length(sub(wrist, elbow));
  const thigh = length(sub(knee, hip)), shin = length(sub(ankle, knee));
  const hipCentre = V(0, hip[1], 0), flat = ankle[1];

  const TALL = flat + Math.sqrt((thigh + shin) ** 2 - (FEET_OUT - hip[0]) ** 2) * 0.998;
  // As low as the squat ever goes: the thighs level with the floor.
  const LEVEL = solve(y => joint(V(-HIPS_BACK, y, hip[0]), V(0, flat, FEET_OUT), thigh, shin, ahead(KNEES_OUT, 1))[1] - y, 0.3, 0.7);

  /**
   * down: 0 standing, 1 with the thighs level. inward: 1 with the knees
   * fallen towards each other. drop: 1 with the chest dropped and the back
   * round. apart: 1 with the feet shoulder-width apart, 0 together; each foot
   * has its own. arms: 0 hanging, 1 held out in front.
   */
  function pose({ down = 0, inward = 0, drop = 0, apart = [1, 1], arms = 1 }) {
    const lean = 0.72 * Math.sin((down * Math.PI) / 2), at = V(-HIPS_BACK * Math.sin((down * Math.PI) / 2), lerp(TALL, LEVEL, down), 0);
    // While a foot is off the floor the weight is on the other one.
    const steps = apart.map(a => Math.sin(Math.PI * a));
    at[2] = 0.05 * (steps[0] - steps[1]);
    const pelvis = carry(UPRIGHT, hipCentre, leaning(lean + 0.10 * drop), at);
    const chest = carry(UPRIGHT, spine, leaning(lean + 0.58 * drop), moved(pelvis, spine));
    const bones = { pelvis, chest, head: carry(UPRIGHT, neck, leaning(lean * 0.35 + 0.75 * drop), moved(chest, neck)) };
    ['L', 'R'].forEach((letter, i) => {
      const side = i ? 1 : -1, own = p => (i ? flip(p) : p);
      const put = (name, matrix) => (bones[name + letter] = matrix);

      const s = moved(chest, own(shoulder)), raised = (Math.PI / 2) * arms * (1 - 0.35 * drop);
      const reach = (upper + fore) * 0.985, w = add(s, unit(V(Math.sin(raised), -Math.cos(raised), side * 0.10)), reach);
      const pole = mix(V(-1, 0, side * 0.3), V(0, -0.8, side * 0.6), arms), e = joint(s, w, upper, fore, pole);
      const along = unit(sub(e, s)), hinge = cross(across(pole, along), along);
      const arm = frame(own(rig.armAlong), cross(own(rig.armPole), own(rig.armAlong)));
      put('upperArm', carry(arm, own(shoulder), frame(sub(e, s), hinge), s));
      put('forearm', carry(arm, own(elbow), frame(sub(w, e), hinge), e));
      put('hand', carry(frame(own(rig.armAlong), own(rig.handBack)), own(wrist), frame(sub(w, e), mix(V(0.1, 0, side), V(0, 1, side * 0.15), arms)), w));

      const h = moved(pelvis, own(hip)), turn = TOES_OUT * apart[i];
      const a = V(0, flat + 0.05 * steps[i], side * lerp(FEET_TOGETHER, FEET_OUT, apart[i]));
      const points = ahead(lerp(KNEES_OUT * apart[i], -0.14, inward), side), k = joint(h, a, thigh, shin, points);
      const bend = cross(points, unit(sub(a, h))), leg = frame(own(rig.legAlong), V(1, 0, 0));
      put('thigh', carry(leg, own(hip), frame(sub(k, h), bend), h));
      put('shin', carry(leg, own(knee), frame(sub(a, k), bend), k));
      const forward = ahead(turn, side), sole = [cross(V(0, 1, 0), forward), V(0, 1, 0), forward];
      const foot = put('foot', carry(UPRIGHT, own(ankle), sole, a));
      put('toes', carry(UPRIGHT, own(ball), sole, moved(foot, own(ball))));
    });
    const kneecap = p => add(p, V(0, 0, 0.045));
    return {
      bones,
      // Places the words, the marks and the camera refer to.
      points: {
        neck: moved(chest, neck), chest: moved(chest, V(0, 1.33, 0.11)), hips: moved(pelvis, hipCentre),
        upperBack: moved(chest, V(0, 1.30, -0.12)), lowBack: moved(pelvis, V(0, 1.10, -0.09)), buttocks: moved(pelvis, V(-0.07, 0.93, -0.13)),
        thighR: moved(bones.thighR, flip(mix(add(hip, V(0, 0, 0.07)), add(knee, V(0, 0, 0.07)), 0.5))),
        kneeL: moved(bones.shinL, kneecap(knee)), kneeR: moved(bones.shinR, kneecap(flip(knee))),
        toesL: moved(bones.toesL, add(ball, V(0, 0, 0.05))), toesR: moved(bones.toesR, flip(add(ball, V(0, 0, 0.05)))),
        heelR: moved(bones.footR, flip(heel)),
      },
    };
  }

  // Marks drawn with the figure. A dashed line from the toes up to the knee,
  // for each leg: upright from the front when the knees are in line.
  const kneeLines = p => [[p.toesL, p.kneeL], [p.toesR, p.kneeR]];
  // And one from the hips to the neck: how far the chest has dropped.
  const backLine = p => [p.hips, add(p.neck, unit(sub(p.neck, p.hips)), 0.12)];

  const lowering = t => (t < 0.55 ? ease(t / 0.55) : t < 0.78 ? 1 : 1 - ramp(0.78, 1, t));
  const rising = t => (t < 0.12 ? 1 : t < 0.62 ? 1 - ease((t - 0.12) / 0.5) : t < 0.76 ? 0 : ramp(0.76, 1, t));
  const pushing = t => (t < 0.76 ? 0.4 + 0.6 * Math.sin(Math.min(1, t / 0.72) * Math.PI) : 0.4);
  // A mistake is held, put right, and held right.
  const wrong = t => (t < 0.08 ? ease(t / 0.08) : 1 - ramp(0.5, 0.66, t));
  const isWrong = t => wrong(t) > 0.6, isRight = t => wrong(t) < 0.1;

  // The scenes, named after the steps and mistakes in squats.json. What they
  // may hold is explained in push_ups.js.
  const front = { turn: 88, up: 5, width: 1.10, height: 1.64, at: [0, 0.61, 0] };
  const scenes = {
    'position': {
      seconds: 7, still: 0.95,
      camera: { turn: 66, up: 10, width: 1.15, height: 1.95, at: [0.10, 0.86, 0] },
      pose: t => pose({ apart: [ramp(0.10, 0.28, t), ramp(0.32, 0.50, t)], arms: ramp(0.58, 0.78, t) }),
      labels: { feet: { to: 'toesR', away: 34, under: true, when: t => t > 0.5 } },
    },
    'sit-back': {
      seconds: 6, still: 0.68,
      camera: { turn: 8, up: 5, width: 1.45, height: 1.94, at: [0.08, 0.80, 0] },
      pose: t => pose({ down: lowering(t) * 0.96 }),
      working: t => ({ thighs: 0.3 + 0.7 * lowering(t), glutes: 0.3 + 0.7 * lowering(t) }),
      labels: { chest: { to: 'chest', away: 118, aside: -0.6, when: t => lowering(t) > 0.5 }, heel: { to: 'heelR', away: 30, under: true } },
    },
    'knees': {
      seconds: 6, still: 0.68, camera: front,
      pose: t => pose({ down: lerp(0.55, 0.96, lowering(t)) }),
      working: t => ({ thighs: 0.5 + 0.5 * lowering(t), glutes: 0.5 + 0.5 * lowering(t) }),
      line: kneeLines,
      labels: { knee: { to: 'toesR', away: 34, under: true } },
    },
    'stand': {
      seconds: 5, still: 0.38,
      camera: { turn: -32, up: 6, width: 1.45, height: 1.90, at: [0.02, 0.84, 0] },
      pose: t => pose({ down: rising(t) * 0.96 }),
      working: t => ({ glutes: pushing(t), thighs: pushing(t) }),
      labels: { buttocks: { to: 'buttocks', away: 50, aside: 0.5 }, thigh: { to: 'thighR', away: 46, under: true, aside: -0.75 } },
    },
    'knees-inward': {
      seconds: 7, still: 0.3, camera: front, wrong,
      pose: t => pose({ down: 0.72, inward: wrong(t) }),
      working: t => (wrong(t) > 0.5 ? {} : { thighs: 0.9, glutes: 0.9 }),
      sore: ['kneeL', 'kneeR'],
      line: kneeLines,
      labels: { wrong: { to: 'kneeR', away: 150, under: true, when: isWrong }, right: { to: 'toesR', away: 34, under: true, when: isRight } },
    },
    'chest-dropping': {
      seconds: 7, still: 0.3, wrong,
      camera: { turn: 8, up: 5, width: 1.45, height: 1.50, at: [0.08, 0.64, 0] },
      pose: t => pose({ down: 0.80, drop: wrong(t) }),
      working: t => (wrong(t) > 0.5 ? {} : { thighs: 0.9, glutes: 0.9 }),
      hurting: t => ({ lowerBack: wrong(t) }), sore: 'lowBack',
      line: backLine,
      labels: { wrong: { to: 'upperBack', away: 60, when: isWrong }, right: { to: 'upperBack', away: 60, when: isRight } },
    },
  };
  return { floor: [0, 0, 0], scenes };
}
