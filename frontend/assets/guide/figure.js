// The see-through 3D figure of the exercise guides, for the web app and the
// Android app alike. It only draws: words and buttons belong to the app.
//
// Everything it needs is packed beside it, so nothing comes from the
// internet. It is loaded only when a guide is opened.
import './three.min.js';

const THREE = globalThis.THREE;
const EXERCISES = {
  'push-ups': async () => (await import('./push_ups.js')).pushUps,
  'squats': async () => (await import('./squats.js')).squats,
};
const BACKGROUND = 0x04070b;
const RIGHT = '#5fe0b0', WRONG = '#ff7a6e', PLAIN = '#5fd0ff';

// ---- The prepared body (tool/guide_body/README.md) --------------------------
async function loadBody() {
  const answer = await fetch(new URL('body.bin', import.meta.url));
  if (!answer.ok) throw new Error(`body.bin: ${answer.status}`);
  let file = await answer.arrayBuffer();
  const start = new Uint8Array(file, 0, 2);
  // Unpacked here, unless whoever served the file has already done it.
  if (start[0] === 0x1f && start[1] === 0x8b) {
    file = await new Response(new Blob([file]).stream().pipeThrough(new DecompressionStream('gzip'))).arrayBuffer();
  }
  if (new TextDecoder().decode(new Uint8Array(file, 0, 8)) !== 'PTBODY01') throw new Error('body.bin: not a body');
  const size = new DataView(file).getUint32(8, true), header = JSON.parse(new TextDecoder().decode(new Uint8Array(file, 12, size)));
  const shapes = {};
  for (const part of header.parts) {
    const shape = new THREE.BufferGeometry(), list = (name, Type) => new Type(file, 12 + size + part[name][0], part[name][1]);
    const give = (name, data, scaled) => shape.setAttribute(name, new THREE.BufferAttribute(data, 4, scaled));
    give('position', list('position', Int16Array), true);
    give('normal', list('normal', Int16Array), true);
    give('bone', list('bone', Uint8Array), false);
    give('share', list('share', Uint8Array), true);
    if (part.muscle) give('muscle', list('muscle', Uint8Array), true);
    shape.setIndex(new THREE.BufferAttribute(list('index', Uint16Array), 1));
    shapes[part.name] = shape;
  }
  return { ...header, shapes };
}

