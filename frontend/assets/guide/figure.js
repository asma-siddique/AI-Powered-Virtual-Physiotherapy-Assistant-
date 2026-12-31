// The see-through 3D figure of the exercise guides, for the web app and the
// Android app alike. It only draws: words and buttons belong to the app.
//
// Everything it needs is packed beside it, so nothing comes from the
// internet. It is loaded only when a guide is opened.
import './three.min.js';

const THREE = globalThis.THREE;
const EXERCISES = { 'push-ups': async () => (await import('./push_ups.js')).pushUps };
const BACKGROUND = 0x04070b;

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
    uniform mat4 bones[${body.bones.length}]; uniform float working[${muscles}];
    varying vec3 n; varying vec3 eye; varying vec4 info; varying float glow;
    void main() {
      ${hasMuscles
        ? 'info = muscle; glow = working[int(muscle.x * 255. + .5)];'
        : 'info = vec4(0.); glow = 0.;'}
      mat4 m = bones[int(bone.x + .5)] * share.x + bones[int(bone.y + .5)] * share.y
             + bones[int(bone.z + .5)] * share.z + bones[int(bone.w + .5)] * share.w;
      vec3 swollen = position * ${body.reach.toFixed(4)} + normal * (info.w * ${body.swell.toFixed(4)} * glow + ${grow.toFixed(4)});
      vec4 p = m * vec4(swollen, 1.);
      n = mat3(m) * normal; eye = cameraPosition - p.xyz;
      gl_Position = projectionMatrix * viewMatrix * p;
    }`;
  const head = `
    varying vec3 n; varying vec3 eye; varying vec4 info; varying float glow;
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
    // Working muscles glow blue; the others are not drawn at all.
    muscles: paint(`void main() {
      if (glow < .03) discard;
      float u = info.y, strands = .5 + .5 * sin(info.z * 88. + sin(u * 9.) * 1.2), ends = smoothstep(.16, .03, u) + smoothstep(.86, .98, u);
      vec3 blue = mix(vec3(.02, .16, .62), vec3(.10, .50, 1.), strands * .55) + vec3(.30, .85, 1.) * rim(1.8) * .95;
      gl_FragColor = vec4(mix(blue, vec3(.55, .85, 1.), ends * .45), min(glow * 1.15, .95));
    }`, { hasMuscles: true }),
    halo: paint(`void main() {
      if (glow < .03) discard;
      float c = 1. - rim(1.);
      gl_FragColor = vec4(vec3(.05, .42, 1.) * c * c * glow * .20, 1.);
    }`, { hasMuscles: true, grow: 0.014, ...light }),
    // First only the skin's depth, so that just its nearest side is seen.
    nearest: paint('void main() { gl_FragColor = vec4(0.); }', { colorWrite: false }),
    skin: paint(`void main() {
      gl_FragColor = vec4(vec3(.03, .075, .11) + vec3(.42, .74, .90) * rim(2.1) * .85 + vec3(.5, .8, 1.) * rim(7.) * .35, 1.);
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

const clamp = (x, low, high) => Math.min(high, Math.max(low, x));

/**
 * Draws the figure doing `exercise` (its slug) inside `host`.
 * onReady: it is on screen. onFailed(reason): it cannot be drawn here, or no
 * longer; nothing is left behind and the app shows something else instead.
 * Returns { dispose }, which must be called when the figure is not needed.
 */
export function createFigure(host, { exercise, onReady = () => {}, onFailed = () => {} }) {
  const canvas = document.createElement('canvas');
  canvas.tabIndex = 0;
  canvas.setAttribute('role', 'img');
  canvas.setAttribute('aria-label', '3D figure showing the exercise. Drag, or use the arrow keys, to turn it.');
  canvas.style.cssText = 'display:block;width:100%;height:100%;touch-action:pan-y;cursor:grab;outline-offset:-2px';

  const turned = { turn: 0, up: 0 };
  let renderer = null, body = null, paints = null, floor = null, watcher = null;
  let request = 0, over = false, from = null;

  function dispose() {
    if (over) return;
    over = true;
    cancelAnimationFrame(request);
    watcher?.disconnect();
    canvas.remove();
    for (const shape of Object.values(body?.shapes ?? {})) shape.dispose();
    for (const paint of Object.values(paints ?? {})) paint.dispose();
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
  canvas.addEventListener('pointermove', e => {
    if (!from) return;
    turned.turn = from.turn - (e.clientX - from.x) * 0.45;
    turned.up = clamp(from.up + (e.clientY - from.y) * 0.35, -90, 90);
  });
  for (const end of ['pointerup', 'pointercancel']) canvas.addEventListener(end, () => (from = null));
  canvas.addEventListener('keydown', e => {
    const step = { ArrowLeft: [-8, 0], ArrowRight: [8, 0], ArrowUp: [0, 6], ArrowDown: [0, -6] }[e.key];
    if (!step) return;
    turned.turn += step[0];
    turned.up = clamp(turned.up + step[1], -90, 90);
    e.preventDefault();
  });
  // Memory taken away by the device, for example. Not when it is given back.
  canvas.addEventListener('webglcontextlost', () => fail('the device stopped drawing'));

  (async () => {
    if (!EXERCISES[exercise]) throw new Error(`no guide for "${exercise}"`);
    host.append(canvas);
    renderer = new THREE.WebGLRenderer({ canvas, antialias: true });
    renderer.setClearColor(BACKGROUND, 1);
    renderer.setPixelRatio(Math.min(2, devicePixelRatio));
    // A shader this device cannot run would otherwise leave an empty picture.
    renderer.debug.checkShaderErrors = true;

    const [loaded, prepare] = await Promise.all([loadBody(), EXERCISES[exercise]()]);
    if (over) return;
    body = loaded;
    const movement = prepare(body.rig), scene = new THREE.Scene(), camera = new THREE.PerspectiveCamera(26, 1, 0.1, 30);
    const shared = {
      bones: { value: body.bones.map(() => new THREE.Matrix4()) },
      working: { value: new Float32Array(body.muscles.length) },
    };
    paints = materials(body, shared);
    floor = floorLight(movement.floor);
    scene.add(floor);
    [['bones', 'bones'], ['muscles', 'muscles'], ['muscles', 'halo'], ['skin', 'nearest'], ['skin', 'skin']].forEach(([shape, paint], i) => {
      const mesh = new THREE.Mesh(body.shapes[shape], paints[paint]);
      mesh.frustumCulled = false; // it moves in the shader, unseen by three.js
      mesh.renderOrder = i + 1;
      scene.add(mesh);
    });

    const size = () => {
      const { clientWidth: width, clientHeight: height } = host;
      if (!width || !height) return;
      renderer.setSize(width, height, false);
      camera.aspect = width / height;
      camera.updateProjectionMatrix();
    };
    watcher = new ResizeObserver(size);
    watcher.observe(host);
    size();

    const now = movement.scenes[0];
    // Someone who asked their device for less motion sees one clear moment.
    const still = matchMedia('(prefers-reduced-motion: reduce)').matches;
    let t = still ? now.still : 0, last = null;
    const draw = seconds => {
      const pose = now.pose(t), working = now.working(t), follow = seconds === null ? 1 : 1 - Math.exp(-seconds * 7);
      body.bones.forEach((name, i) => shared.bones.value[i].copy(pose[name]));
      body.muscles.forEach((name, i) => {
        shared.working.value[i] += ((working[name] ?? 0) - shared.working.value[i]) * follow;
      });
      const { turn, up, width, height, at } = now.camera, half = Math.tan((camera.fov * Math.PI) / 360);
      const away = Math.max(height / 2 / half, width / 2 / half / camera.aspect) * 1.12;
      const round = ((turn + turned.turn) * Math.PI) / 180, raised = (clamp(up + turned.up, -25, 86) * Math.PI) / 180;
      camera.position.set(
        at[0] + away * Math.cos(raised) * Math.sin(round),
        at[1] + away * Math.sin(raised),
        at[2] + away * Math.cos(raised) * Math.cos(round),
      );
      camera.lookAt(...at);
      floor.visible = camera.position.y > 0.02;
      renderer.render(scene, camera);
    };
    const loop = time => {
      if (over) return;
      try {
        const seconds = last === null ? null : Math.min(0.05, (time - last) / 1000);
        last = time;
        if (!still && seconds !== null) t = (t + seconds / now.seconds) % 1;
        draw(seconds);
        if (seconds === null) {
          if (renderer.info.programs.some(program => program.diagnostics && !program.diagnostics.runnable)) throw new Error('this device cannot run the shaders');
          onReady();
        }
      } catch (error) {
        fail(error);
        return;
      }
      request = requestAnimationFrame(loop);
    };
    request = requestAnimationFrame(loop);
  })().catch(fail);

  return { dispose };
}
