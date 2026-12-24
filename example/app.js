// ti.game examples — launcher.
//   Basic:  sprite playground (animations, drag, pinch/rotate, tweens)
//   Puzzle: drag & drop pieces into a grid, snap or tween back home
//   Flappy: flying pig — tap to flap, gravity, gates, parallax background
//   Platformer: run & jump onto platforms with on-screen controls or a Bluetooth gamepad
//   Plinko: circular pegs, impact sounds, and random one/ten-chip controls
//   Volley: Blobby Volley style — you vs. a simple computer player
//   For split traction in Racing, assign car.wheelContacts after creation:
//   [1,1,1,0.52, 0.6,0.5,0.65,1, 1,1,1,0.52, 0.6,0.5,0.65,1] (right wheels on dirt).
//   Racing: pixel top-down racer with wheelbase steering, a lateral acceleration limit, pixel snapping, drifting, gears, RPM, checkpoints and laps
//   Racing (Advanced): wheel profiles, per-tire surfaces, suspension damage, tire smoke and turbo
//   Cards: select three cards from your hand and play them to the middle
//   Asteroids: turn/thrust/shoot — Newtonian flight with screen wrapping
//   Zelda: top-down tile level — solid house/water, depth-sorted trees
//   Skate: endless skateboard runner — jump the walls and pits
//   Point & click: adventure scene — tap to walk (A* around the tree), talk to the bird
//   Particles: spark fountain, tap fireworks, smoke trail on a dragged ball,
//              with the debug HUD on
//   Rhythm: DDR-style — catch falling gems on the beat pads
//   Camera: dead-zone follow, bounds, zoom buttons and screen shake
//   Circle solids: three emitters; every ball can hit any shape and push the other emitted balls
//   Rope: native Verlet ropes — drag the balls they hang from
//   Flip: flipX/flipY from movement — patrols turn around, tap flips gravity
//   Hitbox: debug overlays — full-frame vs hitboxScaleX/Y-tuned adventurer
//   Text: bitmap-font labels in the GL scene — HUD, world signs, text buttons
//   Swept: fast bullets vs a thin wall — swept: true stops the tunneling
//   Path & chain: native followPath circuits + play(name, { then }) chains
//   Raycast: line of sight, ledge probes and tap hitscan via gameView.raycast
//   Scene queries: spritesInRect under a scanner, spriteAt picks, spritesNear blasts
//   Zones: collision/collisionend lifecycle — water tint, pressure-plate door
//   Demoscene: sine text scroller, copper bars, starfield + chiptune loop
//   Maze: A* playground — tap to route through a maze, a hound re-paths to you
//   Pool: push-body billiards with impact sounds, pockets, damping and RESET
//   Bingo drum: contain + push balls with separate glass and ball impact sounds
//   Wind: gravityX — falling leaves drift sideways, and a top-down puck with gravity 0
//   Slopes: hitboxShape 'rotatedRect' on tilted ramps — a crate and a ball riding down them
//   Circular world: seamless world, camera, TileLayer and collisions at both edges

// Motion recording
//   To compare consecutive laps, use view.startMotionCapture(car, 12000)
//   at the first crossing, view.playMotionCapture(visualCopy, -1) at the next,
//   and view.endMotionCapture(true) at the finish for a diagnostic CSV.
//   For a reusable ghost, beginMotionTrack records poses and splitMotionTrack
//   returns a segment for playMotionTrack. See the motion reference in README.md.

var demos = [
	{ title: 'Asteroids', start: require('/asteroids') },
	{ title: 'Basic demo', start: require('/basic') },
	{ title: 'Bingo drum', start: require('/drum') },
	// Tap the meadow to compare litBase and litBody under primary and accent lighting.
	{ title: 'Blend & flash', start: require('/blend') },
	{ title: L('demo_camera'), start: require('/camera') },
	{ title: 'Cards', start: require('/cards') },
	{ title: 'Circle solids', start: require('/circles') },
	{ title: 'Demoscene', start: require('/demoscene') },
	{ title: 'Flappy pig', start: require('/flappy') },
	{ title: 'Flip', start: require('/flip') },
	{ title: L('demo_hitbox'), start: require('/hitbox') },
	{ title: L('light_title'), start: require('/lighting') },
	{ title: 'Maze (A*)', start: require('/maze') },
	{ title: L('motion_title'), start: require('/motion-replay') },
	{ title: L('demo_particles'), start: require('/particles') },
	{ title: 'Path & chain', start: require('/path') },
	{ title: 'Platformer', start: require('/platformer') },
	{ title: 'Plinko', start: require('/plinko') },
	{ title: 'Pool', start: require('/pool') },
	{ title: 'Point & click', start: require('/pointclick') },
	{ title: 'Puzzle demo', start: require('/puzzle') },
	{ title: L('demo_racing'), start: require('/racing') },
	{ title: L('ra_title'), start: require('/racing-advanced') },
	{ title: 'Raycast', start: require('/raycast') },
	{ title: 'Rhythm', start: require('/rhythm') },
	{ title: 'Scene queries', start: require('/queries') },
	{ title: 'Rope', start: require('/rope') },
	{ title: 'Skate', start: require('/skate') },
	{ title: 'Slopes', start: require('/slopes') },
	{ title: 'Swept collision', start: require('/swept') },
	{ title: L('demo_text'), start: require('/text') },
	{ title: 'Tile map (120x90)', start: require('/tilemap') },
	{ title: 'Time scale', start: require('/timescale') },
	{ title: 'Top-Down Level', start: require('/topdown') },
	{ title: 'Trigger zones', start: require('/zones') },
	{ title: 'Volley', start: require('/volley') },
	{ title: 'Wind (gravityX)', start: require('/wind') },
	{ title: 'World wrap X', start: require('/worldwrap') }
];

// External-input demo has no touch controls; keep the mobile launcher touch-friendly.
if (Ti.Platform.osname === 'macos') {
	demos.unshift({ title: 'Configurable input', start: require('/inputmap') });
}

var win = Ti.UI.createWindow({
	backgroundColor: '#202030',
	extendSafeArea: false,   // keep content clear of the notch and home bar
	layout: 'vertical',
	theme: "Theme.Titanium.DayNight.NoTitleBar"
});

win.add(Ti.UI.createLabel({
	text: 'ti.game examples',
	color: '#fff',
	extendSafeArea: false,
	font: { fontSize: 24, fontWeight: 'bold' },
	top: 20
}));

const sv = Ti.UI.createScrollView({
  layout: "vertical",
  top: 40,
  bottom: 40,
  contentHeight: Ti.UI.SIZE,
  width: Ti.UI.FILL
})

win.add(sv);

// Two demos per row
var row = null;
demos.forEach(function (demo, index) {
	if (index % 2 === 0) {
		row = Ti.UI.createView({
			layout: 'horizontal',
			horizontalWrap: false,
			width: Ti.UI.FILL,
			height: Ti.UI.SIZE,
			top: index === 0 ? 20 : 10
		});
		sv.add(row);
	}
	var button = Ti.UI.createButton({
		title: demo.title,
		left: '3%',
		width: '46%',
		color: '#fff',
		backgroundColor: '#000',
		borderColor: '#fff',
		borderWidth: 1
	});
	button.addEventListener('click', function () {
		demo.start();
	});
	row.add(button);
});

win.open();