// ---- How it looks -----------------------------------------------------------
function materials(body, shared) {
  const muscles = body.muscles.length;
  const vertex = (hasMuscles, grow) => `
    attribute vec4 bone; attribute vec4 share; ${hasMuscles ? 'attribute vec4 muscle;' : ''}
    uniform mat4 bones[${body.bones.length}]; uniform float working[${muscles}]; uniform float hurting[${muscles}];
    varying vec3 n; varying vec3 eye; varying vec3 at; varying vec4 info; varying float glow; varying float pain;
    void main() {
      ${hasMuscles
        ? 'info = muscle; int id = int(muscle.x * 255. + .5); glow = working[id]; pain = hurting[id];'
        : 'info = vec4(0.); glow = 0.; pain = 0.;'}
      mat4 m = bones[int(bone.x + .5)] * share.x + bones[int(bone.y + .5)] * share.y
             + bones[int(bone.z + .5)] * share.z + bones[int(bone.w + .5)] * share.w;
      vec3 swollen = position * ${body.reach.toFixed(4)} + normal * (info.w * ${body.swell.toFixed(4)} * max(glow, pain) + ${grow.toFixed(4)});
      vec4 p = m * vec4(swollen, 1.);
      at = p.xyz; n = mat3(m) * normal; eye = cameraPosition - p.xyz;
      gl_Position = projectionMatrix * viewMatrix * p;
    }`;
  const head = `
    varying vec3 n; varying vec3 eye; varying vec3 at; varying vec4 info; varying float glow; varying float pain; uniform vec4 sore[2];
    float rim(float power) { return pow(max(0., 1. - abs(dot(normalize(n), normalize(eye)))), power); }`;
  const paint = (fragment, { hasMuscles = false, grow = 0, ...extra } = {}) => new THREE.ShaderMaterial({
    uniforms: shared, vertexShader: vertex(hasMuscles, grow), fragmentShader: head + fragment, transparent: true, ...extra,
  });
  const light = { blending: THREE.AdditiveBlending, depthWrite: false };
  return {
    bones: paint(`void main() {
      float r = rim(1.6), lit = .42 + .42 * max(0., dot(normalize(n), normalize(vec3(.35, 1., .75)))) + .16 * max(0., dot(normalize(n), normalize(vec3(.6, .1, -.8))));
      gl_FragColor = vec4(mix(vec3(.13, .24, .32) * (.6 + lit * .6), vec3(.66, .88, .98), r), .62 + .3 * r);
    }`),
    // Working muscles glow blue and overloaded ones red; the others are not
    // drawn at all.
    muscles: paint(`void main() {
      float on = max(glow, pain);
      if (on < .03) discard;
      float u = info.y, strands = .5 + .5 * sin(info.z * 88. + sin(u * 9.) * 1.2), ends = smoothstep(.16, .03, u) + smoothstep(.86, .98, u);
      vec3 blue = mix(vec3(.02, .16, .62), vec3(.10, .50, 1.), strands * .55) + vec3(.30, .85, 1.) * rim(1.8) * .95;
      blue = mix(blue, vec3(.55, .85, 1.), ends * .45);
      vec3 red = mix(vec3(.62, .04, .03), vec3(1., .20, .13), strands * .5) + vec3(1., .55, .42) * rim(1.8) * .8;
      gl_FragColor = vec4(mix(blue, red, step(glow, pain)), min(on * 1.15, .95));
    }`, { hasMuscles: true }),
    halo: paint(`void main() {
      float on = max(glow, pain), c = 1. - rim(1.);
      if (on < .03) discard;
      gl_FragColor = vec4(mix(vec3(.05, .42, 1.), vec3(1., .15, .08), step(glow, pain)) * c * c * on * .20, 1.);
    }`, { hasMuscles: true, grow: 0.014, ...light }),
    // First only the skin's depth, so that just its nearest side is seen.
    nearest: paint('void main() { gl_FragColor = vec4(0.); }', { colorWrite: false }),
    // Red shines through where it hurts.
    skin: paint(`void main() {
      float r = rim(2.1), s = 0.;
      for (int i = 0; i < 2; i++) s = max(s, sore[i].w * exp(-dot(at - sore[i].xyz, at - sore[i].xyz) / .010));
      vec3 glass = vec3(.03, .075, .11) + vec3(.42, .74, .90) * r * .85 + vec3(.5, .8, 1.) * rim(7.) * .35;
      gl_FragColor = vec4(mix(glass, glass * .5 + vec3(.95, .13, .08) * (.35 + .65 * r), s * .9), 1.);
    }`, { ...light, depthFunc: THREE.LessEqualDepth }),
  };
}

// A soft patch of light on the floor, seen only from above it.
function floorLight(at) {
  const floor = new THREE.Mesh(new THREE.PlaneGeometry(3.4, 1.7), new THREE.ShaderMaterial({
    transparent: true, depthWrite: false,
    vertexShader: 'varying vec2 u; void main() { u = uv * 2. - 1.; gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.); }',
    fragmentShader: 'varying vec2 u; void main() { gl_FragColor = vec4(.16, .30, .40, .34 * (1. - smoothstep(0., 1., dot(u, u)))); }',
  }));
  floor.rotation.x = -Math.PI / 2;
  floor.position.set(...at);
  return floor;
}

