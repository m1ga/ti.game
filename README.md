# ti.game

<p align="center">
  <img src="assets/intro.jpg" width="100%" alt="intro image"/>
</p>

A 2D sprite game engine module for Titanium SDK: OpenGL ES 2.0 on Android,
Metal on iPhone, iPad and Mac Catalyst. You describe your scene and react to events
from JavaScript; rendering, animation, physics, collision and gestures run
natively every frame. The API reference below starts with the portable
Android/iOS contract and calls out the few platform differences.

**Features**

- Sprite sheets (grid or TexturePacker atlas), frame animations, tweens
- Touch: tap, press, drag & drop, pinch-to-scale, two-finger rotate
- Gamepads: Bluetooth/USB controllers as named `buttondown`/`buttonup`
  and throttled `stick` events — d-pad and left stick unified
- Keyboard and mouse input, focused canvas capture and configurable
  `inputMap` actions shared across keys, mouse buttons and gamepads
- Physics: velocity + gravity, platformer solids, bouncing (restitution),
  discrete `solidimpact` responses, arcade car model with drifting + skid
  marks, Newtonian flight (thrust)
- Collision groups with events, invisible trigger zones, rect/circle/rotated-rect
  hitboxes and continuous collision for fast movers (`swept: true`)
- Parallax scroll looping, screen wrapping, idle wobble animation
- Circular scrolling worlds (`worldWrapX`) with seam-aware camera, sprites,
  overlap and solid collision, swept movers, touch and full-width tile layers
- Pixel-art mode (nearest-neighbor filtering), debug overlay for hitboxes
  and an on-screen performance HUD (fps, frame time, draw calls, counts)
- Sound: low-latency overlapping effects + looping music (`createSound`),
  auto-paused and resumed with the app
- Particles: native pooled emitters (`createEmitter`) — continuous rate or
  bursts, follow a sprite, tint/scale/fade over lifetime
- Verlet ropes (`createRope`) — pin ends to sprites or points, swings
  natively (chains, capes, bridges, grappling hooks)
- Tile maps (`createTileLayer`) — one native layer per map, any size:
  only the visible cells are drawn, solid/one-way cells block movers
  and feed `findPath` without a sprite per tile; Tiled JSON data works
  directly
- Fullscreen camera effects (`cameraEffect`) — tint and glitch shader
  passes over the whole rendered scene; sprite glow highlights
  (`glowColor`/`glowBlur`), per-sprite color tinting (`tintColor`),
  damage flashes (`flash()`) and blend modes (`blend:
  'add'`/`'multiply'`/`'screen'`)
- Bitmap-font text sprites (`createText`) — HUD scores and labels inside
  the native scene with a built-in pixel font including accented Latin
  characters, BMFont/AngelCode or monospace
  grid fonts (`createFont`); `screenFixed` pins any sprite to the surface
  for camera-proof HUDs
- Sprite attachment (`attachTo`) — pin any sprite to another with an
  offset, tracked natively every frame (name tags, health bars, turrets)
- 37 example demos in `example/`, each focused on a runnable feature set

New to the module? `tutorial.md` walks through your first scene
step by step — sprite, animation, tap-to-move.

## Platforms and requirements

The current module version is `1.0.0`. Android uses OpenGL ES 2.0; iPhone,
iPad and Mac Catalyst use Metal. The Apple package includes device arm64,
Simulator arm64/x86_64 and Catalyst arm64/x86_64 libraries. Apple builds target
iOS/iPadOS 16 or later. Both package manifests declare Titanium SDK 13.4.0
as their minimum; both modules are built with Titanium SDK `14.0.1.GA`.
If an iOS app uses Titanium SDK 13.4, set `<min-ios-ver>16.0</min-ios-ver>` in
the `<ios>` section of its `tiapp.xml`, because that SDK defaults to iOS 15.

