// Packs the body into one compact file. build.py runs this in a browser and
// saves what it sends back. The layout is described in README.md.
(async () => {
  try {
    // The largest distance a position can hold, and the most a muscle swells.
    const REACH = 2, SWELL = 0.006, SKIN_DETAIL = 0.0078;
    const flat = (values, width, Type, scale) => { // padded to 4 per point
      const out = new Type((values.length / width) * 4);
      for (let i = 0; i < values.length; i++) out[Math.floor(i / width) * 4 + (i % width)] = Math.round(values[i] * scale);
      return out;
    };
    // The four shares of a point always add up to exactly 255.
    const shares = weights => {
      const out = new Uint8Array(weights.length);
      for (let i = 0; i < weights.length; i += 4) {
        const four = weights.slice(i, i + 4).map(w => Math.round(w * 255));
        four[four.indexOf(Math.max(...four))] += 255 - four.reduce((a, b) => a + b);
        out.set(four, i);
      }
      return out;
    };
    const buffers = [], parts = [];
    let end = 0;
    const put = (part, name, data) => {
      const pad = (4 - (end % 4)) % 4;
      if (pad) buffers.push(new Uint8Array(pad));
      end += pad;
      part[name] = [end, data.length];
      buffers.push(data);
      end += data.byteLength;
    };
    for (const [name, pile] of [['muscles', GuideBody.muscles()], ['bones', GuideBody.skeleton()], ['skin', GuideBody.skin(SKIN_DETAIL)]]) {
      const points = pile.pos.length / 3;
      if (points > 65535) throw new Error(`${name}: too many points for 16-bit indices`);
      if (pile.pos.some(x => !(Math.abs(x) < REACH))) throw new Error(`${name}: a point is out of reach`);
      const part = { name, points, triangles: pile.idx.length / 3 };
      put(part, 'position', flat(pile.pos, 3, Int16Array, 32767 / REACH));
      put(part, 'normal', flat(pile.nor, 3, Int16Array, 32767));
      put(part, 'bone', Uint8Array.from(pile.si));
      put(part, 'share', shares(pile.sw));
      if (name === 'muscles') put(part, 'muscle', Uint8Array.from(pile.info, (x, i) => Math.round(x * [1, 255, 255, 255 / SWELL][i % 4])));
      put(part, 'index', Uint16Array.from(pile.idx));
      parts.push(part);
    }
    const header = new TextEncoder().encode(JSON.stringify({
      reach: REACH, swell: SWELL, bones: GuideBody.BONES, muscles: GuideBody.MUSCLES, rig: GuideBody.RIG, parts,
    }));
    const padded = new Uint8Array(Math.ceil(header.length / 4) * 4).fill(32); // spaces
    padded.set(header);
    const start = new Uint8Array(12);
    start.set(new TextEncoder().encode('PTBODY01'));
    new DataView(start.buffer).setUint32(8, padded.length, true);
    await fetch('/done', { method: 'POST', body: new Blob([start, padded, ...buffers]) });
  } catch (error) {
    await fetch('/failed', { method: 'POST', body: String(error.stack || error) });
  }
})();