// The dashed lines and the dotted arc a scene may ask for.
function marks() {
  const colour = () => new THREE.MeshBasicMaterial({ transparent: true, opacity: 0.9, depthTest: false });
  const several = (count, shape, paint) => Array.from({ length: count }, () => {
    const mesh = new THREE.Mesh(shape, paint);
    mesh.renderOrder = 9;
    mesh.visible = false;
    return mesh;
  });
  const dash = new THREE.CylinderGeometry(0.0045, 0.0045, 0.045, 6), dot = new THREE.SphereGeometry(0.0055, 8, 6), paint = colour();
  const dashes = several(26, dash, paint), dots = several(24, dot, paint);
  const up = new THREE.Vector3(0, 1, 0), start = new THREE.Vector3(), end = new THREE.Vector3(), along = new THREE.Vector3();
  return {
    meshes: [...dashes, ...dots],
    // line: one line, as its two ends, or a list of them.
    show(line, arc, isWrong) {
      paint.color.set(isWrong ? WRONG : RIGHT);
      const lines = !line ? [] : Array.isArray(line[0][0]) ? line : [line], each = Math.floor(dashes.length / (lines.length || 1));
      for (const mesh of dashes) mesh.visible = false;
      lines.forEach(([from, to], n) => {
        start.set(...from);
        end.set(...to);
        along.subVectors(end, start).normalize();
        // Not so close together that a short line looks unbroken.
        const count = Math.min(each, 1 + Math.round(start.distanceTo(end) / 0.06));
        for (let i = 0; i < count; i++) {
          const mesh = dashes[n * each + i];
          mesh.visible = true;
          mesh.position.lerpVectors(start, end, i / (count - 1));
          mesh.quaternion.setFromUnitVectors(up, along);
        }
      });
      dots.forEach((mesh, i) => {
        mesh.visible = !!arc;
        if (arc) mesh.position.set(...arc[i]);
      });
    },
    dispose() {
      dash.dispose();
      dot.dispose();
      paint.dispose();
    },
  };
}

// The words that point at the body and follow it.
function labelLayer() {
  const layer = document.createElement('div');
  layer.style.cssText = 'position:absolute;inset:0;overflow:hidden;pointer-events:none';
  layer.setAttribute('aria-hidden', 'true'); // the app says the same in words
  let shown = [];
  return {
    layer,
    set(places = {}, words = {}) {
      shown = Object.entries(places).filter(([key]) => words[key]).map(([key, place]) => {
        const word = document.createElement('div'), pointer = document.createElement('i');
        const colour = { wrong: WRONG, right: RIGHT }[key] ?? PLAIN;
        word.style.cssText = `position:absolute;left:0;top:0;font:500 14px/22px system-ui,sans-serif;white-space:nowrap;color:${colour};` +
          'text-shadow:0 0 6px #04070b,0 0 3px #04070b;opacity:0;transition:opacity .4s';
        pointer.style.cssText = `position:absolute;width:1px;background:currentColor;opacity:.7;${place.under ? 'bottom' : 'top'}:100%`;
        word.append(words[key], pointer);
        return { word, pointer, place };
      });
      layer.replaceChildren(...shown.map(one => one.word));
    },
    place(points, camera, t, width, height) {
      for (const { word, pointer, place } of shown) {
        const spot = new THREE.Vector3(...points[place.to]).project(camera), own = word.offsetWidth;
        const x = ((spot.x + 1) / 2) * width, y = ((1 - spot.y) / 2) * height;
        const left = clamp(x - own * (0.5 + (place.aside ?? 0)), 10, Math.max(10, width - own - 10));
        const top = place.under ? Math.min(y + place.away, height - 26) : Math.max(y - place.away - 22, 6);
        word.style.transform = `translate(${left}px, ${top}px)`;
        pointer.style.left = `${x - left}px`;
        pointer.style.height = `${Math.max(0, (place.under ? top - y : y - top - 22) - 4)}px`;
        word.style.opacity = !place.when || place.when(t) ? 1 : 0;
      }
    },
  };
}

const clamp = (x, low, high) => Math.min(high, Math.max(low, x));

/**
 * Draws the figure doing `exercise` (its slug) inside `host`, starting with
 * `scene`: { id, labels }, where id is a step or mistake of the exercise's
 * text file and labels are its words, by the place they point at.
 *
 * onReady(moving): it is on screen; it does not move by itself where the
 * device asks for less motion. onRound(id): the scene has been shown once
 * more from start to end. onFailed(reason): it cannot be drawn here, or no
 * longer; nothing is left behind and the app shows something else instead.
 *
 * Returns { show(scene), play(on), dispose() }. dispose must be called when
 * the figure is not needed any more.
 */