Prebuilt Android and Apple ZIPs are available in [GitHub releases](https://github.com/m1ga/ti.game/releases).
The [nightly release](https://github.com/m1ga/ti.game/releases/tag/nightly)
is an automated build of `main`, not a stable release. Check its source commit
when comparing packages that share the same module version.

## Quick start

1. Install the ZIP for your target platform from a release or [build it](#build)
   (`android/dist/ti.game-android-<version>.zip` or
   `ios/dist/ti.game-iphone-<version>.zip`). Register the module in your app's
   `tiapp.xml`; include the entries for the platforms you use:

   ```xml
   <modules>
     <module platform="android">ti.game</module>
     <module platform="iphone">ti.game</module>
   </modules>
   ```

2. A minimal game:

   ```javascript
   var Game = require('ti.game');

   var win = Ti.UI.createWindow({ backgroundColor: '#000' });
   var gameView = Game.createGameView({ backgroundColor: '#202030' });

   var sheet = Game.createSpriteSheet({
       image: 'hero.png',
       frameWidth: 64, frameHeight: 64   // grid sheet
       // or: atlas: 'hero.json'         // TexturePacker JSON (hash or array)
       // add smoothing: false for crisp pixel art
   });

   var hero = Game.createSprite({
       sheet: sheet,
       x: 100, y: 200,
       draggable: true,
       animations: {
           walk: { frames: [0, 1, 2, 3], fps: 12, loop: true },
           jump: { frames: [4, 5, 6], fps: 10 }
       }
   });
   hero.play('walk');
   hero.addEventListener('tap', function () { hero.play('jump'); });

   gameView.add(hero);
   win.add(gameView);
   win.open();
   ```

The model is small: create a **GameView** (the canvas), **SpriteSheets**
(textures cut into frames) and **Sprites** (objects in the scene), then set
properties and listen for events. The native engine owns the game loop.

## Core concepts

### JS describes, native executes

The Kroll bridge (JS ↔ Java/Objective-C) is far too slow for per-frame work. So the
JS API is a *scene description*: setting `sprite.x`, `sprite.velocityY` or
`sprite.throttle` writes into a native object that the render thread reads
every frame. Events flow the other way — the engine fires discrete,
high-level events (`tap`, `dragend`, `collision`, `land`, `complete`),
never anything per-frame. If you find yourself wanting a `setInterval`
that moves a sprite, look for the native feature that does it instead
(velocity, tween, thrust, carMode, ...). Coarse timers for *decisions*
(an AI choosing where to go, autofire) are fine — see the volley and
asteroids demos.

### Try a motion recording

Open **Motion replay** and drag the ship. Release it to watch a cyan
ghost retrace your flight. Cross the middle of the view from left to
right to see the latest crossing time. Tap **Replay** to watch the last
saved flight again, or drag to interrupt playback and record a new one.
A tap alone leaves the recording intact.

The demo keeps the last flight in memory until resize or close. To replay
it in another session, store the returned string and duration together.

```js
// Add both sprites first. Make source draggable and disable input on ghost.
let recording = false;
let timer;
source.addEventListener('dragstart', () => {
    if (timer != null) view.cancelTimer(timer);
    view.endMotionTrack();
    recording = view.beginMotionTrack(source, 4096);
});
source.addEventListener('dragend', () => {
    if (!recording) return;
    recording = false;
    const time = view.motionTrackTime();
    const data = time > 0 && view.splitMotionTrack(time, true);
    if (data && view.playMotionTrack(ghost, -1, data, Math.round(time))) {
        timer = view.after(Math.ceil(time), () => view.endMotionTrack());
    } else {
        view.endMotionTrack();
    }
});
```

For a one-off comparison, tap **Compare** and drag the ship in a loop.
Release near the starting point. Take as long as you need to get ready.
The ghost starts when you drag the ship again. Resting a finger on the
ship won't start playback. The wait between passes doesn't count.

The smaller the average gap in pixels, the closer you matched the first
pass. The demo uses the second pass's CSV rows where the ghost is visible
and shows the total row count. It keeps the previous **Replay** flight
and writes nothing to disk. Tap **Cancel** to leave comparison mode.

```js
// Use these calls instead of the track handlers during a comparison.
function beginReference() { // first dragstart
    return view.startMotionCapture(source, 4096);
}
function waitForSecondDrag() { // first dragend
    view.timeScale = 0; // Stop sampling while touch stays active.
}
function followReference() { // second dragstart
    const started = view.playMotionCapture(ghost, -1);
    view.timeScale = 1;
    if (!started) return view.endMotionCapture(false);
    view.after(100, function checkPlayback() {
        if (ghost.visible) return view.after(100, checkPlayback);
        const csv = view.endMotionCapture(true);
        if (csv) Ti.API.info(csv.length);
    });
}
```

Restore `timeScale` when canceling a pending comparison. See
`example/motion-replay.js` for cancellation on resize, restart and close.
The two APIs share a scene clock and cannot record simultaneously.
The method reference under **Building blocks** covers limits and return values.

### Coordinates

Top-left origin, y-down, in surface **pixels** — touch coordinates map
1:1. `(x, y)` positions the sprite's anchor point (default `0.5/0.5` =
center). Rotation is in degrees, positive = clockwise.

### Size your level on `resize`, not on the display size

`Ti.Platform.displayCaps` includes the system bars, so bottom-anchored
sprites computed from it can land below the visible surface. The GameView
fires `resize` with the real surface size — build your level there:

```javascript
var initialized = false;
gameView.addEventListener('resize', function (e) {
    if (!initialized) {
        initialized = true;
        buildLevel(e.width, e.height);   // the actual scene coordinate space
    }
});
```

### Example window layouts

Examples use the available canvas area. Pool alone uses a centered vertical
380 × 680 point stage, scaled uniformly with its native controls; resizing
preserves the running table. Plinko keeps its full-size board and limits chip
diameter to the clearance between pegs while preserving the mobile chip-to-pin
size ratio. Foreground art and HUD text use height limits where width-only sizing
would clip or overlap rows; native control margins use the canvas pixel density.
Tile Map uses the whole canvas, keeps
the walker readable, and repositions its HUD when the window changes size.
`extendSafeArea` determines whether window children draw behind system bars.

## Performance: what runs where

Three threads touch a running game:

| Thread | Runs | Bridge involved? |
|---|---|---|
| **Native render thread** | The entire game loop: delta time, physics (velocity/gravity, solids, `carMode`, `thrust`), collision checks, tween/animation/idle ticking, skid trail, wrapping, z-sorting, batching, drawing; OpenGL ES on Android, Metal on Apple | No per-frame bridge traffic |
| **UI/main thread** | Touch and device input: hit-testing, drag movement, pinch/rotate gestures, focus and action transitions | Only when delivering discrete or throttled events to JS |
| **JS/Kroll thread** | Your game code: creating sprites, setting properties, handling events | Yes — properties and calls access native proxies |

**A normal frame does not cross the bridge.** Every tick reads and writes only
native `Sprite` objects in the scene graph. A drag moves the
sprite on the UI thread; a tween, a falling bird, a drifting car, a
bouncing ball all advance on the render thread. Continuous simulation does
not depend on a JavaScript update loop; event handlers and property changes
still depend on the app's JS thread. GPU load and native synchronization can
also affect frame time.

**What crosses the bridge, and when:**

- *Property writes* (`hero.x = 100`, `car.throttle = 1`) — one cheap
  bridge hop per assignment, updating native state (volatile fields on
  Android, atomic properties or synchronized state on Apple) the render thread
  picks up next frame. Setting a property once per user input is the
  intended pattern.
- *Property reads* (`ball.x`) — synchronous snapshot of the live native
  value. Fine for event handlers and coarse timers (the volley AI reads a
  few per 80 ms tick); don't poll them in a tight loop.
- *Events* — fired natively only when something discrete happens, and only
  if a listener is registered (`hasListeners` is checked before paying the
  bridge cost). Continuous gestures are throttled (`drag`, `pinch` and
  `rotate` at ~10 Hz, the final value always delivered on release);
  nothing fires per frame by design.

When building a level, collect its sprites, emitters, ropes and tile
layers and call `gameView.add(objects)` once. The array crosses the bridge once and is committed
to the native scene under one lock. `gameView.add(object)` remains available for
individual objects.

**Rendering.** Sprites are drawn by a native batcher (OpenGL ES 2.0 on Android, Metal on Apple) that accumulates
quads and issues one draw call per texture switch (up to 1000 quads per
batch). Practical consequence: pack your art into as few sheets as
possible — a scene whose sprites share one atlas renders in a single draw
call regardless of sprite count. Per-sprite transform math is done on the
CPU and is trivial at typical scene sizes; hundreds of animated, moving
sprites are no problem. Sprites outside the camera rect are culled before
batching (a bounding-circle test per sprite, including parallax, world wrap
and glow margins), so a large level pays draw cost only for what is on
screen; they are still ticked, sorted and collision-tested. The debug HUD's
`SPRITES` line and the `visibleSprites` telemetry field count the sprites
that survived culling. Textures upload to the GPU once, lazily, on first
use. Android preserves the EGL context across app pauses and recreates resources after context loss. Apple retains encoded resources until GPU command completion and keeps mutable frame resources separate for each view.

**Batching pitfalls.** Everything that changes GPU state mid-scene cuts
the batch and costs one draw call — invisible on screen, so know the four
sources instead of discovering them in a profiler:

- *Texture switches* — sprites drawn back-to-back from different sheets.
  One shared atlas = one batch.
- *Blend mode changes* — every transition between blend modes
  (`'normal'`/`'add'`/`'multiply'`/`'screen'`) in draw order flushes.
  Alternating blend modes sprite-by-sprite degrades toward one draw call
  per sprite; group same-blend sprites into their own `zIndex` band so
  each frame switches a handful of times, not constantly.
- *Glow and flash* — each glowing sprite switches to the silhouette
  shader and back: **2 extra draw calls per glowing sprite per frame**
  (plus 2 more while a `flash()` runs), even on a shared texture. A few
  highlights are free; putting a glow on every coin in a level is not.
  The blur itself is not per frame: the engine renders each glowing
  silhouette once into a small offscreen mask (Gaussian blur at reduced
  resolution), caches it by frame, draw size and radius, and frees masks
  idle for a few seconds. A new glow appears one frame after it is
  requested (a few masks are built per frame); scaling a glowing sprite
  re-blurs in 12% radius steps and shows the nearest cached radius
  meanwhile.
- *Ropes, skid marks and debug overlays* always draw with normal
  blending, so interleaving them with non-normal blend content flushes
  too.

**Collision cost** is O(colliders × nearby candidates) per frame. Every
sprite that carries a `collisionGroup` is indexed in a uniform grid twice
per frame (before solid resolution and before collision events), and each
sprite with `collidesWith`/`solidWith` tests only the sprites in the grid
cells its own hitbox covers, matched against its groups. A thousand coins
spread over a level therefore cost a mover a handful of exact tests, not a
thousand. Sprites spanning more than 64 cells (a level-wide floor) are
checked by every mover, so keep oversized solids rare and prefer a
`TileLayer` for terrain. Run `python3 tests/test_broadphase.py` to compare
the grid against an exact pair scan.

**Tile maps are the exception to "everything is a sprite".** A level
built from one sprite per tile pays for every tile every frame — ticked,
sorted and scanned as a collision candidate whether it is on screen or not
(only the drawing is culled). A `TileLayer` costs by what is visible instead: the
renderer walks only the cells inside the camera rect (one batch run per
layer, since a layer has one sheet), nothing is ticked, and a mover
against the layer tests only the few cells under its own hitbox. A
200x200 map and a 20x20 map have similar draw cost at the same viewport,
although the larger grid still uses more memory.

Keep continuous movement and animation in the engine. JavaScript should react
to discrete events and make occasional property writes.

**LiveView.** A LiveView reload replaces Titanium's JavaScript runtime. The
module automatically retires every `GameView` render loop owned by the old
runtime before the reloaded app creates a new one. Repeated reloads therefore
keep a single native game loop instead of accumulating GL/render threads. Your
app should still clear its own JavaScript timers and close unrelated resources
when appropriate; no special cleanup is required for the `GameView` renderer.

**iOS Simulator.** The Metal view uses the window’s screen scale on the
simulator, iPhone and iPad. A 400 × 200 point game view on a 3× display
has a 1200 × 600 pixel drawable. Use the rendered surface dimensions for
camera framing and keep touch coordinates in the same space. Older builds
inherited a 1× simulator limit from OpenGL ES and enlarged that image.
Check the installed binary before comparing screenshots. Measure performance
on physical hardware. Controlled performance comparisons remain pending.

Open **Display scale** in the iOS Simulator. The window title is
**Display scale (iOS Simulator)**. The label below the instructions shows
the drawable size in pixels. Tap a brick and check that the crosshair lands on it.
The texture repeats at its native resolution. Compare the same device
profile across builds. No new scale setting is required. With the default
camera, use surface pixels directly for the target sprite.

```js
view.addEventListener('resize', e => {
    target.x = e.width / 2;
    target.y = e.height / 2;
});
view.addEventListener('tap', e => {
    target.x = Math.round(e.x);
    target.y = Math.round(e.y);
});
```

See `example/display-scale.js`. The same demo runs on Android for
comparison. The drawable change applies only to the iOS Simulator.

## Building blocks

### Show and animate things

- **Sheets**: `createSpriteSheet({ image, frameWidth, frameHeight })` for
  grids, or `{ image, atlas }` for TexturePacker JSON. `smoothing: false`
  switches to nearest-neighbor filtering for pixel art. Textures load
  lazily on the render thread. Android recreates textures after EGL context
  loss; Apple retains textures until pending Metal commands finish using them.
- **Pixel snapping**: `pixelSnap: true` rounds only the sprite's rendered
  anchor to the nearest framebuffer pixel after camera position and zoom are
  applied. Native physics, collisions and live `x`/`y` remain subpixel floats.
  It defaults to `false`; combine it with `smoothing: false` when a moving
  pixel-art sprite must keep a stable texel phase.
- **Frame animations**: declare named animations on the sprite
  (`{ frames, fps, loop }`), control them with `play(name)`, `stop()` and the
  `frame` property. Non-looping animations fire `animationcomplete` and hold
  their last frame. Android also accepts a `frame` in the definition to choose
  the frame shown on completion; use `animationcomplete` plus a `frame` write
  when that behavior must be portable.
  `play('attack', { then: 'idle' })` chains natively — each queued name
  (a string or an array) plays as the previous non-looping animation
  finishes, no `animationcomplete` juggling in JS.
- **Motion tracks** record a sprite after physics and replay a saved segment
  on a separate visual sprite. Use this for a ghost or a timed path with
  variable speed. Use `followPath` for a predefined path at constant speed.
  Choose either a track or a comparison per scene. Both stop advancing when
  the simulation pauses. Add both sprites to the scene first. Give the copy
  no collisions, attachments, input or independent motion.
  - `view.beginMotionTrack(source, capacity)` returns true on success.
    The buffer holds 2 to 24,000 samples, including the initial pose.
    `view.motionTrackTime()` returns elapsed simulation milliseconds since
    recording began, or -1 without a track.
  - `view.motionCrossing(x, y, dx, dy, radius, since)` returns the latest
    forward crossing time in milliseconds, or -1. It must be more than 1 ms
    after `since`. Pass the last crossing to wait for the next one.
    The line passes through (x, y), perpendicular to the direction (dx, dy).
    Only crossings within `radius` world pixels of the center count.
  - `view.splitMotionTrack(time, keep)` interpolates the boundary and starts
    the next segment there, preserving samples past the cut. With `keep`
    set, it returns a Base64 string (TGM2) for the app to store. A discarded
    or overflowed segment returns null. An invalid time leaves the track
    alone and returns null. A valid split hides the previous copy.
  - `view.playMotionTrack(copy, zOffset, data, duration)` replays the data
    relative to the last split. Pass the rounded segment duration in ms.
    Invalid data or a duration mismatch over 1 ms returns false. A successful
    call returns true. The copy follows the recorded position, shortest
    rotation and layer plus `zOffset`. Playback ends by hiding the copy.
  - `view.endMotionTrack()` hides the copy and frees the recording.
- **Motion comparison** (experimental, one take per scene). Call
  `view.startMotionCapture(source, capacity)` on a sprite already in the
  scene. The engine records the source after physics on each advancing
  simulation step. Allocate 2–24,000 samples per pass. At the next lap
  boundary call `view.playMotionCapture(copy, -1)` to finish the first
  pass and play it once, one layer below the recorded sprite. Both calls
  return a boolean. Supply a separate unattached, non-colliding visual
  sprite with no driving, touch, animation or movement of its own.
  Its appearance and opacity belong to the app. The source continues
  moving independently. Position and shortest-arc rotation follow scene
  time. The copy hides after the recording and pauses with the scene.
  Call `view.endMotionCapture(false)` to release the buffers, or pass
  `true` once at the end to export a diagnostic CSV. Pass 1 contains
  recorded states. Pass 2 contains concurrent live and interpolated copy
  states. Times are relative milliseconds, angles are clockwise degrees,
  coordinates and velocities are world units and units per second.
  Missing or overflowed takes return no trace. A take is continuous,
  without seeks, teleports, event playback or persistence.
- **Path following**: `sprite.followPath(points, { speed, loop, rotate,
  smoothing })` walks the sprite along the points (`{ x, y }` objects or
  `[x, y]` pairs) natively at `speed` px/s — enemy patrol routes and
  bullet arcs with zero per-frame bridge traffic. `loop` runs a closed
  circuit. Set `rotate: true` to face the sprite along the path.
  Here `smoothing` is a distance in world pixels. For example,
  `smoothing: 20` cuts up to 20 px from each side of a corner, capped at
  half the shorter adjacent segment. The engine precomputes the rounded
  corners and uses the Bézier tangent to turn the sprite as it moves.
  With `smoothing: 0` (the default), the heading changes at each waypoint.
  The separate `smoothing` flag on a sprite sheet controls texture filtering.
  A non-looping run fires `pathcomplete` at the end;
  `followPath(null)` stops in place. Path movement counts into the
  frame delta, so a path-driven platform still carries its riders.
- **Tweens**: `sprite.animate({ x, y, scale, rotation, opacity, glowOpacity,
  duration, delay, easing, frame })` (ms; easing from the `EASE_*` constants)
  animates natively and fires `complete`; an optional `frame` is the sheet
  frame set once the tween finishes. Chain moves by re-calling `animate` from
  the `complete` handler. Unsupported properties, such as `width`, `height`
  and `tintColor`, are ignored without a warning; set them directly instead.
- **Idle wobble**: `idleAnimation: true` adds a gentle organic sway —
  up to `idleRotation` degrees and `idleMovement` px around the base
  transform, `idleSpeed` scales the frequency. Every sprite gets its own
  phase; it composes with tweens/drags and unwinds exactly when disabled.
  Tip: disable it *before* tweening a sprite to a spot where alignment
  matters (see the cards demo).

### React to touch

Enable behaviors per sprite: `draggable` (native drag & drop),
`pinchable` (two-finger scale), `rotatable` (two-finger rotate). The
engine hit-tests taps against the sprites' transformed shapes (rotation
and scale included, topmost first) and fires `press`, `tap`, `dragstart`,
`drag`, `pinch`, `rotate` (each ~10 Hz), `dragend`, `release`. The drag
itself happens natively — JS only hears the milestones.

Sprite touches are multi-touch: every finger runs its own gesture, so
several sprites can be pressed, tapped or dragged at the same time (each
sprite belongs to at most one finger). A second finger that lands on
empty space — or on the sprite already held — instead pinches/rotates
the held sprite (per its `pinchable`/`rotatable` flags).

On Android, a visible sprite with `draggable: true` automatically requests
low-latency presentation once the finger moves past the system's drag
threshold. The renderer uses Android's presentation-time extension when
available. It returns to normal pacing when the last visible drag ends or
is cancelled. A stationary press, a touch on the background, or a touch on
a non-draggable sprite leaves presentation unchanged. Moving the camera or
following a sprite with `view.follow()` also leaves presentation unchanged.

Try [Motion replay](example/motion-replay.js). Drag the ship, then release
it to watch the ghost. The engine moves the ship on native touch updates.
The roughly 10 Hz `drag` event is for observing the gesture. Writing its
coordinates back to the sprite can replace a newer position with an older
one. No JavaScript timer, presentation switch or change to `maxFps` is needed.

The GameView also fires `press` / `tap` / `release` for *every* touch
(tap-anywhere controls, flappy-style). Standard Titanium touch events are
not available on the game view — but ordinary Titanium buttons/views
overlaid on top work normally, and separate views receive simultaneous
pointers, which is how the demos do multitouch d-pads (hold ▶ + jump).

### Configurable digital input

`GameView.inputMap` is optional and defaults to `{}`. Each context contains named actions with arrays of bindings. `inputContext` defaults to `'gameplay'`; `null` disables actions. Replace the map to rebind controls; there is no new settings UI or persistence.

```js
var gameView = Game.createGameView({
    inputMap: {
        gameplay: {
            thrust: [{ device: 'keyboard', code: 'KeyW' }, { device: 'keyboard', code: 'ArrowUp' }],
            fire: [{ device: 'keyboard', code: 'Space' }, { device: 'mouse', button: 'left' }, { device: 'gamepad', button: 'a' }],
            pause: [{ device: 'keyboard', code: 'Escape' }]
        },
        paused: { pause: [{ device: 'keyboard', code: 'Escape' }] }
    }
});
gameView.addEventListener('actiondown', function (e) { /* e.action, e.context */ });
gameView.addEventListener('actionup', function (e) { /* e.action, e.context */ });
// After the window opens, or after returning from a native text field:
gameView.focusInput();
```

An action goes down on its first active binding and up after its last source releases, including across controllers. Auto-repeat is ignored. A context or valid map change releases previous actions and requires a fresh press; keys already held cannot activate the new context. Invalid maps throw and preserve the previous map and active state. Context names and action names must be nonempty strings; each binding has exactly `device` and either `code` (keyboard) or `button` (mouse/gamepad). Empty contexts and empty action arrays are allowed.

Keyboard codes are `KeyA`…`KeyZ`, `Digit0`…`Digit9`, `ArrowUp/Down/Left/Right`, `Space`, `Escape`, `Enter`, `Tab`, `Backspace`, `Delete`, `Home`, `End`, `PageUp`, `PageDown`, `F1`…`F12`, and `Shift`, `Control`, `Alt`, `Meta` with `Left`/`Right` suffixes. Mouse buttons are `left`, `middle`, `right`; gamepad bindings use the named buttons below. Analog sticks and existing gamepad properties/events are unchanged. Use either action events or individual button events for each gamepad action to avoid dispatching twice. An app retaining its gamepad adapter can omit gamepad bindings from its map.

`keydown` and `keyup` carry `{ code, character, modifiers: { shift, control, alt, meta } }`. The character can be empty for non-text keys; `code` identifies the physical key independently of its character. Keyboard events reach only the focused GameView. `focusInput()` requests focus on the UI thread; it does not capture a keyboard globally or open a software keyboard. Native text fields retain their focus. When the active context defines mouse bindings, canvas pointer gestures feed actions. Empty maps, keyboard-only contexts and disabled actions preserve existing sprite pointer interaction. Mouse input is accepted only when delivered to the canvas; overlaid Titanium controls keep their clicks. Held actions release on cancellation, focus loss, suspension, input-device disconnection or view shutdown. Focus loss can end an action without a physical `keyup`; applications should drive gameplay from action transitions.

For pointer capture on iOS/iPadOS 16, the consuming application must opt into indirect input in `tiapp.xml` (iOS 17+ defaults this key to true):

```xml
<ios>
  <plist>
    <dict>
      <key>UIApplicationSupportsIndirectInputEvents</key>
      <true/>
    </dict>
  </plist>
</ios>
```

See [Apple’s indirect input configuration](https://developer.apple.com/documentation/bundleresources/information-property-list/uiapplicationsupportsindirectinputevents). This application setting is required to distinguish a mouse pointer from a direct touch on older supported systems; the module does not modify the app’s global input configuration at runtime.

The current Apple module targets iOS/iPadOS 16 or later and supports Mac Catalyst
with Metal. Its guarded UIKit keyboard/pointer APIs date from iOS 13.4;
keyboard/mouse disconnect notifications release input on iOS 14 and later.
Those API availability checks do not lower the package's iOS 16 minimum.
Android retains its engine touch listener. All action resolution runs natively
on input transitions, with no per-frame bridge traffic.

Run `python3 tests/input-map/uikit.py` for UIKit focus, raw-key repetition/cancellation and canvas/overlay pointer ownership, using production responder methods with renderer/event-sink fixtures. Run `python3 tests/input-map/run.py` for native resolver regressions and `python3 tests/gamepad-fixture/check.py` for real GameController fanout, disconnect and action delivery without individual listeners. The launcher shows Configurable input on Mac only; phones and tablets retain the touch-ready demos. The source remains available for mobile testing with external peripherals. `example/inputmap.js` moves an animated character with A/D, J/L, arrows or a gamepad. The last pressed direction wins while both are held, and releasing it resumes the other held direction. Space or gamepad A jumps. W/I/Up aims upward (combine with left/right for diagonals); S/K/Down crouches. A left mouse click on the canvas or gamepad X fires projectiles. Escape pauses/resumes through separate action contexts. Right/middle bindings are included for testing, but currently do not trigger actions on Mac; left click is verified. A separate input monitor shows raw key codes/modifiers and the existing gamepad button, stick and trigger events. Instructions stay visible above separate action feedback; an overlaid text field and focus button demonstrate native control ownership. Clicking the canvas after text entry restores game focus; that first click does not fire. The shared back control returns to the launcher. Physical keyboard/mouse/controller and overlay acceptance must be recorded separately from compilation and automated resolver tests.

### Gamepads

A Bluetooth or USB controller (Stadia, Xbox, PlayStation, any MFi pad)
reaches JS as a few discrete events on the GameView — no polling, no
per-frame traffic:

```js
var actions = {
	left:  { down: function () { run(-1); }, up: function () { stop(-1); } },
	right: { down: function () { run(1); },  up: function () { stop(1); } },
	a:     { down: jump },
	start: { down: togglePause }
};
gameView.addEventListener('buttondown', function (e) {
	if (actions[e.button] && actions[e.button].down) { actions[e.button].down(); }
});
gameView.addEventListener('buttonup', function (e) {
	if (actions[e.button] && actions[e.button].up) { actions[e.button].up(); }
});
gameView.addEventListener('stick', function (e) { // analog, ~20 Hz while moving
	if (e.stick === 'left') { ship.thrust = -e.y; ship.turn = e.x; }
});
```

Button names are the same on every controller: `a` `b` `x` `y` `l1` `r1`
`l2` `r2` `l3` `r3` `start` `select` `home` and `up` `down` `left`
`right`. The four directions arrive from the **d-pad** (whether the pad
reports it as keys or as a hat) *and* from the **left stick** once it is
pushed past `gamepadStickPress` (default 0.5), releasing again below
`gamepadStickRelease` (default 0.4 — the gap is hysteresis against
flicker; lower both for a twitchier stick). `e.input` tells them apart
(`'dpad'`, `'leftstick'`, `'button'`, `'trigger'`; `e.source` is
Titanium's own key and holds the view) — so a single `buttondown` table
covers both without caring which one the player uses. Each name is
reported down once, however many physical controls map to it. Analog
triggers count as `l2`/`r2` buttons past half travel and also fire
`trigger` events with their `value`.

`stick` (`{ stick: 'left'|'right', x, y, gamepad }`) and `trigger`
(`{ trigger: 'l2'|'r2', value, gamepad }`) are throttled to ~20 Hz per
channel while the value changes and always end with the rest value, so a
stick released between events still reports `0, 0`. Transitions skip the
throttle — leaving rest, returning to rest and crossing zero are reported
the moment they happen, so a released stick stops the hero right away and
only the in-between wiggle is rate-limited. `y` follows the
engine's y-down coordinates (`-1` = up). `gamepadDeadzone` (default 0.2)
is a radial dead zone with rescaling, so small values start at 0 rather
than jumping.

`gamepadconnected` / `gamepaddisconnected` (`{ gamepad, name }`) track
pads; one already paired when the view was created announces itself on
its first input, so a connected event always precedes that pad's
buttons. `gameView.gamepads` lists what is attached right now, and
`gameView.gamepad` is a snapshot of the most recently used pad (`leftX`,
`leftY`, `rightX`, `rightY`, `l2`, `r2`, `buttons: { a: true, ... }`)
for the rare case where polling from a `gameView.every()` timer fits
better than events. Everything held is released (`buttonup`, and a
final rest-value `stick`/`trigger` event) when the app goes to the
background or a pad disconnects, so a direction never sticks.

Each live GameView receives input independently, including a retained menu
view underneath a modal game. Closing one view releases its held input and
unregisters only its receiver; the other views keep receiving the controller.
The application should route these events to its active screen. On iOS the
receivers share the GameController profile callback; registration, input and
cleanup run on the main queue.

On Android, gamepad buttons are captured at the activity window — the
game view does not need focus, and the mapped buttons are consumed so B
does not act as Back and the d-pad does not move focus between your
overlay buttons; unmapped keys (Back, volume) pass through untouched.
`platformer.js` runs on either the on-screen buttons or a pad. Android
normally batches joystick motion and delivers it once per display frame
(keys arrive at once, which is why a stick release used to trail a d-pad
release by a frame); on Android 11+ the module opts the window out of
that batching for joysticks, so stick changes reach JS as soon as the pad
reports them.

### Move things (pick the model that fits your game)

| Model | Properties | Feels like |
|---|---|---|
| Plain velocity | `velocityX/Y` (px/s), `gravity` (px/s²) | Flappy, projectiles, falling |
| Platformer | velocity + `solidWith`, `onGround`, `land` event, `onWallLeft`/`onWallRight`, `wallhit` event | Mario-style run & jump, wall jumps |
| Bouncing body | `restitution` (0..1) on top of `solidWith` | Balls, pinball-ish |
| Car (`carMode`) | `throttle`, `steering` (-1..1); `enginePower`, `maxSpeed`, `turnRate`, `wheelbase`, `maxSteeringAngle`, `maxLateralAcceleration`, `grip`, `drag` | Top-down racer with drift |
| Newtonian flight | `thrust` (px/s² along heading), `angularVelocity` (deg/s), `maxSpeed` | Asteroids |

Notes:

- **Solids**: `solidWith: ['group']` blocks movement against sprites in
  those groups — the engine pushes the sprite out along the axis of least
  penetration. Landing sets read-only `onGround` (gate jumps on it) and
  fires `land`; sides act as walls; below stops upward motion.
- **Walls**: being pushed out of a solid sideways sets read-only
  `onWallLeft` / `onWallRight` for that frame and fires `wallhit` on the
  transition (`side`, `other`, `group`). Gate a wall jump on them and kick
  `velocityX` away from the wall — note a sprite only stays "on" a wall
  while something moves it into it (a held direction, a moving solid), so
  check the flags in the jump handler, not on a timer. `wallSlideSpeed`
  turns that contact into a wall slide (capped fall speed) natively.
- **Physical impacts**: `solidimpact` reports a discrete, compensated hit
  only when `solidWith` produces a `block`, `contain` or bilateral `push`
  response between two sprites. Solid `TileLayer` cells do not emit it in
  this version. It is independent of `collidesWith`; see
  [Events](#events) for its payload and gating rules.
- **One-way platforms**: `oneWay: true` on a solid makes it pass-through
  except for landings on its top edge — riders jump up through it and
  are never blocked sideways or from below (classic platformer floors).
- **Moving platforms carry**: solids are ordinary sprites, so move them
  with `velocityX/Y` or a tween — whoever stands on one inherits its
  per-frame movement natively: carried sideways, glued on the way down,
  no re-landing jitter (the platformer demo's patrolling platform).
  `carryRiders: false` on the solid opts out — for world-scroll terrain
  that moves while the player is meant to stay put (the skate demo's
  raised road scrolls left under a skater with a fixed x).
- **Raycasts**: `gameView.raycast(x0, y0, x1, y1, groups)` answers
  "what's the first thing on this line?" without any collision setup on
  the asking side — the targets just need a `collisionGroup`. See the
  GameView method table for the result shape.
- **Spatial queries**: `spritesInRect(x, y, width, height, groups)`,
  `spritesNear(x, y, radius, groups)` and `spriteAt(x, y, groups)` answer
  "what is in this area, within this range, under this point?" in one
  call. Each row carries the sprite with its `group`, `x` and `y` (and
  `distance` for `spritesNear`, nearest first), so JS never reads
  positions back per sprite over the bridge. Hitbox shapes count, not
  drawn rects, and `touchEnabled` is ignored. Like `raycast`, discrete
  queries for taps and AI timers, not per-frame polling.
- **Pathfinding**: `gameView.findPath(from, to, options)` answers "how
  do I walk there around the obstacles?" — grid A* over the sprites
  carrying a `collisionGroup`, returning waypoints ready for
  `followPath` (pointclick routes around the oak with it; the maze demo
  visualizes the raw and simplified routes and runs a re-pathing
  chaser). A discrete query like `raycast`; see the GameView method
  table for the options.
- **Wheel contacts** (optional, positive wheelbase). Set `wheelContacts` to
  16 numbers in front-left, front-right, rear-left, rear-right order.
  Each group is drive multiplier, brake multiplier, lateral grip multiplier
  and rolling drag (1/s, replaces drag). Values must be finite in [0,10].
  For example, `car.wheelContacts = [1,1,1,0.52, 0.6,0.5,0.65,1,
  1,1,1,0.52, 0.6,0.5,0.65,1]` places the right wheels on loose soil.
  Update only on surface changes. Unequal forces induce damped yaw.
  Assign `[]` to restore the original car model.
- **Drift** in `carMode`: with `wheelbase` and `maxLateralAcceleration`
  enabled, hard cornering at speed leaves sideways momentum. Lower
  `grip` lets that motion or a sideways collision last longer.
  `skidMarks: true` leaves fading rubber trails while drifting
  (`skidThreshold` tunes what counts, read-only `drifting` reports it —
  handy for sound effects). Set `gearSpeeds` for a simulated gear
  indicator and tachometer, as in the Racing example.
- **Camera**: sprites live in world coordinates; `cameraX`/`cameraY` on
  the GameView scroll the view, `cameraScale` zooms around the view
  center, and `cameraBounds` clamps the visible rect into a level rect.
  `follow(sprite, options)` tracks a sprite natively with dead-zones —
  vertical always (the platformer demo scrolls up when the player climbs
  into the top third), horizontal when `leftMargin`/`rightMargin` are
  given, optionally eased with `smoothing`. `lookAheadX`/`lookAheadY`
  lead the target in its direction of travel, so the player sees where
  they are going instead of where they have been. `zoomTo(scale,
  options)` eases the zoom natively and fires `zoomcomplete`. `shake()`
  adds impact rumble without touching the camera position. Touch input is mapped back to
  world space automatically (zoom included), so taps and drags work
  while scrolled; overlaid Titanium controls are screen-fixed and
  unaffected.
- **Parallax**: `scrollFactor` on any sprite scales how much camera
  travel moves it — `0.5` makes a background layer scroll at half
  speed, `0` pins it to the view (still zooming, unlike `screenFixed`).
  One property instead of hand-scrolled layers; depth comes free with a
  moving camera.
- **Game-clock timers**: `gameView.after(ms, cb)` / `every(ms, cb)`
  run on the same clock as the engine — delays stretch under
  `timeScale` slow motion and freeze at `0`, and they pause with the
  render loop, unlike `setTimeout`. Spawn waves, AI decision ticks and
  respawn delays belong here so a paused game doesn't keep spawning.
- **Camera effects**: `cameraEffect` (`'none'`/`'tint'`/`'glitch'`)
  applies a fullscreen shader pass to the whole rendered scene —
  `'tint'` multiplies with `cameraTint` (night vision, flashback,
  poison), `'glitch'` is a broken-signal filter (sliced row offsets,
  RGB split, flicker). `cameraEffectIntensity` (0..1) scales either.
  With `'none'` the extra pass is skipped entirely.
- **Screen wrapping**: `wrapAround: true` re-enters from the opposite edge
  (Asteroids). For scrolling backgrounds use `wrapX`/`wrapShift`: two
  screen-wide copies with `{ wrapX: -W/2, wrapShift: 2*W }` and a negative
  `velocityX` make a seamless parallax layer with no JS in the loop.
- **Circular worlds**: set `gameView.worldWrapX = { minX, maxX }` and opt
  world sprites into it with `wrapWorldX: true`. Positions normalize inside
  that interval, the camera follows the nearest periodic image, and overlap,
  solid resolution and swept movers see other participating sprites across the
  seam. A `TileLayer` repeats and resolves solid cells across the seam when its
  `x` equals `minX` and its width equals `maxX - minX`. `screenFixed` sprites
  stay outside the circular world. While this mode is active, horizontal
  `cameraBounds` are ignored and their vertical limits still apply. Discrete
  `raycast()` and `findPath()` queries, particles, ropes and skid trails do not
  repeat periodically. `worldwrap.js` is the end-to-end playground.

### Dynamic tire model

Existing games use `carPhysics: 'classic'`. Opt in on individual sprites.
Both models accept the same throttle and steering controls. Switching models
discards wheel and steering history while preserving chassis velocity.
Disabling carMode clears dynamic state. Create a new sprite or cycle carMode
when restarting a race from rest.

```js
var car = Game.createSprite({
	sheet: carSheet, carMode: true, carPhysics: 'dynamic',
	enginePower: 800, maxSpeed: 1000, drag: 0, grip: 4,
	wheelbase: 32, maxSteeringAngle: 23, maxLateralAcceleration: 410,
	throttle: 1, steering: 0, skidMarks: true
});
gameView.add(car);
// Compare a second launch with traction control enabled.
car.tractionControl = true;
```

| Optional sprite property | Default | Meaning |
|---|---|---|
| carPhysics | classic | classic or dynamic |
| brakePower | 0 | Optional deceleration in px/s² at full opposing throttle. Zero uses enginePower. Once stopped, the motor drives in the requested direction. |
| maxLongitudinalAcceleration | 0 | Tire acceleration capacity in px/s². Zero follows the lateral limit. Dynamic uses 600 px/s² if the lateral limit is also zero. |
| steeringResponse | 90 | Steering time constant in ms. Zero responds instantly. |
| tractionControl | false | Control excess wheel speed under acceleration, including in turns. Brakes remain manual. |
| counterSteerAssist | 0 | Correct larger slides, from 0 (manual) to 1. Correction fades in between approximately 7 and 14 degrees of forward sideslip. |

The dynamic integrator uses substeps of at most 1/120 s. Each contact shares
its capacity between acceleration or braking and cornering. Normalized
longitudinal and lateral accelerations must have a combined length of at most
one. Full throttle can widen a turn. Ease off to recover lateral authority.
Steering uses wheelbase geometry or turnRate when wheelbase is zero.
With a positive wheelbase, forward motion gradually develops sideslip
even below saturation. The difference between body heading and travel
direction depends on speed, lateral demand and grip. The latter also
controls how quickly lateral motion settles after you release the wheel.

Use the same 16 wheelContacts entries in FL, FR, RL, RR order. In dynamic
mode drive, brake and lateral multiply **capacity**. Rolling resistance
replaces drag. For example, use [0.78, 0.67, 0.68, 0.64] for each wet patch.
Four equal loads share one equivalent driven wheel speed. With a positive
wheelbase, contact differences produce yaw. With `wheelbase: 0` (the default),
contacts change only the tire capacity and the rolling resistance. The model approximates tire slip, with peak grip near 12% slip
and sliding grip approaching 75%. It omits suspension, drivetrain gearing,
load transfer and ABS. Speeds are world pixels per second.

Read-only dynamic telemetry is zero or false outside dynamic carMode.
Poll on a HUD timer. All force integration runs on the native render thread.

| Fields | Units and interpretation |
|---|---|
| forwardSpeed, lateralSpeed | Signed chassis components in px/s at the end of the car step, before external forces and collisions |
| wheelSpeed, wheelSlip | Equivalent peripheral speed in px/s and absolute normalized longitudinal slip (0–1) |
| driftAngle | Signed sideways deviation in degrees relative to the forward or reverse axis |
| actualSteering | Filtered steering in −1…1 |
| effectiveAcceleration | Signed tire drive/braking acceleration in px/s² before rolling drag, damping and speed caps |
| tractionUsage | Average normalized contact utilization (0–1) |
| wheelSpinning, tractionControlActive | Driven wheelspin and traction control intervention, including combined acceleration and steering demand. Coasting and braking leave TCS inactive. |

A car can leave marks from wheelspin while drifting is false. Gear and RPM
gauges keep their original chassis-speed semantics. A game can blend extra
engine revs and tire sound from wheelSpinning, wheelSlip and lateralSpeed.
Open **Racing** and **Racing (Dynamic)** to compare the same course, car
and controls. In the dynamic demo, hold GAS from rest and watch the SLIP
percentage beside the RPM gauge. Ease off as you turn to regain grip.

### Detect hits and score

Tag obstacles with a `collisionGroup` and set
`collidesWith: ['group', ...]` on the moving sprite: it fires a
`collision` event (payload: `group`, `other` sprite, `x`, `y`) once per
overlap-enter and a matching `collisionend` once the shapes separate
(the enter/exit trigger lifecycle — pressure plates, healing zones,
"player left the area"). Removing or hiding the partner mid-contact also
counts as separation. There is deliberately no per-frame "stay" event;
track the in-between state in JS (you heard enter, you'll hear the end)
or poll on a coarse timer. This is independent of `solidWith` — use
solids to *block*, collision events to *react*.

For reactions to the physical response itself, listen for `solidimpact`.

```javascript
var railSound = Game.createSound({ url: 'assets/rail.wav', volume: 0.3 });

ball.impactThreshold = 80;
ball.addEventListener('solidimpact', function (e) {
    if (e.group !== 'rail') {
        return;
    }
    railSound.volume = Math.min(1, 0.15 + e.speed / 1200);
    railSound.play();
});
```

The event is limited to sprite-to-sprite contacts. It goes to both sprites in
a responding pair, with opposite normals, while each receiver applies its own
`impactThreshold` (default 40 px/s). Solid `TileLayer` cells still block,
bounce and ground movers, but do not emit `solidimpact` in this version.
The shared `contactX`/`contactY` is calculated after penetration correction;
`speed` is the relative closing normal speed before restitution, compensated
for the gravity, thrust, car model and damping applied to both sprites during
that frame. The per-pair gate disarms after a report and rearms only after the
sprites have remained separated for more than 100 ms of game time. A body held
against a wall therefore emits once, while a later blow after a confirmed
separation reports again. Two different solids hit during one frame may each
report an event, and `swept: true` does not duplicate it because the sweep only
repositions; the static resolver owns the response.

`collision` and `collisionend` remain a separate overlap lifecycle. If neither
sprite has a `solidimpact` listener, the resolver returns before calculating
the compensated speed or contact point, and it allocates no gates or bridge
events.

`contactX`/`contactY` is exact for circles and face contacts. An OBB corner is
a support-point approximation because this lightweight engine does not build a
contact manifold. Spin, surface velocity, tweens and `followPath` do not add a
physical normal velocity, so they do not generate `solidimpact` by themselves.

- A sprite with `width`/`height` but **no sheet** renders nothing and
  works as an invisible trigger: score zones, goals, checkpoints,
  ceilings (flappy, racing and volley demos all use these).
- `hitboxScale` shrinks the collision box around the anchor — art rarely
  fills its frame, and slightly small hitboxes feel fairer. It does not
  reach the **touch** area: taps are tested against the whole drawn
  frame (the blue box below), so a sprite with `hitboxScale: 0.6` still
  takes taps out to the edge of its art. Shrink `width`/`height` when a
  tap target has to match the collision box.
- `hitboxScaleX` / `hitboxScaleY` correct that per axis, multiplied on
  top of `hitboxScale` (both default to 1). When a drawing fills its
  frame by a different fraction on each axis there is no single number
  to pick. `adventurer.png` is a 20x44 drawing in a 32x48 frame: `0.62`
  matches his width but ends 7 px above his feet, `0.92` reaches the feet
  but is 47% wider than he is. He needs `0.62` on X and `0.92` on Y.
  Because they multiply, `hitboxScale` stays the overall adjustment and
  these two are corrections on top of it.
- `hitboxShape: 'rotatedRect'` keeps the collision rect turned with the
  sprite instead of re-boxing it to the screen axes. Rotating a plain
  `'rect'` rotates the art but not the box: the box is rebuilt around the
  turned corners, so it stays square to the screen and *grows* — a post
  turned 45° gets a box 41% wider than itself, and a ball lands on a flat
  top that is not there. With `'rotatedRect'` the contact normal comes out
  perpendicular to the real face, which is what makes a ball glance off a
  diamond and a crate slide down a ramp instead of standing on an invisible
  ledge. It works for solids, for `collidesWith` overlap, for `raycast` and
  under `swept: true`, and the debug overlay draws the turned box. Plain
  `'rect'` is still the default, so nothing that exists moves differently.
  A rotated rectangle can push another rotated rectangle or a circle.
  With `solidMode: 'push'` on both sprites and reciprocal `solidWith`
  groups, the pair shares separation and momentum along the contact
  normal according to mass. For a car use the full body width and length.
  The impact changes velocity without imposing a steering angle.
  `circles.js` puts a `'rotatedRect'` diamond next to a plain rect and a
  circle; `slopes.js` rides two shapes down a tilted ramp.
- `hitboxShape: 'circle'` makes the hitbox a circle (radius = half the
  smaller drawn side × `hitboxScale`; the per-axis scales are ignored,
  since a circle has no axes) — for balls and asteroids. Circle
  sprites also resolve against solids along the contact normal, so a
  ball bounces off a corner diagonally instead of like a box (the volley
  ball and the asteroids use it), and their touch area is round. When
  the **solid** carries a circle hitbox as well, the contact normal runs
  from center to center — a round post deflects instead of showing flat
  faces and corners that are not there — and `swept: true` sweeps the
  pair as circles. A circle against a rectangular solid still sweeps as
  a box. `circles.js` keeps one emitter over each of a rect post, a round
  one and a rotated rectangle, while all emitted balls share the three solids
  and use bilateral `push` contacts with one another.
- **Fast movers tunnel** without help: a bullet that travels further per
  frame than a target is thick never overlaps it on any frame, so the
  discrete test misses. `swept: true` on the moving sprite tests its
  movement as a path — `collision` events fire for anything
  the path crossed, and `solidWith` walls stop it at the impact point
  instead of letting it teleport through. For `collidesWith`, two circles
  use their summed radii, and a circle against a `rect` or `rotatedRect`
  uses the box expanded by the radius with rounded corners. Both tests
  include relative target movement and periodic world offsets. The sweep
  holds hitbox orientation and size fixed at their end-of-frame values;
  it does not trace rotation or resizing during the frame. Rectangle pairs
  retain the AABB sweep. These event checks do not change `solidWith`
  blocking or tile collision. Run `python3 tests/test_circle_sweep.py` for
  the Java and Objective-C geometry fixtures (Objective-C requires macOS).
  The fixtures compile production overlap methods without a renderer.
- `debug: true` on a sprite (or `debug: { hitbox: true }` on the GameView
  for everything) renders the shapes: **green** = collision AABB (with
  `hitboxScale`), **blue** = sprite/touch bounds, **orange dot** = anchor.
  The GameView's `debug` also turns on the performance HUD — see
  [Debug HUD](#debug-hud).

### Compare angled impacts

Open **Angled impacts** and tap **Angle** to cycle through −25°, 0° and
25°. The brick travels to the right in every run. The ball starts higher
or lower so the middle of the brick’s right face hits it. The resting ball leaves
perpendicular to the face that hits it. The demo runs at half speed.

Tap **Use blocks** to replace the balls with rotated rectangles. **Left**
and **Right** change the two angles independently and replay the impact.
Keep the left block at −25° and cycle the right block through 18°, −18°
and 0° to see the target move down, up and straight ahead. **Replay**
repeats the current setup. **Use balls** switches back and keeps the
right angle setting for the next time you use blocks.

Both lanes use the same launch speed. The top pair has equal masses.
Below, the target has three times the mass of the brick. With the same
contact angle it leaves at half the speed of the lighter target.

This example uses the 32 × 32 wall sheet and the game view from your
scene. The ball uses the same 64 × 64 sheet as Pool. Its visible diameter
covers 90% of the frame. Both sprites use `pixelSnap: true` to keep their
textures aligned with the pixel grid as they move. This rounds only the
rendered anchor. Collision detection still uses the full position.

```js
function block(x, rotation, mass, velocityX) {
    view.add(Game.createSprite({
        sheet, x, y: 180, width: 80, height: 60, rotation, mass, velocityX,
        pixelSnap: true, hitboxShape: 'rotatedRect', solidMode: 'push', restitution: 0.8,
        collisionGroup: 'blocks', solidWith: ['blocks']
    }));
}
const angle = -25;
block(80, angle, 1, 300);
const radius = 48 * 0.9 / 2;
const ballY = 180 + (80 / 2 + radius) * Math.sin(angle * Math.PI / 180);
const ballSheet = Game.createSpriteSheet({
    image: 'assets/ball.png', frameWidth: 64, frameHeight: 64
});
view.add(Game.createSprite({
    sheet: ballSheet, x: 310, y: ballY, width: 48, height: 48,
    pixelSnap: true, hitboxShape: 'circle', hitboxScale: 0.9, mass: 1,
    solidMode: 'push', collisionGroup: 'blocks', solidWith: ['blocks']
}));
```

For two blocks, use this pair instead of the brick and ball above.

```js
block(80, -14, 1, 240);
block(310, 18, 3, 0);
```

Keep both group links. A one-way solid still blocks normally. If you
previously used two reciprocal `push` sprites for a circle and a rotated
rectangle, both now respond to the impact. To keep a wall fixed, use
`solidMode: 'block'` on the wall and list its group on the ball only.
The impulse acts along the contact normal and leaves tangential velocity
unchanged. It adds no angular impulse or new sweep algorithm.
As with two circles, a reciprocal push between two rotated rectangles or
between a rotated rectangle and a circle does not set `onGround`,
`onWallLeft` or `onWallRight` for that contact or fire `land` or `wallhit`.
Use `solidimpact` to detect the impact.
See `example/push-boxes.js` and run
`python3 tests/test_push_boxes.py` for the native cases.

### Play sounds

```javascript
var jump = Game.createSound({ url: 'assets/jump.wav', volume: 0.8 });
jump.play();   // fire-and-forget; rapid plays overlap

var music = Game.createSound({ url: 'assets/theme.mp3', music: true, loop: true });
music.play();
```

Effect mode (the default) is built for low latency: on Android the sample
lives in a shared `SoundPool`, on iOS in a small pool of preloaded
players — call `play()` from any event handler (`land`, `collision`,
`complete`, a button) and repeated plays overlap instead of cutting each
other off. `music: true` picks the streaming backend
(`MediaPlayer`/`AVAudioPlayer`) for longer tracks; music pauses when the
app goes to the background and resumes with it, like the render loop.
`volume` (0..1) and `loop` are live properties. WAV, MP3 and OGG (Android)
/ WAV, MP3, M4A (iOS) from app resources or file paths.

The skate demo wires `jump.wav`/`crash.wav` into its jump and wipeout
handlers and loops a chiptune track on the music backend; the events
listed under collisions (`land`, `collision`, `drifting`, tween
`complete`) are natural hook points for more.

### Particles

```javascript
var smoke = Game.createEmitter({
    sheet: puffSheet, frame: 0,
    rate: 30,                          // particles/sec while `emitting`
    lifetime: 600,                     // ms, like all JS durations
    speed: 120, angle: 0, spread: 60,  // cone: 0 = up, clockwise degrees
    gravity: -40, size: 24,
    startScale: 1, endScale: 2.5,
    startOpacity: 0.8, endOpacity: 0,
    tint: '#889', zIndex: 9,
    target: car                        // follow a sprite — or set x/y
});
gameView.add(smoke);

boom.emit(30);                         // one-shot burst (rate can stay 0)
```

Spawning, integration, fading and drawing all run in the native game
loop — JS only writes configuration and calls `emit()`. Each particle's
speed is randomized between 50% and 100% of `speed` so bursts don't form
perfect rings; scale and opacity interpolate start → end over `lifetime`.
Particles are pooled (`maxParticles`, default 200, hard cap 1000) and all
share one sheet frame, so an emitter renders as a single batch run —
tint your art at runtime by using white particle textures. Emitters sort
into the scene by `zIndex` (drawing above sprites of the same z). The
skate demo uses both modes: a dust trail following the board
(`target` + `emitting`) and a spark burst on crash (`emit(26)`).

### Ropes

```javascript
var rope = Game.createRope({
    sheet: ropeSheet,          // one frame, textured along each link
    segments: 14,
    segmentLength: 40,         // px
    thickness: 12,             // drawn width, px
    gravity: 1500, damping: 0.98, iterations: 3,
    head: ball,                // pin the head to a sprite — or set x/y
    zIndex: 5
});
gameView.add(rope);
```

A native Verlet chain: integration and distance constraints run in the
game loop, segments render as quads oriented along the rope (one sheet
frame → one batch run). Pin the `head` to a sprite — a draggable ball, a
character's hand — and the rope follows with zero bridge traffic, or use
`x`/`y` for a fixed anchor. An optional `tail` sprite pins the other end
(hanging weights, bridges). `endX`/`endY` read the live position of the
loose end (grappling-hook tips). See `rope.js` for both variants.

With a `tail` sprite, `maxLength` (px, 0 = off) turns the rope into a
tether: whenever the head→tail distance exceeds it, the rope pulls the
sprites back onto the limit each frame and cancels their outward
velocity — so a falling weight snaps taut and swings like a pendulum
instead of stretching the rope (leashes, wrecking balls, yo-yos). The
tether yields at the end no finger owns: with a fixed head anchor the
tail sprite is simply leashed, but with sprites on both ends you can
drag either one and the other is towed behind once the rope goes taut
(carts, chained crates).

### Tile maps

```javascript
var ground = Game.createTileLayer({
    sheet: tileSheet,              // frame index = tile id
    tileWidth: 32, tileHeight: 32, // world size per cell (default: frame size)
    data: [                        // rows of ids, a flat array, or strings…
        'WWWWWWWW',
        'W..F..PW',
        'W.WW..PW',
        'WWWWWWWW'
    ],
    legend: { W: 3, '.': 0, F: 1, P: 2 }, // …decoded through a legend
    collisionGroup: 'wall',        // what movers list in solidWith
    solid: ['W'],                  // ids (or legend chars) that block
    oneWay: [7],                   // ids that only catch riders from above
    zIndex: 0                      // draws under sprites of the same zIndex
});
gameView.add(ground);

hero.solidWith = ['wall'];         // blocked by the water tiles like by any solid
```

One layer holds a whole map as a grid of frame indices, with no sprite or
object per cell. Per frame the renderer draws only the cells inside the
camera rect. A larger grid uses more memory, but does not increase draw work
when the viewport is unchanged. `tilemap.js` scrolls a 120x90 island from one
layer. Stack
layers for ground/decoration/foreground; `scrollFactor` makes a layer a
parallax backdrop, `tintColor`/`opacity` shade it (night, fog of war).

**Collision without tile sprites.** Give the layer a `collisionGroup` and
list the blocking tile ids in `solid` (walls from every side) or `oneWay`
(platforms that only catch a rider falling onto them). Every mover that
names the group in `solidWith` is resolved against the cells under its
hitbox — rect and circle hitboxes, `swept` movers, `restitution`, `onGround`
and the `land` event (with no `other`, since a cell is not a sprite) all
work as against a solid sprite. Faces shared by two solid cells are not
faces at all, so sliding along a tiled floor never snags on the seams.
`findPath` sees the same cells: route around lakes and walls with
`groups: [layer.collisionGroup]` and no obstacle sprites. `setBlocked(col,
row, true|false)` overrides one cell (an invisible wall, a door that opens
without changing its art).

**Live edits.** `setTile(col, row, id)` swaps a cell — the art and its
solid flag change together, in the running scene (dig, build, open doors);
`getTile(col, row)` reads one back. `tileAt(x, y)` maps a tap to
`{ col, row, tile, solid, x, y }` (cell center), `cellAt(col, row)` the
reverse.

**Tiled.** Export a map as JSON and hand a layer's `data` straight over:
`cols: map.width, rows: map.height, firstGid: tileset.firstgid` — gid 0
becomes an empty cell and Tiled's flip bits are masked off. One
`createTileLayer` per Tiled layer, sharing the tileset sheet.

### Draw text

```javascript
var score = Game.createText({
    text: 'SCORE 0',
    x: 16, y: 40, anchorX: 0, anchorY: 0,
    scale: 3,                  // bitmap fonts size by scale
    screenFixed: true,         // stick to the surface, ignore the camera
    zIndex: 100
});
gameView.add(score);
score.text = 'SCORE 10';       // native re-layout next frame
```

Text objects ARE sprites: they z-sort (`zIndex`/`ySort`), tween
(`animate`), wobble (`idleAnimation`), tint, `flash()`, glow, fire touch
events (text buttons need no overlay views) and scroll with the camera —
all glyphs render as quads in the same batch, so a label costs one draw
call. With no `font`, a built-in monospace pixel font is used (combine
with integer `scale` values for crisp pixels). Custom fonts:

```javascript
// BMFont/AngelCode (.fnt text or JSON export, kerning included) — made
// by BMFont, Hiero, fontbm or tools/genfont.py
var font = Game.createFont({ font: 'assets/hud.fnt' });

// or a monospace grid image: cells row-major for ASCII 32..126
// (or pass `characters` for a custom set)
var font = Game.createFont({ image: 'assets/mono.png', charWidth: 9, charHeight: 15 });

var label = Game.createText({ font: font, text: 'HELLO' });
```

Multi-line text uses `\n` with `align: 'left'|'center'|'right'`;
`letterSpacing` (px) and `lineSpacing` (multiplier) tune the layout.
`maxWidth` (px) word-wraps automatically — dialog boxes need no
hand-broken `\n` lines, and updating `text` re-wraps (a word wider
than `maxWidth` overflows rather than breaking mid-word).
`tools/genfont.py` rasterizes any TTF into either format. The built-in
font covers ASCII 32..126 — stick to plain characters or ship a font
with more glyphs.

`screenFixed: true` works on any sprite, not just text: the sprite's
`x`/`y` become surface coordinates and camera position, zoom and shake
are ignored — HUDs, on-screen buttons, overlays. Touch events map back
automatically (see `text.js`: the score HUD stays put while the camera
follows the ball).

To put a label ON a sprite — a name tag, a health readout — attach it:

```javascript
var tag = Game.createText({ text: 'PLAYER 1', zIndex: 6 });
tag.attachTo(hero, { offsetY: -40 }); // 40 px above the hero's anchor
gameView.add(tag);
```

The tag follows the hero natively every frame (physics, tweens, drags,
moving platforms included) with no per-frame JS, fades along with the
hero (the target's opacity multiplies into attached sprites) and is
removed along with the hero — attached sprites never outlive their
target. `attachTo`
works on any sprite, not just text — see the Sprite methods reference.

### Depth in top-down scenes

`ySort: true` sorts sprites within the same `zIndex` by their **bottom
edge** (feet or trunk base) instead of a fixed order. Walk below a tree and
the player draws in front; walk above it and the player draws behind.
Give the player, trees and buildings the same `zIndex` with `ySort`, keep
ground tiles on a lower `zIndex`; see `topdown.js`.

### Debug HUD

The GameView's `debug` property turns on the two developer aids. It takes
a boolean or an object:

```javascript
var gameView = Game.createGameView({
  debug: true                                 // collision shapes (shorthand for { hitbox: true })
});

var gameView = Game.createGameView({
  debug: { hud: true }                        // performance HUD, default corner (top left)
});

var gameView = Game.createGameView({
  debug: { hitbox: true, hud: 'bottomRight' } // both; corners: topLeft, topRight, bottomLeft, bottomRight
});

var hudFont = Game.createFont({ image: 'assets/mono.png', charWidth: 9, charHeight: 15 });
var gameView = Game.createGameView({
  debug: { hud: true, hudFont: hudFont }      // print it in the game's own typeface
});
```

Reading `gameView.debug` back always returns the normalized object —
`{ hitbox: false, hud: 'bottomRight' }` — whichever form was written.
The sprite-level `debug` stays a plain boolean.

The HUD draws in screen space, after the camera effect, so it stays put
under scroll, zoom, `shake()` and `cameraEffect: 'glitch'`. It starts as
a compact line; **tap it** to expand into the full panel and tap again to
collapse. Taps that land on the panel never reach the sprites underneath.

Text is drawn with the same bitmap-font machinery as `createText`. With no
`hudFont` the HUD borrows the scene's built-in pixel font — the one
`createText` falls back to — so it uploads no texture of its own. Pass any
font from `createFont` to match the game's typeface. Glyphs scale in whole
steps of the font's native size, so a pixel font stays crisp.

The compact line shows `FPS`, `MS` and `DC`. Expanded:

| Label | Meaning |
|---|---|
| `FPS` | Frames per second over complete display intervals in the measurement window. Counts render work submitted by the engine. Physical presentation can differ on both platforms |
| `MS` | Average engine time per frame (tick + draw; a `maxFps` cap is not counted) |
| `P95` | 95th percentile of that per-frame time |
| `MAX` | Worst single frame in the window |
| `DROP` | Estimated missed render intervals based on the display clock and effective frame rate. The compositor can also skip a submitted frame |
| `SPRITES` | Sprites drawn / sprites in the scene |
| `EMITTERS` | Emitters in the scene |
| `PARTICLES` | Live particles across all emitters |
| `DRAWCALLS` | Draw calls for the scene (the HUD's own are excluded) |
| `TEXSWITCH` | Texture switches — each one costs a draw call |
| `UPDATE` | Time in the scene tick (physics, animations, tweens) |
| `TEXTURE` | Time spent uploading textures |
| `BATCH` | Time spent batching and drawing |
| `PRESENT` | **Apple only** — CPU time acquiring a Metal drawable and submitting presentation; not GPU execution time |
| `PRESENTFAIL` | **Apple only** — missing drawables and reported command errors |

`PRESENT` and `PRESENTFAIL` have no Android equivalent: `GLSurfaceView` swaps buffers
on its own thread after the renderer returns, so there is no point at
which the module could time the swap or read its result. The two rows are
absent there rather than shown as zeros.

The same numbers arrive in JS through the `performance` event, fired at
most once a second on the GameView. Android omits the `averagePresentMs`
and `presentFailures` keys instead of sending zeros:

```javascript
gameView.addEventListener('performance', function (e) {
  Ti.API.info(e.fps + ' fps, ' + e.averageCpuMs.toFixed(1) + ' ms, ' + e.drawCalls + ' draw calls');
});
```

Payload: `fps`, `averageCpuMs`, `p95CpuMs`, `maxCpuMs`, `averageUpdateMs`,
`averageTexturePrepareMs`, `averageBatchMs`, `averagePresentMs` (iOS),
`droppedFrames`, `presentFailures` (iOS), `sprites`, `visibleSprites`,
`emitters`, `particles`, `drawCalls`, `textureSwitches`, `surfaceWidth`,
`surfaceHeight`.

Telemetry is opt-in: with the HUD off and no `performance` listener attached,
the renderer skips telemetry timing and HUD drawing. The frame loop still
reads its simulation clock. `particles.js` and `camera.js` enable the HUD.

Android advances simulation using the display tick from `Choreographer`.
Apple uses `CADisplayLink.targetTimestamp`. A late wake-up on the render
thread does not by itself change the simulation step. After a pause the
first tick establishes a new baseline. During play, a gap advances the
scene by at most 100 ms before applying `timeScale`. The FPS counter uses
the full elapsed display interval, including missed ticks. For example,
61 consecutive frames span 60 intervals at 60 Hz.

## Learn from the examples

`example/app.js` launches the demos. Find the feature set closest to your game
and start with its entry file. Shared helpers provide the back control
(`example/backnav.js`), optional native action shortcuts (`example/keyboard.js`)
and Pool's portrait layout (`example/pool-viewport.js`). Back uses the action
bar Up arrow on Android and an overlay button on Apple.

| Demo | Shows |
|---|---|
| `inputmap.js` | Playable keyboard/mouse/gamepad actions, persistent instructions and native text-field focus |
| `basic.js` | Sheets, frame animations, drag/pinch/rotate and tween completion |
| `puzzle.js` | Multi-touch drag, snapping and tween-back |
| `flappy.js` | Gravity impulse, invisible trigger zones and wrapping parallax |
| `platformer.js` | Platform solids, one-way platforms, rider carrying, `maxFallSpeed`, camera follow, multi-touch controls and gamepad buttons |
| `volley.js` | Restitution, landing and a coarse AI timer |
| `racing.js` | `carMode`, drift, skid marks, checkpoints and laps |
| `racing-advanced.js` | Smooth follow camera, wheel profiles or arrows, variable or digital throttle, per-wheel grip and simulated suspension damage, tire smoke, turbo, gears, RPM and bundled WAV sounds |
| `cards.js` | Dealing, a fanned hand, selection tweens and idle wobble |
| `asteroids.js` | Thrust, angular velocity, wrapping, pooling, blend/flash effects and audio |
| `topdown.js` | A small sprite-built map, `ySort`, eight-way input and a decision timer |
| `skate.js` | Endless-runner pooling, carried terrain, parallax, particles and audio hooks |
| `pointclick.js` | Tap-to-walk with `findPath()` and `followPath()`, hotspots and `ySort` |
| `particles.js` | Continuous and burst emitters, a sprite target and HUD telemetry |
| `rhythm.js` | Pooled notes, native velocity, view `press` controls and audio feedback |
| `camera.js` | Two-axis follow with look-ahead, bounds, `zoomTo`, shake, camera effects, parallax and a `topRight` HUD |
| `display-scale.js` | Read surface dimensions and tap to place a pixel-aligned target |
| `rope.js` | A rope pinned to a sprite and a fixed-head rope with a tail weight |
| `flip.js` | Draw-only flips driven by direction and inverted gravity |
| `hitbox.js` | Global and per-sprite debug overlays with per-axis hitbox correction |
| `blend.js` | Normal/add/multiply/screen blending and `flash()` |
| `lighting.js` | Move a light across two ships, compare the mask under a bridge and switch lights off |
| `text.js` | Screen-fixed HUD, world labels, text buttons, wrapping and attachment |
| `swept.js` | Fast bullets with and without continuous collision |
| `path.js` | Looped/smoothed paths, one-shot paths and animation chains |
| `motion-replay.js` | Drag a ship, replay a saved segment or compare a live pass with its ghost |
| `raycast.js` | Line of sight, ledge probes and tap-fired hitscan |
| `queries.js` | `spritesInRect` under a draggable scanner, `spriteAt` picks and `spritesNear` blasts |
| `zones.js` | `collision`/`collisionend`, a pressure plate and contact removal |
| `demoscene.js` | Path-driven scrollers, glow, blend modes and music |
| `maze.js` | Raw/simplified A*, tap routing and timer-based re-pathing |
| `timescale.js` | Slow/frozen scenes and game-time versus real-time timers |
| `circles.js` | Rect/circle/rotated-rect contacts, `block` versus bilateral `push`, and `mass` |
| `slopes.js` | Rotated-rect ramp normals and restitution supplied by a surface |
| `push-boxes.js` | Launch balls or rotated blocks at different angles with equal and unequal masses |
| `plinko.js` | Circular pegs, swept balls, trigger slots and `solidimpact` audio |
| `pool.js` | Bilateral circle momentum, rails, pockets, damping and `solidimpact` |
| `drum.js` | Circular containment, contact impulses and `solidimpact` |
| `wind.js` | `gravityX` as wind and as top-down acceleration |
| `tilemap.js` | A 120x90 TileLayer, visible-cell rendering, cell collision, live edits, A* and HUD telemetry |
| `worldwrap.js` | `worldWrapX` camera, touch, collision, swept movement and a full-width TileLayer |

Keyboard shortcuts work while the game canvas has focus, including on Mac
Catalyst. They call the same functions as the existing controls. Native actions
aggregate bindings and ignore key repeat; there is no keyboard polling or
global capture. Window blur/close disables actions. Text fields and overlaid
native controls retain their input. Platformer and Volley route their mapped
gamepad buttons through the same actions; avoid adding a second button listener
for those actions.

| Demos | Keys |
|---|---|
| Platformer, Volley | Left/Right, A/D or J/L move; Space, Up, W or I jump; gamepad d-pad/left stick and A/up |
| Flappy, Flip | Space, Up or W flap/restart or invert gravity |
| Skate | Space, Up or W jump/restart |
| Plinko | Space or 1 drops one; 0 drops ten |
| Pool | R resets the table; mouse/touch still aims shots |
| Bingo Drum | Space shakes; T toggles tumble |
| Circle solids | Space shoots; D toggles debug shapes |
| Slopes | R resets; D toggles debug shapes |
| Trigger zones | Space or R removes/respawns the ball |
| Text | Space scores; R resets; N changes the dialog |
| Tile map | B toggles building; D toggles debug; mouse/touch chooses a destination or tile |
| Wind | Space drops a leaf; Left/Right or A/D changes wind |
| Particles, Blend | Space creates a centered burst or flashes the ships |
| Rhythm | A/S/D or Left/Down/Right hits the three lanes |
| Swept collision | Space shoots both lanes; Left/Right or A/D changes speed |
| Camera | Z/X zoom out/in; Space shakes |
| Time scale | 1/2/3/4 select normal, half, tenth or paused speed |

These demos do not cover every public member. In particular, there is no
dedicated demo for `wallhit`/`wallSlideSpeed`, resource `unload()`, every
gamepad event or every creation-time option.

Run the Android launcher with `ti build -p android --sdk 14.0.1.GA` from
`android/` (executes `example/app.js` on a device/emulator). For Apple, build
the module and copy `example/` into a Classic Titanium app's `Resources/`,
register the `iphone` module and add the indirect-input plist setting above
when testing a mouse. Configurable Input is listed on Mac only. Mobile
devices show the touch-ready examples in `example/app.js`.

In a Classic host, place `example/i18n/` at the project root as `i18n/`
so Titanium can resolve the English menu and demo strings. The Android
module runner uses `example/platform/android/res/values/examples.xml`.
Keep that resource in sync with `example/i18n/en/strings.xml`.
Run the launcher layout check with
`node --test --test-name-pattern='all launcher demos' tests/example-layout/layout.test.js`.

### Racing (Advanced)

Start with the same arrows, GAS and BRK as Racing. The original oval
is available in Racing. Racing (Advanced) opens on a circuit with S-bends
and hairpins. Its engine power, default top speed and wheelbase on dry
asphalt match Racing on a 1024 × 1024 surface without turbo.
Racing (Advanced) uses `grip: 5` to reduce sideways slip and
`maxLateralAcceleration: 1680` for wider turns at high speed.
Switch to **Wheel** or **Pedal** independently to compare inputs.
Reset keeps the controls you chose. Default top speed is 819.2 world
pixels per second at any zoom.

Tap **Max 100%** to lower the limit in five-point steps to 50%, then return to 100%.
The percentage limits top speed independently of throttle. It takes effect
during the run and stays selected across resets until
you close the demo. Engine power, steering and grip stay the same. Lower
surface limits still apply. Turbo temporarily raises the selected limit by 45%.
Try **Max 75%** with the arrows to practice the hairpins.

Tap **Closer** for a tighter view, **Full track** to see the entire circuit
and **Zoom in** to follow the car again. Switching views keeps your inputs, turbo and lap progress.
The selected view stays active across resets.

The camera starts in follow mode with a fixed orientation. Native
`follow` margins let the car move near the center of the play area.
The camera eases into turns and looks ahead in the direction of travel.
Resetting frames the starting line immediately.

Drag around the wheel to steer up to 120° per side by default. The front wheels turn
linearly up to 18° per side. The arrows apply the full 18° immediately.
The touch target is a square in the bottom left corner. You can start
a turn in the transparent space outside the rim. Only the wheel image
rotates. The angle readout turns cyan while you hold the wheel.
On Android, SDKs with `systemGestureExclusionRects` request priority over
the back gesture inside that square while the wheel is active. On older
SDKs, Android can still intercept a drag that starts at the screen edge.
Dragging along the rim turns the wheel one degree per degree of finger
travel. Short arcs inside the hub turn it more gently. Swiping straight
through the center holds the angle and resumes tracking on the far side.
Lifting your finger or cancelling the touch centers the wheel.
Start on the center badge to slide sideways. Half a wheel of travel reaches
full lock. Move up or down toward the rim to continue with a circular grip.
Tap the angle button beside **Arrows** to try 120°, 180°, 240° or 270° of
linear travel, or **Soft**, **Medium**, **Direct** and **Short** for a
neutral band with a progressive response. All reach the same front wheel angle.
Slide the pedal up for gas or down to brake and
reverse. Lift to release either control. **Arrows** and **Buttons** restore
the digital controls. See `example/racing-controls.js`.

Start to the right. Follow the cyan arrows through each checkpoint in order,
then cross the checkered finish line from left to right. White arrows mark
future checkpoints and green checks mark completed ones. The lap counter
shows how many checkpoints you have passed on the current lap.

Passing a later checkpoint first leaves the missing one highlighted.
Use **Full track** to find it, then drive through it in the indicated
direction. You keep the checkpoints already earned. Each checkpoint and
the finish line allow half a car width beyond the edge of the road.

Follow the arrows around the 2048 × 2048 circuit through
the S-bends on the right, the top straight and the two opposing hairpins.
Nine checkpoints cover the S-bends, the top straight, the hairpins,
the westbound straight after the second hairpin and the final turn.
The broad bottom turn leads back to the finish. The artwork and grass tests
share the centerline in `example/racing-circuit.js`. A single 2048 × 2048
PNG covers the playable area at one texel per world pixel. Look for the
red and white kerbs on the bends and the starting grid by the grandstand.
The demo loads the image directly without a canvas module. At low speed, the
tightest turns (226 px radius) need about 16° of front wheel angle,
or 107° on the steering wheel. Slow down before entering the hairpins.

At normal top speed the lateral acceleration limit allows a radius of
about 400 px on asphalt. Try short arrow presses or small steering angles.
The pedal percentage shows throttle input, while the speed readout shows
actual motion in world pixels per second.

Try the gravel strip on the top straight, then take the
asphalt beside it. Try driving along the seam with two wheels on each side.
The example samples the two axles in world space and sends a new contact
array only when a value changes. The engine applies traction, braking,
lateral grip and rolling drag at each wheel. Uneven forces turn the car.
Tap the surface readout to simulate suspension damage (red) or repair it.
Damage reduces lateral traction by 36% on all four tires. This is an example
rule, not a spring simulation. Resetting repairs the car.

```js
// Racing (Advanced), with the left tires on gravel and the right tires on asphalt.
const car = Game.createSprite({
    sheet: carSheet, width: 108, height: 108, carMode: true,
    enginePower: 901.12, maxSpeed: 819.2, grip: 5, drag: 0.8,
    wheelbase: 64.8, maxSteeringAngle: 18, maxLateralAcceleration: 1680,
    gearSpeeds: [0.32, 0.50, 0.68, 0.84, 1.15].map(r => r * 819.2)
});
view.add(car);
car.wheelContacts = [
    0.82, 0.72, 0.6, 1.1,  1, 1, 1, 0.8, // front
    0.82, 0.72, 0.6, 1.1,  1, 1, 1, 0.8  // rear
];
car.steering = 0.5;
car.throttle = 1;
// Read car.gear and car.engineRpm on a HUD timer. Use [] to clear wheelContacts.
```

See `terrain` in `example/racing-advanced.js` for the full calculation.
It averages the four speed limits and accounts for the grip multiplier
already applied by the engine when setting the cornering limit.
The demo changes grip,
drag, top speed and the lateral acceleration limit by surface. Grass slows
the car progressively and reduces grip while preserving checkpoint progress.
Over the first 90 px of grass, drag rises from 0.8 to 1.5 and the terrain
speed limit falls to 52% of the car's full speed. The lower of the selected
and terrain limits applies. Lateral grip changes over the first 30 px.
Four invisible walls
at the outer edge of the grass keep the car on the map. Steer along the
edge or reverse back onto the track. **Reset** restarts the run.
Turbo lasts 1.8 seconds on asphalt and recharges
after six seconds above 30 px/s on asphalt.

On asphalt, the rear tires leave marks when sideways speed exceeds
98.3 world pixels per second. The example sets `skidThreshold` to 12% of
normal top speed so turbo keeps the same threshold. This changes when
drift effects appear without changing grip or steering.

`example/racing-sound.js` plays the bundled WAV files with `ti.game` alone.
It crossfades two exhaust loops using native RPM and adjusts volume with
throttle. The engine is silent at rest and fades in over the first 15% of
top speed in either direction. Tire slip on asphalt, grass and gravel have
separate loops. Turbo and completed laps trigger one-shot effects. Run
`node tools/racing-sounds.js` to regenerate the seven samples.

Run `node --test tests/example-input/racing.test.js` for the control and race
tests. The assets are included. To regenerate the checkpoint markers, wheel, gravel, trackside
scenery, the circuit and Android string resources, run
`node tools/racing-assets.js` with `rsvg-convert` installed.

## Names and percentages

Anything that is a **ratio** takes `"50%"` as happily as `0.5`, and the **anchors**
take names. Numbers keep working exactly as before; this is additive.

```javascript
// These two sprites are identical.
Game.createSprite({ anchorX: 0, anchorY: 1, hitboxScaleY: 0.55, opacity: 0.8 });
Game.createSprite({ anchor: 'bottom-left', hitboxScaleY: '55%', opacity: '80%' });
```

`anchorX` takes `left`, `center`/`centre`/`middle`, `right`; `anchorY` takes
`top`, `center`/`centre`/`middle`, `bottom`; and `anchor` sets both from one of
the nine corners and edges —
`'top-left'`, `'bottom'`, `'center'`, `'right'` — in either order. Read `anchor`
back and you get the preset the sprite is on, or `'custom'`.

Percentages work on every ratio the engine exposes: `scale`, `scaleX`, `scaleY`,
`opacity`, `glowOpacity`, `scrollFactor`, `hitboxScale`, `hitboxScaleX`,
`hitboxScaleY`, `restitution`, `throttle`, `steering`, the emitter's
`startScale`, `endScale`, `startOpacity` and `endOpacity`, a rope's `damping`, a
sound's `volume`, and on the GameView `cameraScale`, `timeScale`,
`cameraEffectIntensity` and the four `follow` margins plus its `smoothing`.
TileLayer `opacity`, `scrollFactor` and `restitution` accept percentages too.

They do **not** apply to coordinates, sizes, degrees, speeds or the car model's
`grip` and `drag` — those are 1/s friction coefficients, not fractions, and a
percentage there would not mean anything.

Why it matters, with the case that prompted it. To give a prop a hitbox that
covers its lower half but still reaches the ground you write:

```javascript
sprite.anchorY = 1;          // pinned by its feet
sprite.hitboxScaleY = 0.55;  // colliding from mid-height down
```

Nothing in those two numbers says that, and the combination is easy to miss —
`hitboxScale` shrinks around the anchor, so moving the anchor is what lets the
box start lower without lifting off the ground. `anchor: 'bottom'` and
`hitboxScaleY: '55%'` say it out loud.

An invalid ratio or percentage logs a warning instead of throwing. At creation
time both platforms keep the default. On a later write, Android keeps the
current value while iOS resets that property to its default. Validate values in
app code rather than relying on either fallback.

## API reference

The tables in this section describe the API that works on both Android and
iOS. `R/W` means a live property, `read-only` means writes do not affect the
engine, and `creation` means the value must be passed to the factory. Every
`R/W` property may also be supplied at creation unless its row says otherwise.

Current platform differences:

- Pass `raycast()`, `spritesInRect()`, `spritesNear()` and `spriteAt()`
  groups as an array. Android also accepts loose group arguments, while
  iOS treats a non-array groups argument as no filter.
- Pass `animations` to `createSprite()`. iOS allows later assignment, Android
  does not. Android alone supports the animation definition's completion
  `frame`; both platforms support `frame` in `animate()`.
- Treat `TileLayer` `legend`, `firstGid`, `cols` and `rows` as creation-only.
  iOS has live setters for them; Android exposes only the resulting dimensions.
- An invalid ratio write keeps the current value on Android and resets the
  property to its default on iOS. Unknown blend/effect/shape names use their
  documented defaults on both platforms.
- Controller `keyCode` is an Android key code and is always `0` on iOS.
  Performance payloads add `averagePresentMs` and `presentFailures` only on iOS.
- Effect/music formats differ: Android supports WAV, MP3 and OGG; iOS supports
  WAV, MP3 and M4A.

### Module

| Factory | Returns |
|---|---|
| `createGameView(options)` | `GameView`, the Titanium view and native scene owner |
| `createSpriteSheet(options)` | `SpriteSheet`, a grid or TexturePacker texture |
| `createSprite(options)` | `Sprite` |
| `createSound(options)` | `Sound` |
| `createEmitter(options)` | `Emitter` |
| `createRope(options)` | `Rope` |
| `createTileLayer(options)` | `TileLayer` |
| `createFont(options)` | `Font` |
| `createText(options)` | `Text`, a `Sprite` backed by bitmap glyphs |

Tween easing constants are `EASE_LINEAR`, `EASE_IN`, `EASE_OUT`,
`EASE_IN_OUT`, `EASE_BOUNCE` and `EASE_ELASTIC`.

### GameView

| Member | Access | Default | Description |
|---|---|---|---|
| `add(object)` / `add([objects])` | method | — | Add Sprite/Text, Emitter, Rope or TileLayer objects. An array crosses the bridge once and is committed in one native scene update |
| `remove(object)` | method | — | Remove one object. Removing a Sprite/Text also removes its attached descendants recursively |
| `removeAllSprites()` | method | — | Remove Sprite/Text objects and their attachments only. Emitters, ropes and tile layers remain and must be removed separately |
| `pause()` / `resume()` | method | — | Stop or restart this view’s render loop independently of other views. The engine handles the app lifecycle automatically. A view paused with `pause()` stays paused when the app returns to the foreground. If you call `resume()` in the background, rendering waits until the app is active |
| `backgroundColor` | R/W | — | Native scene clear color |
| `maxFps` | R/W | `0` | Requested frame cap. `0` leaves display scheduling to the platform. On Android, a supported cap above 60 (for example, `maxFps: 90` or `maxFps: 120`) also requests that refresh rate while the view is visible and running. Android may choose a lower rate. An existing host window preference takes priority |
| `timeScale` | R/W | `1` | Multiplier for physics, animations, tweens, particles, timers and camera. `0` freezes those systems while rendering and touch continue |
| `surfaceWidth` / `surfaceHeight` | read-only | — | Current surface size in pixels |
| `inputMap` | R/W | `{}` | Contexts containing named actions and keyboard/mouse/gamepad bindings; invalid maps throw without replacing the current map |
| `inputContext` | R/W | `'gameplay'` | Active action context; `null` disables actions. Changing context releases active actions and requires a fresh press |
| `focusInput()` | method | — | Request canvas keyboard focus on the UI thread, without opening a software keyboard or globally capturing keys |
| `cameraX` / `cameraY` | R/W | `0` | World-space camera offset |
| `cameraScale` | R/W | `1` | Zoom around the view center. Writing it cancels a running `zoomTo` |
| `cameraBounds` | R/W | `null` | `{ minX, minY, maxX, maxY }`; `null` removes the clamp |
| `worldWrapX` | R/W | `null` | `{ minX, maxX }` enables a finite circular horizontal world. Invalid or non-positive intervals disable it. Horizontal camera bounds are ignored while it is active |
| `follow(sprite, options)` | method | — | Native dead-zone camera follow. Options: `topMargin` (`0.33`), `bottomMargin` (`0.7`), `leftMargin` (`0.35`), `rightMargin` (`0.65`), `smoothing` (`0`) and `maxY` (`0`). Horizontal follow starts only when a horizontal margin is supplied. Look-ahead: `lookAheadX` and `lookAheadY` (px, `0` = off) lead the target by that much in the direction it moves (tweens, paths and drags count as much as velocity), and `lookAheadSmoothing` (`0.08`, fraction of the remaining lead per 1/60 s, `0` = snap) eases the lead in and back out when the target stops. Every call resets omitted options to their defaults; a non-Sprite target clears follow |
| `stopFollow()` | method | — | Stop following without changing the current camera position |
| `zoomTo(scale, { duration, easing })` | method | `500` ms, `easeInOut` | Ease `cameraScale` to `scale` natively on the game clock and fire `zoomcomplete` (payload `scale`) on arrival. The scale is interpolated geometrically, so 0.5x to 2x passes 1x halfway. Follow and bounds keep running against the changing scale. A new call restarts from the current scale, and writing `cameraScale` cancels it. `duration: 0` applies the scale on the next frame |
| `shake({ strength, duration })` | method | `12` px, `400` ms | Offset the projection only; follow, bounds and touch mapping keep their normal coordinates |
| `raycast(x0, y0, x1, y1, groups)` | method | — | Return the nearest visible, non-`screenFixed` Sprite with a matching `collisionGroup`, or `null`. The hit is `{ x, y, distance, group, sprite, normal: { x, y } }`. Plain rectangles use their AABB; circles and `rotatedRect` hitboxes use their actual shape. TileLayer cells are not queried. Pass `groups` as an array for portable behavior |
| `spritesInRect(x, y, width, height, groups)` | method | — | Return every visible, non-`screenFixed` Sprite with a matching `collisionGroup` whose hitbox overlaps the world rect, in draw order, as `{ sprite, group, x, y }` rows. Negative sizes are normalized. Circles and `rotatedRect` hitboxes use their real shape, plain rectangles their AABB. Pass `groups` as an array for portable behavior |
| `spritesNear(x, y, radius, groups)` | method | — | Return every matching Sprite whose hitbox comes within `radius` px of the point, nearest first, as `{ sprite, group, x, y, distance }` rows. `distance` is measured to the hitbox center |
| `spriteAt(x, y, groups)` | method | — | Return the topmost matching Sprite whose hitbox contains the point as `{ sprite, group, x, y }`, or `null`. Unlike touch hit-testing it reads the collision shape and ignores `touchEnabled` |
| `findPath(from, to, options)` | method | — | Grid A* around visible, non-`screenFixed` tagged sprites and fully solid TileLayer cells. Returns `{ x, y }` waypoints or `null`. Options: `cellSize` (`32`), `groups` (all tagged obstacles), `clearance` (`0`), `bounds` (the surface), `diagonals` (`true`) and `simplify` (`true`). One-way cells remain walkable |
| `after(ms, callback)` | method | — | Run once after `ms` of game time and return a timer id. Without a callback, fires `timer` with that id |
| `every(ms, callback)` | method | — | Repeat on game time until cancelled. Fires at most once per frame and does not burst after a stall |
| `cancelTimer(id)` | method | — | Cancel an `after()` or `every()` timer |
| `cameraEffect` | R/W | `'none'` | `'none'`, `'tint'` or `'glitch'` |
| `cameraTint` | R/W | — | Color used by the tint camera effect |
| `cameraEffectIntensity` | R/W | `1` | Tint mix or glitch amount, 0..1 |
| `gamepads` | read-only | `[]` | Connected controllers as `[{ id, name }]` |
| `gamepad` | read-only | `null` | Most recently used controller snapshot: `{ id, name, leftX, leftY, rightX, rightY, l2, r2, buttons }` |
| `gamepadDeadzone` | R/W | `0.2` | Radial stick dead zone, clamped to 0..0.9 |
| `gamepadStickPress` / `gamepadStickRelease` | R/W | `0.5` / `0.4` | Left-stick direction press and release thresholds. Press is clamped to 0.1..0.95; release stays between 0.05 and press |
| `debug` | R/W | `false` | Boolean hitbox shorthand or `{ hitbox, hud, hudFont }`; `hud` accepts a boolean or a corner name. Readback is normalized; see [Debug HUD](#debug-hud) |

Events: `press`, `tap`, `release` (any touch; payload `x`, `y`),
`resize` (payload `width`, `height`), `timer` (payload `id` — only for
`after()`/`every()` calls made without a callback), `zoomcomplete`
(payload `scale`, when a `zoomTo` arrives), `performance`
(render telemetry, at most once a second, only while a listener is
attached — see [Debug HUD](#debug-hud)), and the controller events
`buttondown` / `buttonup` (payload `button`, `input`, `gamepad`,
`keyCode`; iOS reports `keyCode: 0`), `stick` (`stick`, `x`, `y`, `gamepad`; ~20 Hz), `trigger`
(`trigger`, `value`, `gamepad`; ~20 Hz), `gamepadconnected` /
`gamepaddisconnected` (`gamepad`, `name`) — see [Gamepads](#gamepads).

Keyboard events `keydown` / `keyup` carry `code`, `character` and
`modifiers: { shift, control, alt, meta }`. Mapped action events
`actiondown` / `actionup` carry `action` and `context`. See
[Configurable digital input](#configurable-digital-input) for focus, capture,
bindings and cancellation rules.

### SpriteSheet

The source options are creation-only: required `image`, `frameWidth`/`frameHeight`
**or** `atlas`, `smoothing` (default `true`) and `repeat` (default `false`).
`repeat` enables texture repeat for `tileRepeat` sprites. On Android's
OpenGL ES 2.0 backend it requires a power-of-two texture.

| Member | Access | Description |
|---|---|---|
| `frameCount` | read-only | Number of frames (`0` until a grid sheet is loaded) |
| `frameNames` | read-only | Sorted atlas frame names; empty for a grid sheet |
| `frameIndex(name)` | method | Index for an atlas frame name, `-1` if unknown |
| `unload()` | method | Permanently dispose the GPU texture on the render thread. There is no reload; remaining sprites that reference it stop drawing |

### Sprite

Sprite properties are live and R/W unless noted here. `animation`,
`attachedTo`, `drifting`, `gear`, `engineRpm`, `onGround`, `onWallLeft` and `onWallRight` are
read-only. `animations` is portable only as a `createSprite()` option: iOS
also accepts later assignments, while Android does not expose a setter.

| Area | Defaults |
|---|---|
| Transform | `x`, `y`, `rotation`, `zIndex`: `0`; `width`, `height`: sheet frame size; `scale`, `scaleX`, `scaleY`, `opacity`, `scrollFactor`: `1`; `anchor`: `'center'`; `visible`: `true`; `pixelSnap`, `screenFixed`, `ySort`, `flipX`, `flipY`: `false` |
| Sheet and touch | `sheet`: `null`; `frame`: `0`; no animations; `tileRepeat`: `false`; `draggable`, `pinchable`, `rotatable`: `false`; `touchEnabled`: `true` |
| Motion | `velocityX`, `velocityY`, `gravity`, `gravityX`, `linearDamping`, `angularVelocity`, `thrust`, `wrapX`, `wrapShift`: `0`; `maxSpeed`: `500`; `wrapAround`, `wrapWorldX`: `false` |
| Solids and collision | no groups; wall/ground flags: `false`; `wallSlideSpeed`: `0`; `restitution`: `0`; `impactThreshold`: `40`; `oneWay`: `false`; `carryRiders`: `true`; `solidMode`: `'block'`; hitbox scales: `1`; `hitboxShape`: `'rect'`; `swept`, `debug`: `false` |
| Car | `carMode`: `false`; `throttle`, `steering`: `0`; `enginePower`: `600`; `turnRate`: `200`; `wheelbase`: `0`; `maxSteeringAngle`: `30`; `maxLateralAcceleration`: `0`; `wheelContacts`: `[]`; `grip`: `4`; `drag`: `0.6`; `skidMarks`: `false`; `skidThreshold`: `0`; `gearSpeeds`: `[]`; `gear`, `engineRpm`: `0`; `carPhysics`: `'classic'`; `brakePower`, `maxLongitudinalAcceleration`: `0`; `steeringResponse`: `90`; `tractionControl`: `false`; `counterSteerAssist`: `0` |
| Idle and color | `idleAnimation`: `false`; `idleRotation`: `3`; `idleMovement`: `4`; `idleSpeed`: `1`; no tint or glow color; `glowBlur`: `0`; `glowOpacity`: `1`; `blend`: `'normal'` |

#### Transform

| Property | Description |
|---|---|
| `x`, `y` | Position of the anchor point, world px (surface px with `screenFixed`) |
| `width`, `height` | Drawn size in px; default: the sheet frame's size |
| `scale` | Sets `scaleX` and `scaleY` together (default 1) |
| `scaleX`, `scaleY` | Per-axis scale; negative values flip |
| `rotation` | Degrees, positive = clockwise |
| `anchorX`, `anchorY` | Anchor as a fraction of the size (default 0.5/0.5 = center) — position, rotation and scaling pivot here. Also takes names: `left`/`center`/`right` and `top`/`middle`/`bottom` |
| `anchor` | Both anchors from one preset: `'bottom-left'`, `'top'`, `'center'`… Reads back as the preset, or `'custom'` |
| `opacity` | 0..1 or `'50%'` (default 1); 0 also disables touch |
| `visible` | false hides the sprite and removes it from touch and collision |
| `pixelSnap` | Snap only the rendered anchor to the framebuffer pixel grid (default false); physics and live `x`/`y` stay subpixel floats |
| `screenFixed` | `x`/`y` become surface coordinates. Camera position, zoom and shake are ignored (HUDs, on-screen buttons). Hit testing and dragging use the original touch in surface pixels. Grabbing a sprite off-center preserves that offset even if the camera moves or zooms during the gesture. |
| `scrollFactor` | Parallax: how much camera travel (and shake) moves this sprite — `1` (default) normal world sprite, `0.5` half-speed background layer, `0` pinned to the view but still zooming around the view center (unlike `screenFixed`). Rendering and touch mapping only: `x`/`y`, physics and collisions stay in plain world coordinates |
| `zIndex` | Draw order (higher = in front) |
| `ySort` | Within the same `zIndex`, sort by bottom edge — top-down depth (see below) |
| `flipX`, `flipY` | Mirror the drawn frame only — position, anchor, physics and hit testing are unaffected, unlike negative scale |

#### Sheet & animation

| Property | Description |
|---|---|
| `sheet` | The SpriteSheet to draw frames from; no sheet = invisible trigger sprite |
| `frame` | Current sheet frame index (stops a running animation when set) |
| `animations` | Creation-only portable definitions: `{ frames, fps, loop }`. Android also accepts an optional completion `frame`; iOS currently ignores that key |
| `animation` | Name of the running animation (read-only) |
| `tileRepeat` | `true`/`'x'`/`'y'` — tile the frame at native size instead of stretching; sheet needs `repeat: true` and a frame spanning the whole texture |

#### Touch behaviors

| Property | Description |
|---|---|
| `draggable` | Native drag & drop |
| `pinchable` | Two-finger scale while held |
| `rotatable` | Two-finger rotate while held |
| `touchEnabled` | false = touches pass through to sprites underneath |

#### Physics

| Property | Description |
|---|---|
| `velocityX`, `velocityY` | px/s, integrated every frame |
| `gravity` | px/s² applied to `velocityY` |
| `maxFallSpeed` | Terminal velocity in px/s: downward `velocityY` is capped here each frame after gravity and damping (0 = uncapped, the default). Upward speed is never touched, so a jump keeps its takeoff speed while a long drop stops accelerating. A strong `gravity` then gives a snappy arc without the player outrunning the collision sweep on the way down |
| `gravityX` | px/s² applied to `velocityX` — wind, conveyors, a top-down game whose "down" is sideways. `gravity` stays the vertical one; this is its sibling, not half of a vector |
| `linearDamping` | Speed attenuation coefficient in 1/s (0 = none, the default; ~0.6 ≈ a pool ball on felt). Each step retains `max(0, 1 - linearDamping * dt)` of the velocity. The car model also has its own `drag`. The 4 px/s rest cutoff stops coasting and blocked bodies, while effective thrust, gravity or powered car input can build velocity from rest |
| `maxSpeed` | Speed cap in px/s for `thrust` and `carMode` (default 500) |

Damping still applies while the sprite accelerates. Unopposed acceleration
can build velocity below the rest cutoff. The scene completes the decision
after solid resolution: cancelled forces or a force pressing against a
surface do not keep residual coasting motion alive. This is a low-speed rest
policy; the integration formula still depends on the time step.
Run `python3 tests/test_linear_damping.py` for the Java and Objective-C scalar
fixtures (Objective-C requires macOS). They compile production update and
post-contact methods, with contacts modeled by velocity projection and
rendering/animation collaborators stubbed. Scene contact behavior needs a
device test as well.

#### Solids

| Property | Description |
|---|---|
| `solidWith` | Groups whose sprites — and tile layers' solid cells — block this one's movement (push-out along the axis of least penetration) |
| `onGround` | true while standing on a solid (read-only — gate jumps on it) |
| `onWallLeft` / `onWallRight` | true while pressed against a solid's side this frame — a rect pushed out horizontally, or a circle/OBB contact whose normal is mostly horizontal (read-only — gate wall jumps on them; a wall only counts while movement pushes into it) |
| `wallSlideSpeed` | Wall slide: while `onWallLeft`/`onWallRight`, downward velocity is capped at this many px/s, so a player holding into a wall clings and drifts down instead of dropping (0 = off, the default). Native, no per-frame JS |
| `restitution` | Bounciness of a contact: 0 = stop dead, 1 = give it all back. It reads off **both** sides — the springier of the two surfaces decides, the way Box2D mixes it — so a bouncy floor can be given `restitution: 0.5` and everything that lands on it rebounds, without touching the riders. Every solid defaults to 0, so a scene that never sets it on a surface behaves exactly as it always did: the mover's own value is the whole answer. The same mix applies between two `solidMode: 'push'` bodies, weighted by their `mass`. Small bounces are damped to a stop instead of buzzing, so below a low closing speed a body settles and grounds rather than reflecting |
| `mass` | Weight of a `solidMode: 'push'` body relative to its partner's (default `1`, only the ratio matters). Separation and the exchanged impulse are shared by inverse mass, so a `4` that runs into a resting `1` keeps most of its speed and sends the `1` off faster than it arrived, while two equal masses swap as before. Ignored against `'block'` walls and `'contain'` boundaries, which are immovable whatever the mover weighs. Non-positive values are ignored |
| `impactThreshold` | Minimum compensated relative normal speed in px/s for this receiver's `solidimpact` event (default 40, minimum 0). The pair rearms only after more than 100 ms of confirmed separation in game time; thresholds and gates are independent on both participants |
| `oneWay` | As a solid: catches landings on the top edge only — pass-through from below and sideways |
| `carryRiders` | As a solid: riders inherit this sprite's movement (default true); false for world-scroll terrain |
| `solidMode` | As a solid: `'block'` (default — an immovable wall, what every solid did before this existed), `'contain'` (inward circular boundary: matched circles are kept *inside* its circumference instead of outside — drums, bowls, lottery cages) or `'push'` (a body in its own right: a matched body and this one share the separation and exchange momentum along the contact normal, weighted by `mass`). Containment requires two circles. Unknown values fall back to `'block'`. For bilateral push, **both** sprites must be `'push'` with `'circle'` or `'rotatedRect'` hitboxes in any combination and **each must list the other's `collisionGroup`** in its own `solidWith`, or the pair falls back to one body shoving an immovable one. `'contain'` is one-directional — only the ball lists the drum |

#### Collision

| Property | Description |
|---|---|
| `collisionGroup` | This sprite's group tag (what others test against) |
| `collidesWith` | Groups that fire `collision`/`collisionend` events on overlap (an array, or a single group name) |
| `hitboxScale` | Shrinks the hitbox **around the anchor** (default 1, or `'80%'`); slightly small hitboxes feel fairer. Pair it with `anchor` to move which edge stays put. Collision only — the touch area stays the full drawn frame |
| `hitboxScaleX` / `hitboxScaleY` | Per-axis corrections multiplied on top of `hitboxScale` (default 1), for art that fills its frame by a different fraction on each axis; ignored by circle hitboxes |
| `hitboxShape` | `'rect'` (default), `'circle'` or `'rotatedRect'`. Circles bounce off solid corners along the contact normal, and a circle solid is resolved as a circle instead of its bounding box. `'rotatedRect'` keeps the collision rect **turned with the sprite** (an oriented bounding box, OBB) instead of re-boxing it square to the screen every frame — a tilted platform or a diamond post is then hit on its real face, with the normal perpendicular to it. Only matters once `rotation` is non-zero; it costs a little more per test, which is why plain `'rect'` stays the default |
| `swept` | Movement is collision-tested as a path. `collidesWith` uses circular sweeps for circle pairs, rounded-box sweeps for circle/rectangle pairs, and AABB sweeps for rectangle pairs. `solidWith` blocking retains its separate sweep implementation |
| `debug` | Draw this sprite's collision shapes and anchor |

#### Car physics

See the [optional dynamic tire model](#dynamic-tire-model) for wheel slip, braking, driver assists and telemetry.

| Property | Description |
|---|---|
| `carMode` | Enables the arcade car model (rotation 0 = facing up) |
| `throttle` | -1 (brake/reverse) .. 1 (gas) |
| `steering` | -1 (left) .. 1 (right) |
| `enginePower` | Forward acceleration, px/s² (default 600) |
| `turnRate` | deg/s at full steering and speed (default 200), used when `wheelbase` is zero |
| `wheelbase` | Distance between axles in world pixels. Positive values enable bicycle steering. Zero (default) restores `turnRate` |
| `maxSteeringAngle` | Front wheel angle in degrees at full lock, from 0 up to but excluding 90 (default 30) |
| `maxLateralAcceleration` | Cornering acceleration limit in world px/s² with positive `wheelbase`. Zero (default) disables it. With `carPhysics: 'dynamic'`, the limit applies at any `wheelbase`, and zero uses 600 px/s². Accepts finite nonnegative numbers at creation or later |
| `grip` | Lateral friction, 1/s (default 4) — lower = more drift |
| `drag` | Longitudinal friction, 1/s (default 0.6) |
| `skidMarks` | Rear tires leave fading marks while drifting |
| `skidThreshold` | Lateral px/s that counts as drifting; 0 = auto (20% of `maxSpeed`) |
| `drifting` | true while lateral speed exceeds the threshold (read-only) |
| `wheelContacts` | With `carMode` and a positive `wheelbase`, supply 16 numbers in groups of four (drive, brake, grip, drag) for front left, front right, rear left and rear right. Assign `[]` to clear. With `carPhysics: 'dynamic'`, contacts also apply when `wheelbase` is zero, but they do not turn the car. See [Racing (Advanced)](#racing-advanced) for a mixed surface |
| `gearSpeeds` | Forward speed at redline for each simulated gear in px/s. An empty array disables the gauges |
| `gear` | Simulated automatic gear (read-only). Reverse is -1, neutral is 0 and forward gears start at 1 |
| `engineRpm` | Simulated engine speed in revolutions per minute (read-only). Both gauges read 0 with `carMode` off or no gears configured |

Set `wheelbase` to steer by curvature. The front wheel angle is
`steering * maxSteeringAngle` with the input limited to ±1. The turn
radius is `wheelbase / tan(angle)` in the absence of lateral slip.
For example, `wheelbase: 32, maxSteeringAngle: 23` gives a radius of
about 75 px at full lock and 157 px at half lock. Higher speed covers
the same arc sooner. Reversing flips the turn and a stationary car
doesn't rotate. Both properties are live and ignore invalid values.

For wider turns at speed, set `maxLateralAcceleration` to the square of
your target speed divided by the minimum turn radius at that speed.
For example, at 248 px/s a limit of 410 px/s² gives a steady radius of
about 150 px at full lock with the geometry above. At 94 px/s the same
car still follows the 75 px circle. The requested wheel angle stays the same.

This is an arcade approximation. Steering follows the bicycle model until
demand reaches 80% of the limit. It blends smoothly to full saturation
at 120% of the limit. Excess demand lets the body turn ahead of the velocity.
`grip` damps this sideways motion. Centering stops the body's steering
immediately while existing slip settles. The limit applies to steering,
not external impulses. With this option the speed cap includes sideways
motion. Omitting the limit preserves both previous steering modes.

For a tachometer or engine sound, supply a strictly increasing array of
positive, finite numbers. Assign a new array to change it. The sprite
copies the values and ignores invalid assignments. The example uses the
`ra_gear` format string from `example/i18n/en/strings.xml`.

```js
var car = Game.createSprite({
    sheet: carSheet, carMode: true, maxSpeed: 500,
    gearSpeeds: [160, 250, 340, 420, 575]
});
gameView.add(car);
gameView.every(100, function () {
    gauge.text = String.format(L('ra_gear'), car.gear, car.engineRpm);
});
```

The gauges use forward speed, excluding sideways drift. Below 1 px/s
in either direction the engine idles in neutral at 900 RPM. RPM rises
linearly to 7500 at the current gear's reference speed. The car shifts
up at that speed and shifts back down below 80% of the lower gear's
reference. Reverse uses 40% of the last reference. Changing `maxSpeed`
for a boost or rough ground leaves the references intact. These readings
never change the car's acceleration, steering or speed limits.

#### Newtonian flight

| Property | Description |
|---|---|
| `thrust` | Acceleration along the current heading, px/s² (capped at `maxSpeed`) |
| `angularVelocity` | Spin in deg/s |
| `wrapAround` | Leaving one screen edge re-enters from the opposite one (Asteroids) |
| `wrapWorldX` | Participate in the GameView's circular `worldWrapX` interval. Native movement normalizes `x`; rendering, touch, sprite overlap/solid resolution and swept movement choose the nearest periodic image when both sprites participate. A TileLayer repeats only when it starts at `minX` and spans the full interval. `worldWrapX` takes precedence over `wrapAround`, `wrapX` and `wrapShift` for participating sprites; `screenFixed` is excluded |

#### Wrap / loop

| Property | Description |
|---|---|
| `wrapX`, `wrapShift` | Seamless scroll looping: when `x` passes `wrapX`, it jumps by `wrapShift` — parallax layers with no JS in the loop |

#### Idle wobble

| Property | Description |
|---|---|
| `idleAnimation` | Gentle organic sway around the base transform |
| `idleRotation` | Wobble amplitude in degrees (default 3) |
| `idleMovement` | Drift amplitude in px (default 4) |
| `idleSpeed` | Frequency multiplier (default 1) |

#### Color & effects

| Property | Description |
|---|---|
| `tintColor` | Multiplies the frame's colors, e.g. `'#ff5252'` (team colors, day/night shading); `null` or `'#fff'` = art unchanged |
| `glowColor` | Glow tint, e.g. `'#ffc94d'` — a tinted, blurred silhouette drawn behind the sprite (selection highlights, power-ups); follows shape, rotation and opacity. Draws nothing on its own: `glowBlur` defaults to `0`, so set the radius with the color |
| `glowBlur` | Glow fade distance in px (a Gaussian blur with sigma = `glowBlur / 2`, fully opaque at the sprite edge and faded out about `glowBlur` px away); `0` = off. An active glow costs 2 extra draw calls per sprite per frame (shader switches) — fine for a few highlights, not for every coin on screen |
| `glowOpacity` | Halo strength 0..1, tweenable via `animate` — fade a glow in/out without touching the blur |
| `blend` | `'normal'`/`'add'`/`'multiply'`/`'screen'` — `add` brightens the backdrop instead of covering it (glows, fire, lasers), `multiply` darkens it (shadows, stains), `screen` lightens softly without blowing out to white (fog, soft light); costs one batch flush per mode change, so group same-blend sprites by `zIndex` |

#### Experimental sprite lighting

Open **Sprite lighting** and tap either ship. Compare the left ship
(`litBase`) with the right one (`litBody`). The moving primary beam passes
below the bridge. Tap the bridge to light it from above, then switch
both lights off to see the original night tint. In `example/lighting.js`
the lower beam runs on `followPath` while the upper beam uses a tween.
To rebuild the soft alpha texture, run
`rsvg-convert tools/spotlight.svg > example/assets/spotlight.png`.

The lighting pass adds six optional values of `blend` for sprites on Android and iOS. The example lets you tap the meadow in Blend & flash to compare the original rows with moving lights.

```js
// Add the background, lower light, bridge and upper light in layer order.
const spot = Game.createSpriteSheet({
    image: 'assets/spotlight.png', frameWidth: 256, frameHeight: 256
});
const beam = Game.createSprite({ sheet: spot, x: 120, y: 280, zIndex: 2 });
ground.tintColor = '#131f42';
ground.blend = 'lit';
beam.blend = 'light';
bridge.blend = 'litCover';
bridge.tintColor = ground.tintColor;
bridge.zIndex = 3;
view.add(beam);
const accent = Game.createSprite({
    sheet: spot, x: 260, y: 300, zIndex: 4, blend: 'lightAccent'
});
view.add(accent);
view.addEventListener('tap', e => accent.animate({ x: e.x, y: e.y, duration: 220 }));
```

- A visible `light` contributes its texture alpha times its effective opacity to a shared screen-space mask. Overlapping beams combine by source-over alpha. A bright lens keeps its glow in the scene.
- A `lit` sprite interpolates between its tint and the original texture color with weight `min(1, 2.8 * maskAlpha)`. Its opacity stays unchanged. Sprites with ordinary blending, including HUD elements, keep their existing colors.
- A `lightAccent` source contributes to the same alpha mask as a `light`. The RGB channels retain the coverage of primary lights alone.
- A `litBase` sprite receives primary light across its entire frame. Secondary light fades in from 66% to 83% of its height, measured from the top of the artwork before rotation and flipping. Weak secondary light gets up to 2.2 times its original weight. The gain falls smoothly to one at full exposure and applies only to the difference between combined and primary coverage. For example, set a car body to `litBase`, streetlights to `light` and headlights to `lightAccent`. The headlights illuminate the whole road and the rear third of each car. Both types of source share one mask pass.
- A `litBody` sprite accepts secondary light across the frame wherever the mask has coverage. Its response to this light is strongest at the base and sides, softer near the top and weakest in the center. Use it for a top-down vehicle with its front facing up. Primary lights, opacity and the mask pass are unchanged. The blend example shows both receivers side by side.
- A `litCover` receives light and clears earlier contributions in proportion to its own alpha. Draw ground lights below the cover and upper lights above it. The single mask supports opaque decks with transparent margins. It does not simulate shadows, depth or separate lighting for translucent floors.

The renderer draws visible sources and covers into one reusable target at a quarter of each screen dimension. It skips this pass when no light is visible. The performance HUD counts these draws. The main scene retains full resolution. On a build without this extension, unknown blend names fall back to normal rendering. Use a matching native build on each platform.

#### Methods

| Method | Description |
|---|---|
| `play(name, options)` | Start the named sheet animation; returns false for unknown names. `options.then` (a name or array of names) chains natively: each queued animation plays as the previous non-looping one finishes — a looping animation ends the chain |
| `stop()` | Stop the running sheet animation (the current frame stays); also drops any queued chain |
| `followPath(points, options)` | Walk the sprite along `points` (`{x, y}` objects or `[x, y]` pairs) natively at `options.speed` px/s (default 100); `loop` = closed circuit, `rotate` = face along the path, `smoothing` = corner radius in px. Fires `pathcomplete` when a non-looping run ends; `followPath(null)` stops in place. Needs at least two points — fewer logs a warning and clears the path instead of parking the sprite there |
| `attachTo(target, options)` | Pin this sprite to another sprite natively: every frame (after physics and solid resolution) its position becomes the target's final position plus `options.offsetX`/`offsetY` — name tags, health bars and shadows track their owner with no per-frame JS. `rotate: true` also copies the target's rotation and swings the offset around it (turrets, hats). While attached, direct `x`/`y` writes, velocity and position tweens are overwritten (an active drag wins until the finger lifts); attaching a `screenFixed` sprite to a world sprite (or the reverse) converts coordinates automatically; the target's `opacity` multiplies into attached sprites, so fading the owner (opacity tweens included) fades its tags too, without touching their own `opacity` — and that inherited value goes through the hit test as well, so an owner at `opacity: 0` leaves an attached text button untappable. `attachTo(null)` detaches. Removing the target sprite also removes every sprite attached to it (recursively — a chain goes with it); `detach()` first to keep one alive |
| `detach()` | Release the sprite where it is — `x`/`y` are writable again. The read-only `attachedTo` property returns the current target sprite, or null |
| `animate(options)` | Native tween of `x`, `y`, `scale`/`scaleX`/`scaleY`, `rotation`, `opacity`, `glowOpacity` with `duration`/`delay` (ms) and `easing` (`EASE_*` constants); an optional `frame` is set once it finishes; fires `complete` |
| `clearTweens()` | Cancel all running tweens (values stay where they are) |
| `flash(color, duration)` | Fill the sprite's silhouette with `color` (default white) and fade it out over `duration` ms (default 150), all natively — the damage/invincibility flash a multiplicative `tintColor` can't do (white tint = no change) |

#### Events

| Event | Payload | When |
|---|---|---|
| `press` | `x`, `y`, `touchX`, `touchY` | Finger down on the sprite |
| `release` | `x`, `y` | Finger up/cancel after a press (fires after `tap`/`dragend`) |
| `tap` | `x`, `y`, `touchX`, `touchY` | Quick touch without movement |
| `dragstart` | `x`, `y` | Drag exceeded touch slop |
| `drag` | `x`, `y` | Throttled to ~10 Hz while dragging |
| `dragend` | `x`, `y` | Finger lifted; sprite already moved natively |
| `pinch` | `scaleX`, `scaleY` | While two-finger scaling |
| `rotate` | `rotation` | While two-finger rotating |
| `animationcomplete` | `animation` | Non-looping sheet animation finished (also fires per finished step of a `then` chain) |
| `complete` | final transform values | Tween finished |
| `pathcomplete` | `x`, `y` | Non-looping `followPath` run reached the end |
| `collision` | `group`, `other`, `x`, `y` | Overlap with a `collidesWith` group began |
| `collisionend` | `group`, `other`, `x`, `y` | That overlap ended (separation — also when the partner is removed or hidden) |
| `land` | `x`, `y`, optional `other`, optional `group` | Landed on top of a `solidWith` solid; TileLayer cells omit `other` and `group` |
| `wallhit` | `side` (`'left'`/`'right'`), `x`, `y`, `other` (the solid), `group` | Started pressing against the side of a `solidWith` solid, or switched to the other side (`other`/`group` are absent for tile-layer walls) |
| `solidimpact` | `group`, `other`, `x`, `y`, `contactX`, `contactY`, `normalX`, `normalY`, `speed`, `restitution` | A sprite-to-sprite `solidWith` response met this sprite's threshold. `x`/`y` is the receiver position; both events share the contact point and speed, carry opposite normals, identify the other sprite's group, and use the effective mixed restitution. `other` can be `null` if its proxy was released before event delivery. Tile cells do not emit it |

### Sound

`url` is required and creation-only. `music` (default `false`) also works only
at creation because it selects the effect or music backend. `volume` and
`loop` are live.

| Member | Access | Default | Description |
|---|---|---|---|
| `play()` | method | — | Start playback. Effects overlap and a play requested while loading is queued |
| `pause()` | method | — | Pause; the next `play()` resumes from that position |
| `stop()` | method | — | Stop and rewind |
| `volume` | R/W | `1` | Volume from 0 to 1 |
| `loop` | R/W | `false` | Repeat until stopped |
| `music` | read-only | `false` | Backend selected at creation |

### Font

Source and filtering options are creation-only. Pick one source:

| Source | Creation options |
|---|---|
| BMFont | `font` (`.fnt` AngelCode text or JSON; kerning supported). The page image loads next to the descriptor unless `image` overrides it |
| Grid | `image`, `charWidth`, `charHeight`, and optional `characters` (default ASCII 32..126) |
| Built-in | No source options; uses the embedded 9x15 pixel font, also used when parsing fails |

The built-in font uses Press Start 2P, with 9x15 cells and the same ASCII
character order. It also includes `ÁÉÍÓÚÜÑáéíóúüñ¿¡ÄÖäößËÏëïÈèÊêÀà`.
These are precomposed characters; combining accents are not supported by
this font. Capital sharp S (`ẞ`) is absent from the source TTF; use `SS`
for uppercase German text. Custom grid fonts still default to ASCII only.

Rebuild the embedded image on both platforms with:

```sh
uv run --with pillow --with fonttools python tools/build_default_font.py
```

The source TTF and its SIL Open Font License are in `tools/default-font/`.

`smoothing` defaults to `true`; the built-in font stays crisp. `lineHeight` is
read-only and reports the natural line height in pixels. `unload()` permanently
disposes the glyph texture just like `SpriteSheet.unload()`. Generate either
custom format from a TTF with `tools/genfont.py`.

### Text

Everything from **Sprite** (text objects are sprites — tint, tweens,
touch, `screenFixed`, ...) plus:

| Member | Access | Default | Description |
|---|---|---|---|
| `text` | R/W | `''` | String to draw; `\n` breaks lines. Updates re-layout natively |
| `font` | R/W | built-in | Font object; `null` restores the embedded font |
| `align` | R/W | `'left'` | Multi-line alignment: `'left'`, `'center'` or `'right'`; invalid names become `'left'` |
| `letterSpacing` | R/W | `0` | Extra pixels between glyphs; negative values tighten |
| `lineSpacing` | R/W | `1` | Multiplier on the font's line height |
| `maxWidth` | R/W | `0` | Word-wrap width in font-space pixels; `0` disables wrapping |
| `width` / `height` | read-only | laid-out size | Derived from the glyph layout; scale the sprite to change displayed size |

There is no font-size property. Use the Sprite `scale`; `maxWidth` is measured
before that scale is applied.

### Emitter

Add/remove via `gameView.add(emitter)` / `remove(emitter)`, like sprites.
All properties are live. `tint` is write-only; the others read back their
current native values.

| Property | Default | Description |
|---|---|---|
| `sheet`, `frame` | `null`, `0` | Shared particle frame |
| `x`, `y` | `0`, `0` | Fixed origin; ignored while `target` is set |
| `target` | `null` | Sprite to follow; set `null` to detach |
| `offsetX`, `offsetY` | `0`, `0` | Offset from the target |
| `zIndex` | `0` | Emitters draw above sprites at the same z-index |
| `rate` | `0` | Particles per second while `emitting` |
| `emitting` | `true` | Enable continuous emission |
| `lifetime` | `800` | Lifetime in milliseconds |
| `speed` | `100` | Initial px/s, randomized between 50% and 100% |
| `angle`, `spread` | `0`, `360` | Clockwise emission direction and cone width in degrees; 0 points up |
| `gravity` | `0` | Vertical acceleration in px/s² |
| `size` | `0` | Base width in pixels; `0` uses the frame width |
| `startScale`, `endScale` | `1`, `1` | Scale interpolation over the lifetime |
| `startOpacity`, `endOpacity` | `1`, `0` | Opacity interpolation over the lifetime |
| `tint` | white | Write-only particle tint |
| `blend` | `'normal'` | `'normal'`, `'add'`, `'multiply'` or `'screen'`; invalid names become `'normal'` |
| `maxParticles` | `200` | Pool size, capped at 1000 |

Methods: `emit(n)` (one-shot burst on top of `rate`), `clear()` (kill all
live particles).

### Rope

Add and remove a Rope through the GameView. Every property below is live and
R/W except `endX` and `endY`.

| Property | Default | Description |
|---|---|---|
| `sheet`, `frame` | `null`, `0` | Frame drawn along every link |
| `segments` | `10` | Number of links |
| `segmentLength` | `30` | Link length in pixels |
| `maxLength` | `0` | Maximum head-to-tail distance when a tail is attached; `0` disables the tether |
| `thickness` | `10` | Drawn width in pixels |
| `gravity` | `1500` | Vertical acceleration in px/s² |
| `damping` | `0.98` | Velocity retained per step |
| `iterations` | `3` | Constraint passes per frame; higher values are stiffer and cost more |
| `head` | `null` | Sprite pinned to the first point. Without one, `x`/`y` are the fixed anchor |
| `tail` | `null` | Sprite pinned to the last point |
| `x`, `y` | `0`, `0` | Fixed head anchor when `head` is `null` |
| `zIndex` | `0` | Draw order |
| `visible` | `true` | Rendering toggle |
| `endX`, `endY` | — | Read-only live position of the final rope point |

With a `tail`, `maxLength` also pulls the endpoint sprites back inside the
limit and cancels their outward velocity. The end not being dragged yields,
which lets either endpoint tow the other.

At zero game delta, rope nodes and their previous positions stay unchanged;
constraint relaxation and tether response wait until time advances. A new
rope still initializes its geometry so it can render in a paused scene.
Run `python3 tests/test_rope_pause.py` for the Java and Objective-C update
fixtures (Objective-C requires macOS). These test node history and tether
state without a renderer.

### TileLayer

Add/remove via `gameView.add(layer)` / `remove(layer)`. Draws under
sprites of the same `zIndex`. Grid edits take effect on the next frame.

| Group | Members | Access and defaults |
|---|---|---|
| Grid data | `data` | Live write-only input: nested numeric rows, strings decoded with `legend`, or a flat row-major array sized by `cols`/`rows`. `-1` and unmapped characters are empty |
| Grid structure | `legend`, `firstGid`, `cols`, `rows` | Creation-only for portable code. `firstGid` defaults to `0`; `cols`/`rows` read back from the parsed grid. iOS exposes live setters, Android does not |
| Derived size | `width`, `height` | Read-only world dimensions |
| Placement | `x`, `y`, `tileWidth`, `tileHeight`, `zIndex`, `scrollFactor` | Live R/W. Positions and z-index default to `0`; tile sizes default to the sheet frame; `scrollFactor` defaults to `1` |
| Look | `sheet`, `visible`, `opacity`, `tintColor` | Live R/W. Defaults: `null`, `true`, `1`, white |
| Collision | `collisionGroup`, `solid`, `oneWay`, `restitution`, `debug` | Live R/W. `solid`/`oneWay` accept tile ids or legend characters. Defaults: no group or ids, restitution `0`, debug `false` |

Methods: `getTile(col, row)` (id or -1), `setTile(col, row, id)` (the
solid flag follows the id lists), `isBlocked(col, row)`, `setBlocked(col,
row, blocked)` (per-cell override until the next `data`, `solid` or `oneWay`
change),
`tileAt(x, y)` → `{ col, row, tile, solid, x, y }` or `null` (world point →
cell, `x`/`y` = cell center), `cellAt(col, row)` → the same for a cell.

`findPath()` uses fully solid cells from matching layers. One-way cells remain
walkable. TileLayer cells do not participate in `raycast()`, do not fire
`collision`/`collisionend`, and do not emit `solidimpact`.

## Architecture & source layout

```
android/src/ti/game/
├── TiGameModule.java        Module entry; easing constants
├── GameViewProxy.java       createGameView() — owns the Scene
├── TiGameView.java          TiUIView wrapping GLSurfaceView + lifecycle
├── GameSurfaceView.java     Keeps a paused GL thread idle while other views render
├── SpriteProxy.java         createSprite() — JS-facing sprite API
├── SpriteSheetProxy.java    createSpriteSheet() — grid or atlas
├── SoundProxy.java          createSound() — SoundPool effect or MediaPlayer music
├── EmitterProxy.java        createEmitter() — JS-facing particle emitter
├── RopeProxy.java           createRope() — JS-facing Verlet rope
├── TileLayerProxy.java      createTileLayer() — JS-facing tile map layer
├── FontProxy.java           createFont() — BMFont, grid or built-in
├── TextProxy.java           createText() — JS-facing text sprite
├── Values.java              Shared parsing for ratios and named anchors
└── engine/                  Pure native engine (no per-frame bridge use)
    ├── Scene.java           Scene graph, solids, collisions, wrapping
    ├── ParticleEmitter.java Pooled particles: spawn, integrate, fade, draw
    ├── Rope.java            Verlet chain: integrate, constrain, draw
    ├── TileLayer.java       Tile grid + cell flags: visible-cell draw, solids
    ├── SoundEngine.java     Shared SoundPool + audio lifecycle
    ├── Sprite.java          State + physics/animation/tween/idle ticking
    ├── TextSprite.java      Sprite subclass: glyph layout + text state
    ├── BitmapFont.java      Glyph metrics + kerning over a SpriteSheet
    ├── DefaultFont.java     Embedded built-in pixel font (9x15 grid)
    ├── SpriteSheet.java     Texture + UV frame table
    ├── Animation.java       Frame indices + fps + loop
    ├── SceneRenderer.java   GLSurfaceView.Renderer — the game loop
    ├── SpriteBatch.java     ES 2.0 indexed quads, one draw call per compatible texture batch
    ├── GlowMaskCache.java   Offscreen Gaussian-blurred glow masks, cached per silhouette
    ├── ScreenOverlay.java   Screen-space pass: surface-pixel projection
    ├── DebugHud.java        On-screen performance HUD
    ├── FrameStats.java      Opt-in render telemetry, one-second windows
    ├── GamepadController.java Normalized gamepad input and event throttling
    ├── CanvasInput.java     Focused keyboard/mouse input and key normalization
    ├── InputResolver.java   Digital bindings, contexts and action aggregation
    ├── Path.java            Native path-following data
    ├── Pathfinder.java      Grid A* over sprites and TileLayer cells
    ├── Broadphase.java      Uniform-grid index over tagged sprites for the collision loops
    ├── PostEffect.java      Fullscreen tint/glitch shader pass
    ├── SkidTrail.java       Fading skid-mark ring buffer
    ├── TextureManager.java  GL upload, context-loss recovery
    ├── TouchController.java Hit test, drag, pinch, rotate
    ├── Tween.java           Native property animation
    └── Easing.java          Easing functions
```

Contribution rules for the codebase live in `AGENTS.md`; planned features
(a virtual joystick, full sprite parenting and tile map follow-ups) in `TODO.md`.

### iOS

`ios/` contains the Obj-C twin of the module. It implements the portable API
above, with the listed platform differences, and mirrors the engine class by
class (`Classes/TG*` mirrors `engine/`, `Classes/TiGame*` mirrors the proxies).
Rendering uses Metal with `CAMetalLayer` and a `CADisplayLink` on a dedicated render
thread. Device pipelines are shared; command queues and three frame slots belong to each view. Implementation notes (threading, pixel
coordinates, backgrounding) are in `ios/README.md`; when changing engine
behavior, change both platforms (see `AGENTS.md`).

## Build

```bash
cd android
ti build -p android --build-only --sdk 14.0.1.GA   # package android/dist/ti.game-android-<version>.zip
ti build -p android --sdk 14.0.1.GA                # run the example app on a device/emulator

cd ../ios                          # macOS only, after the Android commands above
ti build -p ios --build-only --sdk 14.0.1.GA   # package iOS, Simulator and Catalyst
```

Both builds use Titanium SDK `14.0.1.GA`. The Apple Xcode project reads its SDK
path from `ios/titanium.xcconfig`, which selects the same version. If you need a
different installed SDK, update that setting or use the external SDK-path
override in [ios/README.md](ios/README.md#build); the CLI's `--sdk` option alone
does not change the Xcode setting. Both package manifests declare
`minsdk: 13.4.0`.

The Apple backend preserves the JavaScript API, premultiplied colors, filtering, native scene update and draw order. It compiles its embedded Metal shaders once per device, so consuming applications do not need a `default.metallib`. No Apple OpenGL ES backend or public backend selector is included. `ios/README.md` documents builds, native GPU tests and the iOS 16 minimum required by Titanium 14.

On Metal, `averagePresentMs` is CPU time spent acquiring a drawable and submitting presentation, not GPU execution time. `presentFailures` counts missing drawables and reported command errors; command submission alone does not confirm that a frame reached the display.
