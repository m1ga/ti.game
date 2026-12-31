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
//   Racing (Dynamic): the same course and controls with dynamic tire forces and a wheel slip readout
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
//   For vehicle contact, give each car hitboxShape: 'rotatedRect', solidMode: 'push',
//   collisionGroup: 'cars' and solidWith: ['cars'] to exchange momentum along the struck face.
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

var win = Ti.UI.createWindow({
	backgroundColor: '#202030',
	extendSafeArea: false,   // keep content clear of the notch and home bar
	layout: 'vertical',
	theme: "Theme.Titanium.DayNight.NoTitleBar"
});

var header = Ti.UI.createView({ width: '92%', height: Ti.UI.SIZE, top: 12 });
var title = Ti.UI.createView({
	layout: 'horizontal', left: 0, width: Ti.UI.SIZE, height: Ti.UI.SIZE
});
title.add(Ti.UI.createLabel({
	text: L('examples_brand'), color: '#fafaff',
	font: { fontSize: 21, fontWeight: 'bold' }
}));
title.add(Ti.UI.createLabel({
	text: L('examples_title'), left: 5, color: '#b6b6cf', font: { fontSize: 21 }
}));
header.add(title);
var total = Ti.UI.createLabel({
	right: 0, color: '#b6b6cf', font: { fontSize: 13 }
});
header.add(total);
win.add(header);

var menu = Ti.UI.createScrollView({
	layout: 'vertical', top: 8, bottom: 16,
	contentHeight: Ti.UI.SIZE, width: '92%'
});
win.add(menu);

var normalStyle = { color: '#fafaff', backgroundColor: '#303045', borderColor: '#414159' };
var activeStyle = { color: '#7ce4d7', backgroundColor: '#264045', borderColor: '#7ce4d7' };
var lastOpened;
var demoCount = 0;

function handleDemoTouch(e) {
	var button = e.source;
	if (button === lastOpened) return;

	// Keep the highlight until click when the finger lifts inside the button.
	if (e.type === 'touchend') {
		var bounds = button.rect;
		if (e.x >= 0 && e.y >= 0 && e.x < bounds.width && e.y < bounds.height) return;
	}
	button.applyProperties(e.type === 'touchstart' ? activeStyle : normalStyle);
}

function addSection(title, demos) {
	if (demoCount > 0) {
		menu.add(Ti.UI.createView({
			width: Ti.UI.FILL, height: 1, top: 15, backgroundColor: '#37374c'
		}));
	}
	demoCount += demos.length;
	var heading = Ti.UI.createView({
		width: Ti.UI.FILL, height: Ti.UI.SIZE, top: 14, bottom: 6
	});
	heading.add(Ti.UI.createLabel({
		text: title, left: 0, height: Ti.UI.SIZE,
		color: '#7ce4d7', font: { fontSize: 16, fontWeight: 'bold' }
	}));
	heading.add(Ti.UI.createLabel({
		text: String(demos.length), right: 0, width: 26, height: 22,
		textAlign: 'center', font: { fontSize: 13 }, color: '#b6b6cf',
		backgroundColor: '#303045', borderRadius: 8
	}));
	menu.add(heading);
	demos.sort(function (a, b) {
		return a.title.localeCompare(b.title);
	});
	var row;
	demos.forEach(function (demo, index) {
		if (index % 2 === 0) {
			row = Ti.UI.createView({
				layout: 'horizontal', horizontalWrap: false,
				width: Ti.UI.FILL, height: Ti.UI.SIZE, top: 8
			});
			menu.add(row);
		}
		var single = index % 2 === 0 && index === demos.length - 1;
		var button = Ti.UI.createButton(Object.assign({
			title: demo.title, left: index % 2 ? '2%' : 0, width: single ? '100%' : '49%',
			height: 48, font: { fontSize: 14 }, borderWidth: 1, borderRadius: 12,
			touchFeedback: false, backgroundSelectedColor: activeStyle.backgroundColor
		}, normalStyle));

		button.addEventListener('touchstart', handleDemoTouch);
		button.addEventListener('touchend', handleDemoTouch);
		button.addEventListener('touchcancel', handleDemoTouch);
		button.addEventListener('click', function () {
			if (lastOpened && lastOpened !== button) {
				lastOpened.applyProperties(normalStyle);
			}
			// Keyboard and accessibility clicks can arrive without a touch.
			if (button.color !== activeStyle.color) button.applyProperties(activeStyle);
			lastOpened = button;
			demo.start();
		});
		row.add(button);
	});
}