export function createFigure(host, { exercise, scene: first, onReady = () => {}, onRound = () => {}, onFailed = () => {} }) {
  const canvas = document.createElement('canvas'), words = labelLayer();
  canvas.tabIndex = 0;
  canvas.setAttribute('role', 'img');
  canvas.setAttribute('aria-label', '3D figure showing the exercise. Drag, or use the arrow keys, to turn it.');
  canvas.style.cssText = 'position:absolute;inset:0;display:block;width:100%;height:100%;touch-action:pan-y;cursor:grab;outline-offset:-2px';
  host.style.position = 'relative';

  const turned = { turn: 0, up: 0 };
  let renderer = null, body = null, paints = null, floor = null, drawn = null, watcher = null;
  let request = 0, over = false, from = null;
  // Someone who asked their device for less motion sees one clear moment of
  // each scene, until they press Play.
  let still = matchMedia('(prefers-reduced-motion: reduce)').matches, playing = !still;
  let wanted = first, change = null, t = 0;
  // While nothing plays, drawing goes on only this much longer (in seconds):
  // enough for the camera to arrive and the colours to settle.
  const SETTLE = 2.5;
  let awake = SETTLE;

  function dispose() {
    if (over) return;
    over = true;
    cancelAnimationFrame(request);
    watcher?.disconnect();
    canvas.remove();
    words.layer.remove();
    for (const shape of Object.values(body?.shapes ?? {})) shape.dispose();
    for (const paint of Object.values(paints ?? {})) paint.dispose();
    drawn?.dispose();
    floor?.geometry.dispose();
    floor?.material.dispose();
    if (renderer) {
      renderer.dispose();
      // A device allows only a few of these at once: hand it back right away.
      renderer.forceContextLoss();
    }
  }
  function fail(error) {
    if (over) return;
    dispose();
    onFailed(String(error?.message ?? error));
  }

  canvas.addEventListener('pointerdown', e => {
    from = { x: e.clientX, y: e.clientY, ...turned };
    canvas.setPointerCapture(e.pointerId);
  });
  const turnTo = (turn, up) => {
    turned.turn = turn;
    turned.up = clamp(up, -90, 90);
    awake = SETTLE;
  };
  canvas.addEventListener('pointermove', e => {
    if (from) turnTo(from.turn - (e.clientX - from.x) * 0.45, from.up + (e.clientY - from.y) * 0.35);
  });
  for (const end of ['pointerup', 'pointercancel']) canvas.addEventListener(end, () => (from = null));
  canvas.addEventListener('keydown', e => {
    const step = { ArrowLeft: [-8, 0], ArrowRight: [8, 0], ArrowUp: [0, 6], ArrowDown: [0, -6] }[e.key];
    if (!step) return;
    turnTo(turned.turn + step[0], turned.up + step[1]);
    e.preventDefault();
  });
  // Memory taken away by the device, for example. Not when it is given back.
  canvas.addEventListener('webglcontextlost', () => fail('the device stopped drawing'));

  (async () => {
    if (!EXERCISES[exercise]) throw new Error(`no guide for "${exercise}"`);
    host.append(canvas, words.layer);
    renderer = new THREE.WebGLRenderer({ canvas, antialias: true });
    renderer.setClearColor(BACKGROUND, 1);
    renderer.setPixelRatio(Math.min(2, devicePixelRatio));
    // A shader this device cannot run would otherwise leave an empty picture.
    renderer.debug.checkShaderErrors = true;

    const [loaded, prepare] = await Promise.all([loadBody(), EXERCISES[exercise]()]);
    if (over) return;
    body = loaded;
    const movement = prepare(body.rig), world = new THREE.Scene(), camera = new THREE.PerspectiveCamera(26, 1, 0.1, 30);
    const shared = {
      bones: { value: body.bones.map(() => new THREE.Matrix4()) },
      working: { value: new Float32Array(body.muscles.length) },
      hurting: { value: new Float32Array(body.muscles.length) },
      sore: { value: [new THREE.Vector4(), new THREE.Vector4()] },
    };
    paints = materials(body, shared);
    floor = floorLight(movement.floor);
    drawn = marks();
    world.add(floor, ...drawn.meshes);
    [['bones', 'bones'], ['muscles', 'muscles'], ['muscles', 'halo'], ['skin', 'nearest'], ['skin', 'skin']].forEach(([shape, paint], i) => {
      const mesh = new THREE.Mesh(body.shapes[shape], paints[paint]);
      mesh.frustumCulled = false; // it moves in the shader, unseen by three.js
      mesh.renderOrder = i + 1;
      world.add(mesh);
    });

    let wide = 0, high = 0;
    const size = () => {
      const { clientWidth, clientHeight } = host;
      if (!clientWidth || !clientHeight) return;
      wide = clientWidth;
      high = clientHeight;
      renderer.setSize(wide, high, false);
      camera.aspect = wide / high;
      camera.updateProjectionMatrix();
      awake = SETTLE;
    };
    watcher = new ResizeObserver(size);
    watcher.observe(host);
    size();

    let now = null, id = null, place = null; // place: where the camera is on its way
    change = ({ id: next, labels }) => {
      if (!Object.hasOwn(movement.scenes, next)) throw new Error(`no scene "${next}"`);
      id = next;
      now = movement.scenes[id];
      t = playing ? 0 : now.still;
      turned.turn = turned.up = 0;
      awake = SETTLE;
      words.set(now.labels, labels);
    };
    change(wanted);

    // seconds: since the last picture, or null to go straight there.
    const draw = seconds => {
      const towards = speed => (seconds === null ? 1 : 1 - Math.exp(-seconds * speed));
      const { bones, points } = now.pose(t), isWrong = (now.wrong?.(t) ?? 0) > 0.3;
      body.bones.forEach((name, i) => shared.bones.value[i].copy(bones[name]));
      const hurting = now.hurting?.(t) ?? {};
      for (const [list, goal] of [[shared.working.value, now.working?.(t) ?? {}], [shared.hurting.value, hurting]]) {
        body.muscles.forEach((name, i) => (list[i] += ((goal[name] ?? 0) - list[i]) * towards(7)));
      }
      const sore = [now.sore ?? []].flat(); // where it hurts, at most two places
      shared.sore.value.forEach((spot, i) => (sore[i] ? spot.set(...points[sore[i]], now.wrong(t)) : (spot.w = 0)));
      drawn.show(now.line?.(points), !now.arcWhen || now.arcWhen(t) ? now.arc?.(points) : null, isWrong);

      const { turn, up, width, height, at } = now.camera, goal = [turn, up, width, height, ...at];
      place = place ? place.map((x, i) => x + (goal[i] - x) * towards(3.2)) : goal;
      const aim = place.slice(4), half = Math.tan((camera.fov * Math.PI) / 360);
      const away = Math.max(place[3] / 2 / half, place[2] / 2 / half / camera.aspect) * 1.12;
      const round = ((place[0] + turned.turn) * Math.PI) / 180, raised = (clamp(place[1] + turned.up, -25, 86) * Math.PI) / 180;
      camera.position.set(
        aim[0] + away * Math.cos(raised) * Math.sin(round),
        aim[1] + away * Math.sin(raised),
        aim[2] + away * Math.cos(raised) * Math.cos(round),
      );
      camera.lookAt(...aim);
      floor.visible = camera.position.y > 0.02;
      renderer.render(world, camera);
      words.place(points, camera, t, wide, high);
    };

    let last = null;
    const loop = time => {
      if (over) return;
      request = requestAnimationFrame(loop);
      try {
        const seconds = last === null ? null : Math.min(0.05, (time - last) / 1000);
        last = time;
        let finished = false;
        if (playing && seconds !== null) {
          t += seconds / now.seconds;
          finished = t >= 1;
          t %= 1;
        } else if (seconds !== null) {
          // Paused: nothing changes any more, so nothing is drawn.
          if (awake <= 0) return;
          awake -= seconds;
        }
        draw(still ? null : seconds);
        if (seconds === null) {
          if (renderer.info.programs.some(program => program.diagnostics && !program.diagnostics.runnable)) throw new Error('this device cannot run the shaders');
          onReady(playing);
        }
        if (finished) onRound(id);
      } catch (error) {
        fail(error);
      }
    };
    request = requestAnimationFrame(loop);
  })().catch(fail);

  return {
    show(scene) {
      wanted = scene;
      try {
        if (!over) change?.(scene);
      } catch (error) {
        fail(error);
      }
    },
    play(on) {
      playing = on;
      if (on) still = false;
      awake = SETTLE;
    },
    dispose,
  };
}
