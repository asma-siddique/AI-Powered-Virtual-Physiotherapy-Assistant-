# The body of the exercise guides

`assets/guide/body.bin` is the see-through 3D body every exercise guide uses.
Building it takes several seconds, so it is prepared here once and the app
only loads the finished file.

After changing `body_shape.js`, from `frontend/`:

```
python tool/guide_body/build.py
```

It needs Python and Chrome, nothing else, and nothing from the internet.
Commit the new `body.bin` together with the change.

| File | What it is |
|---|---|
| `body_shape.js` | The body itself: skin, bones and the muscles that can light up |
| `pack.js` | Turns it into one compact file |
| `build.py` | Runs both in a hidden browser and saves the result |

## What is in the file

Compressed with gzip. Unpacked, all numbers little-endian:

1. `PTBODY01`, then the header's length (32-bit).
2. The header, as JSON: the names of the bones and muscles, where the joints
   are (`rig`), and for each part (`muscles`, `bones`, `skin`) where each of
   its lists starts, counted from the end of the header, and how many numbers
   it has.
3. The lists. Each has 4 numbers per point, except `index`:

| List | Numbers | Meaning |
|---|---|---|
| `position` | 16-bit, × `reach` / 32767 | x, y, z in metres; the 4th is unused |
| `normal` | 16-bit, / 32767 | which way the surface faces; the 4th is unused |
| `bone` | 8-bit | the bones the point follows |
| `share` | 8-bit, / 255 | how much it follows each; they add up to 255 |
| `muscle` | 8-bit | muscle number; along it and round it (/ 255); swelling (× `swell` / 255). Muscles only |
| `index` | 16-bit | three points per triangle |

`assets/guide/three.min.js` is three.js 0.147.0 (MIT licence, kept beside
it), unchanged from https://cdn.jsdelivr.net/npm/three@0.147.0/build/three.min.js

## What draws it

`assets/guide/figure.js` draws the body on the web and on Android, where
`GuideFigureView.kt` opens it inside `android_page.html`. `rig.js` holds the
helpers that put bones in place, and each exercise's movement has its own file
(`push_ups.js`, `squats.js`).

To see the figure by itself, from `frontend/`:

```
flutter run -d chrome -t tool/guide_test_screen.dart
```
