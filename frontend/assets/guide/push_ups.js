// How the body moves in a push-up, and what the camera shows. No words here.
import { UPRIGHT, V, across, carry, cross, ease, flip, frame, joint, length, lerp, mix, moved, ramp, solve, sub, unit } from './rig.js';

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
    return bones;
  }

  // One round of a scene runs from t = 0 to 1. The camera is placed by
  // degrees round the body from its side (turn) and up from the floor (up);
  // width and height are how much must fit in the picture, in metres.
  // For now one scene; the guide's own steps come with the guide screen.
  const down = t => (t < 0.45 ? ease(t / 0.45) : t < 0.55 ? 1 : 1 - ramp(0.55, 1, t));
  return {
    floor: [hands - 0.6, 0, 0],
    scenes: [{
      seconds: 5,
      still: 0.4,
      camera: { turn: 48, up: 8, width: 1.75, height: 0.95, at: [hands - 0.45, 0.34, 0] },
      pose: t => pose({ down: down(t) }),
      working: t => ({ chest: 0.35 + 0.65 * down(t), triceps: 0.35 + 0.65 * down(t), frontShoulder: 0.3 + 0.4 * down(t) }),
    }],
  };
}
