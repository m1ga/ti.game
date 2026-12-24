// Racing (Advanced). Classic Titanium, no Alloy or external controller needed.
// Only the camera and the native control layout change when resizing.
var Game = require('ti.game');
var controls = require('/racing-controls');
var sound = require('/racing-sound');
var track = require('/racing-circuit');

module.exports = function () {
	var win = Ti.UI.createWindow({
		title: L('ra_title'), backgroundColor: '#101a2c', extendSafeArea: false,
		theme: 'Theme.Titanium.DayNight'
	});
	var view = Game.createGameView({ backgroundColor: '#101a2c', maxFps: 60 });
	win.add(view);
	var car, ui, timer, previous, surface, viewport, smoke = [], smokeRate = 0;
	var closed = false, paused = false;
	var audio = sound();
	var state = { lap: 1, gates: 0, charge: 100, speed: 0, surface: 'asphalt' };
	var boostTicks = 0;
	var finish = track.gate(track.finishX, track.startY, 90);
	state.total = track.checkpoints.length;
	var surroundings, cameraMode = 'follow';
	var markers = [], warningTicks = 0;
	// Keep the car at the same world scale regardless of zoom.
	var CAR_SIZE = 108;
	var MAX_SPEED = 819.2;
	var speedLimit = MAX_SPEED, roadLimit = MAX_SPEED;
	var wheelbase = CAR_SIZE * 0.6;
	var ENGINE_POWER = MAX_SPEED * 1.1;
	// Higher grip clears lateral slip sooner. The lower lateral acceleration
	// limit widens fast turns without changing the low-speed steering geometry.
	var asphalt = { drive: 1, brake: 1, speed: MAX_SPEED, drag: 0.8, grip: 5, limit: 1680 };
	var gravel = { drive: 0.82, brake: 0.72, speed: MAX_SPEED * 0.73, drag: 1.1, grip: asphalt.grip * 0.6, limit: asphalt.limit * 0.59 };
	var grass = { drive: 0.76, brake: 0.62, speed: MAX_SPEED * 0.52, drag: 1.5, grip: asphalt.grip * 0.75, limit: asphalt.limit * 0.32 };

	function sheet(name, width, height) {
		return Game.createSpriteSheet({ image: 'assets/' + name + '.png',
			frameWidth: width, frameHeight: height, smoothing: name === 'racing-circuit' });
	}
	function addMap() {
		var center = track.size / 2;
		surroundings = Game.createSprite({ sheet: sheet('racing-verge', 1024, 1024), zIndex: -1,
			x: center, y: center, width: track.size * 2, height: track.size * 2 });
		view.add(surroundings);
		view.add(Game.createSprite({ sheet: sheet('racing-circuit', track.size, track.size),
			x: center, y: center, width: track.size, height: track.size }));
		// Only the outside of the grass is solid. Overlap the ends at the corners.
		var span = track.size + 2 * CAR_SIZE;
		var margin = CAR_SIZE / 2 - 1; // One pixel inside for contact tolerance.
		[-margin, track.size + margin].forEach(function (edge) {
			view.add(Game.createSprite({
				x: center, y: edge, width: span, height: CAR_SIZE, collisionGroup: 'wall'
			}));
			view.add(Game.createSprite({
				x: edge, y: center, width: CAR_SIZE, height: span, collisionGroup: 'wall'
			}));
		});
	}
	function setup() {
		addMap();
		var flags = sheet('racing-gate', 384, 96);
		track.checkpoints.forEach(function (point) {
			var marker = Game.createSprite({ sheet: flags, zIndex: 2, touchEnabled: false, visible: true,
				x: point.x, y: point.y, rotation: point.rotation, width: 2 * track.halfWidth + 64, height: 96 });
			markers.push(marker);
			view.add(marker);
		});
		showProgress();
		car = Game.createSprite({
			sheet: sheet('car', 64, 64), x: track.startX, y: track.startY, rotation: 90, zIndex: 10,
			width: CAR_SIZE, height: CAR_SIZE, pixelSnap: true,
			hitboxShape: 'rotatedRect', hitboxScale: 56 / 64,
			solidWith: ['wall'], swept: true, restitution: 0,
			carMode: true, enginePower: ENGINE_POWER, maxSpeed: MAX_SPEED,
			wheelbase: wheelbase, maxSteeringAngle: 18, maxLateralAcceleration: asphalt.limit,
			grip: asphalt.grip, drag: asphalt.drag, skidMarks: true,
			// Keep slip detection independent of turbo and surface speed changes.
			skidThreshold: MAX_SPEED * 0.12,
			gearSpeeds: [0.32, 0.50, 0.68, 0.84, 1.15].map(function (r) { return asphalt.speed * r; })
		});
		view.add(car);
		var puff = sheet('spark', 16, 16);
		[-1, 1].forEach(function (side) {
			var wheel = Game.createSprite({ visible: false, touchEnabled: false });
			wheel.attachTo(car, { rotate: true, offsetX: side * CAR_SIZE * 0.22, offsetY: CAR_SIZE * 0.28 });
			view.add(wheel);
			var emitter = Game.createEmitter({
				sheet: puff, frame: 0, target: wheel, zIndex: 8, rate: 0, maxParticles: 12,
				lifetime: 340, speed: 32, size: 16, startScale: 0.6, endScale: 1.9,
				startOpacity: 0.48, endOpacity: 0, tint: '#e4edf6'
			});
			smoke.push(emitter);
			view.add(emitter);
		});
		ui = controls(win, car, reset, turbo, toggleCamera, setSpeedLimit, toggleSuspension);
		terrain(track.startX, track.startY, Math.PI / 2);
		previous = { x: car.x, y: car.y };
		timer = view.every(60, tick);
	}

	// A controlled comparison of Racer's suspension damage, independent of tire wear.
	function toggleSuspension() {
		state.damaged = !state.damaged;
		terrain(car.x, car.y, car.rotation * Math.PI / 180);
		ui.display(state);
	}
	var lastContacts;
	function terrain(x, y, angle) {
		var s = Math.sin(angle), c = Math.cos(angle), patch = track.gravel;
		var contacts = [], ground = asphalt, speed = 0, limit = 0, grip = 0;
		// Front left, front right, rear left, rear right in the car's local axes.
		for (var i = 0; i < 4; i++) {
			var axle = i < 2 ? wheelbase / 2 : -wheelbase / 2;
			var side = (i % 2 ? 1 : -1) * CAR_SIZE * 0.22;
			var px = x + axle * s + side * c, py = y - axle * c + side * s;
			var depth = track.depth(px, py);
			var loose = px >= patch.x && px <= patch.x + patch.width && py >= patch.y && py <= patch.y + patch.height;
			var material = depth > 0 ? grass : loose ? gravel : asphalt;
			if (material === grass || ground === asphalt) ground = material;
			var resistance = material === grass ? Math.min(1, depth / 90) : 1;
			var amount = material === grass ? Math.min(1, depth / 30) : 1;
			var traction = 1 + (material.grip / asphalt.grip - 1) * amount;
			contacts.push(1 + (material.drive - 1) * amount, 1 + (material.brake - 1) * amount,
				traction * (state.damaged ? 0.64 : 1), asphalt.drag + (material.drag - asphalt.drag) * resistance);
			grip += traction;
			limit += asphalt.limit + (material.limit - asphalt.limit) * amount;
			speed += asphalt.speed + (material.speed - asphalt.speed) * resistance;
		}
		if (surface && contacts.every(function (value, index) { return value === lastContacts[index]; })) return;
		lastContacts = contacts;
		surface = ground;
		state.surface = ground === grass ? 'grass' : ground === gravel ? 'gravel' : 'asphalt';
		if (ground !== asphalt) boostTicks = 0;
		car.wheelContacts = contacts;
		// Native physics multiplies the cornering limit by average traction.
		// Remove the material factor once, leaving suspension damage in effect.
		car.maxLateralAcceleration = limit / grip;
		roadLimit = speed / 4;
		applySpeedLimit();
		car.enginePower = ENGINE_POWER * (boostTicks ? 1.45 * 1.45 : 1);
		car.skidMarks = ground === asphalt;
	}

	function setSpeedLimit(percent) {
		speedLimit = MAX_SPEED * (percent / 100);
		applySpeedLimit();
	}
	function applySpeedLimit() {
		// A lower road limit still applies. Only turbo can lift the selected cap.
		car.maxSpeed = Math.min(speedLimit, roadLimit) * (boostTicks ? 1.45 : 1);
	}
	function turbo() {
		if (paused || surface !== asphalt || state.charge < 100) return;
		boostTicks = 30; // 1.8 seconds on the native game clock
		state.charge = 0;
		applySpeedLimit();
		car.enginePower = ENGINE_POWER * 1.45 * 1.45;
		audio.boost();
	}
	function setSmoke(rate) {
		if (rate === smokeRate) return;
		smokeRate = rate;
		smoke.forEach(function (e) { e.rate = rate; });
	}
	function reset() {
		if (closed) return;
		ui.release();
		audio.stop();
		setSmoke(0);
		smoke.forEach(function (e) { e.clear(); });
		car.velocityX = car.velocityY = 0;
		car.rotation = 90;
		car.x = track.startX;
		car.y = track.startY;
		previous = { x: track.startX, y: track.startY };
		state.lap = 1;
		state.gates = boostTicks = state.speed = 0;
		state.charge = 100;
		showProgress();
		surface = null;
		state.damaged = false;
		terrain(track.startX, track.startY, Math.PI / 2);
		fitCamera();
		ui.display(state);
	}
	function showProgress() {
		warningTicks = 0;
		state.missed = false;
		for (var i = 0; i < state.total; i++) {
			markers[i].frame = i < state.gates ? 2 : i === state.gates ? 1 : 0;
		}
	}

	// Check the actual crossing between samples, in the forward direction.
	// Allow a car straddling the curb, including at the finish line.
	function crossed(point, x, y) {
		var vertical = point.rotation === 0 || point.rotation === 180;
		var sign = point.rotation === 0 || point.rotation === 270 ? -1 : 1;
		var before = sign * (vertical ? previous.y - point.y : previous.x - point.x);
		var after = sign * (vertical ? y - point.y : x - point.x);
		if (before >= 0 || after < 0) return false;
		var t = before / (before - after);
		var offset = vertical ? previous.x + t * (x - previous.x) - point.x :
			previous.y + t * (y - previous.y) - point.y;
		return Math.abs(offset) <= track.halfWidth + CAR_SIZE / 2;
	}
	function gates(x, y) {
		if (warningTicks > 0 && --warningTicks === 0) state.missed = false;
		var next = track.checkpoints[state.gates] || finish;
		if (crossed(next, x, y)) {
			if (next === finish) {
				state.lap++;
				state.gates = 0;
				audio.lap();
			} else {
				state.gates++;
			}
			showProgress();
		} else if (next !== finish) {
			// Skipping ahead leaves the missing gate active. Crossing the
			// starting line on the way out is normal, not a missed gate.
			var missed = state.gates > 0 && crossed(finish, x, y);
			for (var i = state.gates + 1; !missed && i < state.total; i++) {
				missed = crossed(track.checkpoints[i], x, y);
			}
			if (missed) {
				state.missed = true;
				warningTicks = 40;
			}
		}
		previous.x = x;
		previous.y = y;
	}

	// Coarse decisions only. The native engine integrates the car, lays down
	// tire marks, advances particles and computes the gauges every frame.
	function tick() {
		if (paused || closed) return;
		var x = car.x, y = car.y;
		var rad = car.rotation * Math.PI / 180;
		terrain(x, y, rad);
		gates(x, y);
		var vx = car.velocityX, vy = car.velocityY;
		state.speed = Math.round(Math.hypot(vx, vy));
		var slip = surface === asphalt && car.drifting ? Math.abs(vx * Math.cos(rad) + vy * Math.sin(rad)) : 0;
		var driftLevel = Math.min(1, slip / (MAX_SPEED * 0.3));
		setSmoke(Math.round(28 * driftLevel));
		if (boostTicks > 0) {
			if (--boostTicks === 0) {
				applySpeedLimit();
				car.enginePower = ENGINE_POWER;
			}
		} else if (surface === asphalt && state.speed > 30) {
			state.charge = Math.min(100, state.charge + 1);
		}
		audio.update(car.engineRpm, car.throttle, driftLevel, state.surface, state.speed / MAX_SPEED);
		ui.display(state);
	}

	function toggleCamera() {
		cameraMode = cameraMode === 'follow' ? 'close' : cameraMode === 'close' ? 'overview' : 'follow';
		fitCamera();
		return cameraMode;
	}
	function fitCamera() {
		// Frame the opening between the fixed controls. The native camera
		// uses fractions of the entire GL surface, including the covered area.
		var w = viewport.width, h = viewport.height;
		var openW = w - 2 * viewport.side, openH = h - viewport.top - viewport.bottom;
		var overview = cameraMode === 'overview';
		var scale = overview ? Math.min(openW, openH) / (track.size * 1.04) :
			Math.max(Math.min(openW, openH) / 720, Math.max(openW, openH) / 1100);
		if (cameraMode === 'close') scale = Math.min(scale * 1.45, Math.max(scale * 1.1, Math.min(openW, openH) / 440));
		var centerY = viewport.top + openH / 2;
		var margin = 28 * scale;
		var pad = 200;
		if (overview) view.stopFollow();
		view.cameraScale = scale;
		view.cameraBounds = {
			minX: -pad - viewport.side / scale, maxX: track.size + pad + viewport.side / scale,
			minY: -pad - viewport.top / scale, maxY: track.size + pad + viewport.bottom / scale
		};
		// Reframe immediately on spawn, reset or resize. During the race
		// only the native follow loop moves the camera, never the HUD timer.
		var focus = overview ? surroundings : car;
		view.cameraX = focus.x - w / 2;
		view.cameraY = focus.y - h / 2 + (h / 2 - centerY) / scale;
		if (overview) return;
		view.follow(car, {
			leftMargin: 0.5 - margin / w, rightMargin: 0.5 + margin / w,
			topMargin: (centerY - margin) / h, bottomMargin: (centerY + margin) / h,
			maxY: track.size + pad + viewport.bottom / scale, smoothing: 0.15,
			lookAheadX: 96, lookAheadY: 96, lookAheadSmoothing: 0.065
		});
	}
	view.addEventListener('resize', function (e) {
		if (closed || !e.width || !e.height) return;
		if (!car) setup();
		var density = e.width / view.rect.width;
		if (!(density > 0 && isFinite(density))) density = Ti.Platform.displayCaps.logicalDensityFactor || 1;
		// Repeated size notifications must not interrupt a two-thumb gesture.
		if (viewport && viewport.width === e.width && viewport.height === e.height && viewport.density === density) return;
		var layout = ui.layout(e.width / density, e.height / density);
		viewport = { width: e.width, height: e.height, density: density, top: layout.top * density,
			bottom: layout.bottom * density, side: layout.side * density };
		fitCamera();
		ui.display(state);
	});

	function pause() {
		if (paused || closed) return;
		paused = true;
		view.timeScale = 0;
		if (ui) ui.release();
		audio.stop();
	}
	function resume() {
		if (!paused || closed) return;
		paused = false;
		view.timeScale = 1;
	}
	Ti.App.addEventListener('pause', pause);
	Ti.App.addEventListener('resume', resume);
	win.addEventListener('blur', pause);
	win.addEventListener('focus', resume);
	win.addEventListener('close', function () {
		closed = true;
		Ti.App.removeEventListener('pause', pause);
		Ti.App.removeEventListener('resume', resume);
		if (car) view.cancelTimer(timer);
		view.stopFollow();
		audio.stop();
		smoke.forEach(function (e) { view.remove(e); });
		view.removeAllSprites();
	});
	require('/backnav')(win);
	win.open();
};