var input = [
	{ title: L('demo_basic'), start: require('/basic') },
	{ title: L('demo_cards'), start: require('/cards') },
	{ title: L('demo_pointclick'), start: require('/pointclick') },
	{ title: L('demo_puzzle'), start: require('/puzzle') }
];
// External-input demo has no touch controls.
if (Ti.Platform.osname === 'macos') {
	input.push({ title: L('demo_inputmap'), start: require('/inputmap') });
}
addSection(L('examples_input'), input);

addSection(L('examples_physics'), [
	{ title: L('push_title'), start: require('/push-boxes') },
	{ title: L('demo_drum'), start: require('/drum') },
	{ title: L('demo_circles'), start: require('/circles') },
	{ title: L('demo_hitbox'), start: require('/hitbox') },
	{ title: L('demo_rope'), start: require('/rope') },
	{ title: L('demo_slopes'), start: require('/slopes') },
	{ title: L('demo_swept'), start: require('/swept') },
	{ title: L('demo_wind'), start: require('/wind') }
]);

addSection(L('examples_motion'), [
	{ title: L('demo_flip'), start: require('/flip') },
	{ title: L('motion_title'), start: require('/motion-replay') },
	{ title: L('demo_path'), start: require('/path') },
	{ title: L('demo_timescale'), start: require('/timescale') }
]);

addSection(L('examples_graphics'), [
	// Tap the meadow to compare litBase and litBody under primary and accent lighting.
	{ title: L('demo_blend'), start: require('/blend') },
	{ title: L('demo_demoscene'), start: require('/demoscene') },
	{ title: L('scale_title'), start: require('/display-scale') },
	{ title: L('light_title'), start: require('/lighting') },
	{ title: L('demo_particles'), start: require('/particles') },
	{ title: L('demo_text'), start: require('/text') }
]);

addSection(L('examples_maps'), [
	{ title: L('demo_camera'), start: require('/camera') },
	{ title: L('demo_maze'), start: require('/maze') },
	{ title: L('demo_raycast'), start: require('/raycast') },
	{ title: L('demo_queries'), start: require('/queries') },
	{ title: L('demo_tilemap'), start: require('/tilemap') },
	{ title: L('demo_topdown'), start: require('/topdown') },
	{ title: L('demo_zones'), start: require('/zones') },
	{ title: L('demo_worldwrap'), start: require('/worldwrap') }
]);

addSection(L('examples_arcade'), [
	{ title: L('demo_asteroids'), start: require('/asteroids') },
	{ title: L('demo_flappy'), start: require('/flappy') },
	{ title: L('demo_platformer'), start: require('/platformer') },
	{ title: L('demo_plinko'), start: require('/plinko') },
	{ title: L('demo_pool'), start: require('/pool') },
	{ title: L('demo_rhythm'), start: require('/rhythm') },
	{ title: L('demo_skate'), start: require('/skate') },
	{ title: L('demo_volley'), start: require('/volley') }
]);

addSection(L('examples_racing'), [
	{ title: L('demo_racing_dynamic'), start: function () { require('/racing')('dynamic'); } },
	{ title: L('demo_racing'), start: require('/racing') },
	{ title: L('ra_title'), start: require('/racing-advanced') }
]);

total.text = String.format(L('examples_total'), demoCount);
win.open();
