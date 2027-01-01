// How the body moves in a push-up, and what the camera shows. No words here.
import { UPRIGHT, V, across, add, carry, cross, ease, flip, frame, joint, length, lerp, mix, moved, ramp, solve, sub, unit } from './rig.js';

// Heights of the chest at the top and the bottom, and of the wrists; how far
// each hand and each foot is from the middle.
const TOP = 0.592, LOW = 0.235, WRIST = 0.045, HANDS_OUT = 0.27, FEET_OUT = 0.10;
const TOWARDS_LEFT = V(0, 0, -1);
/** The trunk lying face down, its head end raised by `a` radians. */
const lying = a => [TOWARDS_LEFT, V(Math.cos(a), Math.sin(a), 0), V(Math.sin(a), -Math.cos(a), 0)];

/** Prepares the movement for a body whose joints at rest are `rig`. */
export function pushUps(rig) {
  const { shoulder, elbow, wrist, hip, knee, ankle, ball, spine, neck, chest: middle } = rig;
  const upper = length(sub(elbow, shoulder)), fore = length(sub(wrist, elbow));
  const thigh = length(sub(knee, hip)), shin = length(sub(ankle, knee)), wholeLeg = thigh + shin;
  const hipCentre = V(0, hip[1], 0);

  const trunk = (at, chestTilt, hipTilt) => {
    const chest = carry(UPRIGHT, middle, lying(chestTilt), at);
    return [carry(UPRIGHT, spine, lying(hipTilt), moved(chest, spine)), chest];
  };
  // On the toes with the chest at `height`: the body's slope, and where that
  // puts the chest and the ankles when the toes stay where they are.
  const plank = (height, sag) => {
    const ankleHeight = a => 0.02 + 0.13 * Math.cos(a) + 0.063 * Math.sin(a);
    const hipAt = a => moved(trunk(V(0, height, 0), a + sag, a + sag * 0.35)[0], hipCentre);
    const slope = solve(a => hipAt(a)[1] - wholeLeg * Math.sin(a) - ankleHeight(a), -0.5, 1.1);
    const ankleX = hipAt(slope)[0] - wholeLeg * Math.cos(slope);
    const x = -(ankleX + 0.13 * Math.sin(slope) - 0.063 * Math.cos(slope));
    return { slope, x, ankle: V(ankleX + x, ankleHeight(slope), 0) };
  };
  const hands = plank(TOP, 0).x; // straight under the shoulders at the top
  const kneeling = (() => {
    const hipAt = a => moved(trunk(V(hands, TOP, 0), a, a)[0], hipCentre);
    const slope = solve(a => hipAt(a)[1] - 0.485, -0.6, 0.6);
    return { slope, ankle: V(hipAt(slope)[0] - Math.sqrt(shin * shin - 0.0090), 0.15, 0) };
  })();

  /**
   * down: 0 with straight arms, 1 with the chest low. sag: hips dropping, in
   * radians. tuck: the elbows' angle from the body, in degrees. knees: for
   * each side, 1 kneeling and 0 on the toes.
   */
  function pose({ down = 0, sag = 0, tuck = 40, knees = [0, 0] }) {
    const height = lerp(TOP, LOW, down), onToes = plank(height, sag), kneel = (knees[0] + knees[1]) / 2;
    const chestTilt = lerp(onToes.slope + sag, kneeling.slope, kneel), hipTilt = lerp(onToes.slope + sag * 0.35, kneeling.slope, kneel);
    const [pelvis, chest] = trunk(V(lerp(onToes.x, hands, kneel), height, 0), chestTilt, hipTilt);
    const bones = { pelvis, chest, head: carry(UPRIGHT, neck, lying(chestTilt + 0.06), moved(chest, neck)) };
    const angle = (tuck * Math.PI) / 180;
    ['L', 'R'].forEach((letter, i) => {
      const side = i ? 1 : -1, own = p => (i ? flip(p) : p);
      const put = (name, matrix) => (bones[name + letter] = matrix);

      const s = moved(chest, own(shoulder)), w = V(hands, WRIST, side * HANDS_OUT);
      const pole = V(-Math.cos(angle), 0.10, side * Math.sin(angle)), e = joint(s, w, upper, fore, pole);
      const along = unit(sub(e, s)), hinge = cross(across(pole, along), along);
      const arm = frame(own(rig.armAlong), cross(own(rig.armPole), own(rig.armAlong)));
      put('upperArm', carry(arm, own(shoulder), frame(sub(e, s), hinge), s));
      put('forearm', carry(arm, own(elbow), frame(sub(w, e), hinge), e));
      put('hand', carry(frame(own(rig.armAlong), own(rig.handBack)), own(wrist), frame(V(1, -0.20, side * 0.06), V(0.2, 1, 0)), w));

      const lift = Math.sin(Math.PI * knees[i]), h = moved(pelvis, own(hip)), a = mix(onToes.ankle, kneeling.ankle, knees[i]);
      a[1] += 0.10 * lift;
      a[2] = side * FEET_OUT;
      const k = joint(h, a, thigh, shin, V(0.25, -1, 0)), leg = frame(own(rig.legAlong), V(1, 0, 0));
      put('thigh', carry(leg, own(hip), frame(sub(k, h), TOWARDS_LEFT), h));
      put('shin', carry(leg, own(knee), frame(sub(a, k), TOWARDS_LEFT), k));
      const foot = put('foot', carry(leg, own(ankle), frame(sub(a, k), TOWARDS_LEFT), a));
      put('toes', carry(frame(V(0, 0, 1), V(1, 0, 0)), own(ball), frame(V(1, -0.9 * lift, 0), TOWARDS_LEFT), moved(foot, own(ball))));
    });
    const onArm = (along, back, aside) => flip(add(add(add(shoulder, rig.armAlong, along), rig.armPole, back), cross(rig.armPole, rig.armAlong), aside));
    return {
      bones,
      // Places the words, the marks and the camera refer to.
      points: {
        neck: moved(chest, neck), chest: moved(chest, V(0, 1.33, 0.11)), hips: moved(pelvis, hipCentre),
        tummy: moved(pelvis, V(0, 1.08, 0.09)), lowBack: moved(pelvis, V(0, 1.10, -0.09)), buttocks: moved(pelvis, V(0, 0.93, -0.13)),
        shoulderR: moved(chest, flip(shoulder)), elbowR: moved(bones.forearmR, flip(elbow)), wristR: moved(bones.handR, flip(wrist)),
        ankleL: moved(bones.footL, ankle), ankleR: moved(bones.footR, flip(ankle)),
        backOfArmR: moved(bones.upperArmR, onArm(0.15, 0.05, 0)), frontShoulderR: moved(bones.upperArmR, onArm(0.02, -0.03, 0.05)),
      },
    };
  }

  // Two marks drawn with the figure. A dashed line from the ankles through
  // the shoulders: the straight line the body should make.
  const bodyLine = p => {
    const ankles = mix(p.ankleR, p.ankleL, 0.5), along = sub(p.neck, ankles);
    return [ankles, add(ankles, unit(along), length(along) + 0.16)];
  };
  // And a dotted arc at the shoulder: how far the elbow is from the body.
  const elbowArc = p => {
    const reach = Math.atan2(p.elbowR[2] - p.shoulderR[2], p.shoulderR[0] - p.elbowR[0]);
    return Array.from({ length: 24 }, (_, i) => add(p.shoulderR, V(-0.19 * Math.cos((i / 23) * reach), 0.07, 0.19 * Math.sin((i / 23) * reach))));
  };

  const at = (x, y) => [hands + x, y, 0];
  const side = { turn: 4, up: 6, width: 2.1, height: 1.0, at: at(-0.56, 0.38) };
  const above = { turn: -90, up: 76, width: 1.15, height: 1.36, at: at(-0.20, 0.3) };
  const lowering = t => (t < 0.6 ? ease(t / 0.6) : t < 0.85 ? 1 : 1 - ramp(0.85, 1, t));
  const rising = t => (t < 0.12 ? 1 : t < 0.6 ? 1 - ease((t - 0.12) / 0.48) : t < 0.75 ? 0 : ramp(0.75, 1, t));
  const tensing = t => 0.55 + 0.45 * Math.sin(t * Math.PI * 4) ** 2;
  const pushing = t => (t < 0.75 ? 0.45 + 0.55 * Math.sin(Math.min(1, t / 0.7) * Math.PI) : 0.45);
  // A mistake is held, put right, and held right.
  const wrong = t => (t < 0.08 ? ease(t / 0.08) : 1 - ramp(0.5, 0.66, t));
  const isWrong = t => wrong(t) > 0.6, isRight = t => wrong(t) < 0.1;

  // The scenes, named after the steps and mistakes in push-ups.json. One
  // round runs from t = 0 to 1 and takes `seconds`; `still` is its clearest
  // moment. The camera is placed by degrees round the body from its side
  // (turn) and up from the floor (up); width and height are how much must fit
  // in the picture, in metres. `labels` says where each of the words points,
  // how far away it stands (in pixels) and when it is shown.
  const scenes = {
    'position': {
      seconds: 8, still: 0.97,
      camera: { turn: 68, up: 17, width: 1.35, height: 1.12, at: at(-0.30, 0.30) },
      pose: t => pose({ knees: [1 - ramp(0.30, 0.52, t), 1 - ramp(0.55, 0.77, t)] }),
      labels: { hands: { to: 'wristR', away: 44, under: true } },
    },
    'line': {
      seconds: 6, still: 0.12, camera: side,
      pose: () => pose({}),
      working: t => ({ abs: tensing(t), glutes: tensing(t) }),
      line: bodyLine,
      labels: { tummy: { to: 'tummy', away: 40, under: true }, buttocks: { to: 'buttocks', away: 40 } },
    },
    'lower': {
      seconds: 6, still: 0.7, camera: above,
      pose: t => pose({ down: lowering(t) }),
      working: t => ({ chest: 0.35 + 0.65 * lowering(t), triceps: 0.35 + 0.65 * lowering(t), frontShoulder: 0.3 + 0.4 * lowering(t) }),
      arc: elbowArc, arcWhen: t => lowering(t) > 0.5,
      labels: { elbow: { to: 'elbowR', away: 44, under: true, aside: -0.38, when: t => lowering(t) > 0.5 } },
    },
    'push': {
      seconds: 5, still: 0.35,
      camera: { turn: 48, up: -3, width: 1.6, height: 0.95, at: at(-0.40, 0.36) },
      pose: t => pose({ down: rising(t) }),
      working: t => ({ chest: pushing(t), triceps: pushing(t), frontShoulder: pushing(t) * 0.9 }),
      labels: { chest: { to: 'chest', away: 44, under: true }, backOfArm: { to: 'backOfArmR', away: 48 } },
    },
    'hips-dropping': {
      seconds: 7, still: 0.3, camera: side, wrong,
      pose: t => pose({ sag: 0.42 * wrong(t) }),
      working: t => (wrong(t) > 0.5 ? {} : { abs: 0.9, glutes: 0.9 }),
      hurting: t => ({ lowerBack: wrong(t) }), sore: 'lowBack',
      line: bodyLine,
      labels: { wrong: { to: 'lowBack', away: 74, when: isWrong }, right: { to: 'hips', away: 66, when: isRight } },
    },
    'elbows-wide': {
      seconds: 7, still: 0.3, camera: above, wrong,
      pose: t => pose({ down: 0.92, tuck: 40 + 45 * wrong(t) }),
      working: t => (wrong(t) > 0.5 ? {} : { chest: 0.9, triceps: 0.9 }),
      hurting: t => ({ frontShoulder: wrong(t) }), sore: 'frontShoulderR',
      arc: elbowArc,
      labels: { wrong: { to: 'elbowR', away: 44, under: true, when: isWrong }, right: { to: 'elbowR', away: 44, under: true, aside: -0.38, when: isRight } },
    },
  };
  return { floor: at(-0.6, 0), scenes };
}
