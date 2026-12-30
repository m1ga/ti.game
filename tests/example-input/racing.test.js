const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { EventEmitter } = require('node:events');

function demo(example = '/racing-advanced', osname = 'android', physics, width = 512) {
	const children = [], timers = new Map();
	const item = props => {
		const node = Object.assign(new EventEmitter(), props);
		node.addEventListener = node.on;
		node.removeEventListener = node.off;
		node.add = child => children.push(child);
		node.remove = child => children.splice(children.indexOf(child), 1);
		node.applyProperties = box => { Object.assign(node, box); node.rect = box; };
		node.animate = animation => { node.animation = animation; node.transform = animation.transform; };
		return node;
	};
	const win = item({ open() {} });
	const app = item({});
	const sounds = {};
	const view = item({
		timeScale: 1,
		follow(target, options) { this.followTarget = target; this.followOptions = options; },
		stopFollow() { this.followTarget = null; },
		every(ms, callback) { timers.set(ms, callback); return ms; },
		cancelTimer(ms) { timers.delete(ms); },
		removeAllSprites() {}
	});
	const game = {
		createGameView: () => view, createSprite: props => item({ attachTo() {}, velocityX: 0, velocityY: 0, throttle: 0, engineRpm: 900, ...props }),
		createText: item, createSpriteSheet: item, createEmitter: props => item({ clear() {}, ...props }),
		createSound(props) {
			const name = path.basename(props.url, '.wav').replace(/^racing-/, '');
			return sounds[name] = {
				...props, plays: 0, playing: false,
				play() { this.plays++; this.playing = true; },
				stop() { this.playing = false; }
			};
		}
	};
	const Ti = { App: app, Platform: { osname }, UI: {
		createAnimation: opts => opts,
		createWindow: props => Object.assign(win, props), createLabel: item, createView: item, createImageView: item, createMatrix2D: opts => opts
	} };
	function load(id) {
		if (id === 'ti.game') return game;
		if (id === '/backnav') return () => {};
		assert.ok(id.startsWith('/'), 'unexpected module: ' + id);
		const source = path.join(__dirname, '../../example', id.slice(1) + '.js');
		const module = {};
		vm.runInNewContext(fs.readFileSync(source, 'utf8'), {
			Ti, module, require: load, L: key => key, String: { format: (...values) => values.join(' ') }
		}, { filename: source });
		return module.exports;
	}
	load(example)(physics);
	function resize(width, height) {
		view.rect = { width, height };
		view.emit('resize', { width: width * 2, height: height * 2 });
	}
	// Racing reserves 130 dp below the track. Use a 1024 × 1024 reference for its car tuning.
	if (example === '/racing') resize(width, 642);
	else resize(360, 680);
	const car = children.find(n => n.carMode);
	const get = key => children.find(n => n.accessibilityLabel === key || (n.text === key && n.touchEnabled !== false))
		|| children.find(n => n.text === key);
	function tick(x = car.x, y = car.y) {
		Object.assign(car, { x, y });
		timers.get(60)();
	}
	return { car, view, win, app, get, tick, resize, timers, children, sounds };
}

test('Racing uses the same course and controls for both tire models', () => {
	const classic = demo('/racing');
	const dynamic = demo('/racing', 'android', 'dynamic');
	assert.equal(classic.win.title, 'demo_racing');
	assert.equal(dynamic.win.title, 'demo_racing_dynamic');
	assert.equal(classic.car.carPhysics, 'classic');
	assert.equal(dynamic.car.carPhysics, 'dynamic');
	for (const key of ['width', 'height', 'wheelbase', 'maxSpeed', 'enginePower', 'x', 'y']) {
		assert.equal(dynamic.car[key], classic.car[key], key);
	}
	dynamic.car.gear = 2;
	dynamic.car.wheelSlip = 0.347;
	dynamic.timers.get(100)();
	assert.ok(dynamic.get('ra_gear_slip 2 900 35'));
	assert.ok(classic.get('ra_gear 0 900'));
});

test('both Racing modes leave separate touch areas for steering and braking', () => {
	for (const width of [320, 360, 390, 512]) {
		for (const mode of ['classic', 'dynamic']) {
			const { get } = demo('/racing', 'android', mode, width);
			let end = 0;
			for (const key of ['◀', '▶', 'BRK', 'GAS']) {
				const button = get(key);
				const size = parseFloat(button.width);
				const start = button.left ? parseFloat(button.left) : width - parseFloat(button.right) - size;
				assert.ok(start - end >= 8, key);
				assert.ok(size >= 70 && size <= 80);
				end = start + size;
			}
			assert.ok(width - end >= 8);
		}
	}
});

test('Racing (Advanced) keeps Racing speed and controls with wider turns and faster slip recovery', () => {
	const basic = demo('/racing');
	const advanced = demo();
	const course = require('../../example/racing-circuit');
	assert.deepEqual([advanced.car.x, advanced.car.y], [course.startX, course.startY]);
	assert.ok(basic.children.some(n => n.sheet?.image === 'assets/track.png'));
	assert.ok(!advanced.children.some(n => n.sheet?.image === 'assets/track.png'));
	assert.ok(advanced.get('ra_lap 1 0 9'));
	for (const key of ['width', 'height', 'wheelbase',
		'enginePower', 'maxSpeed', 'drag', 'skidMarks']) {
		assert.equal(advanced.car[key], basic.car[key], key);
	}
	assert.equal(advanced.car.maxSteeringAngle, 18);
	assert.equal(advanced.car.grip, 5);
	assert.equal(advanced.car.maxLateralAcceleration, 1680);
	assert.deepEqual([...advanced.car.gearSpeeds], [...basic.car.gearSpeeds]);
	for (const [button, key] of [['GAS', 'ra_gas'], ['BRK', 'ra_brake'], ['◀', 'ra_left'], ['▶', 'ra_right']]) {
		assert.equal(advanced.get(key).visible, true);
		for (const event of ['touchstart', 'touchend']) {
			basic.get(button).emit(event);
			advanced.get(key).emit(event);
			for (const field of ['steering', 'throttle']) {
				assert.equal(advanced.car[field], basic.car[field] || 0, button + ' ' + event);
			}
		}
	}
});

test('Android steering and throttle buttons clear the back gesture on both edges', () => {
	const { resize, get, car } = demo();
	for (const [w, h] of [[320, 480], [360, 680], [740, 320], [1024, 768]]) {
		resize(w, h);
		for (const key of ['ra_left', 'ra_right', 'ra_brake', 'ra_gas']) {
			const button = get(key);
			assert.ok(button.left >= 32 && button.left + button.width <= w - 32, key + ' at ' + w);
			assert.ok(button.width >= 48 && button.height >= 48);
		}
		for (const [key, direction] of [['ra_left', -1], ['ra_right', 1]]) {
			const button = get(key);
			const idle = button.backgroundColor;
			button.emit('touchstart', { x: 1, y: button.height / 2 });
			assert.equal(car.steering, direction);
			assert.notEqual(button.backgroundColor, idle);
			button.emit('touchcancel');
			assert.equal(car.steering, 0);
			assert.equal(button.backgroundColor, idle);
		}
	}
});

test('analog wheel and pedal mix independently, release on cancel and switch to buttons', () => {
	const { car, get, app, resize } = demo();
	get('ra_wheel').emit('click');
	get('ra_pedal').emit('click');
	const wheel = get('ra_wheel'), rail = get('ra_pedal');
	const r = wheel.width / 2;
	wheel.emit('touchstart', { x: r, y: 0 });
	wheel.emit('touchmove', { x: 2 * r, y: r });
	assert.equal(car.steering, 0.75);
	wheel.emit('touchmove', { x: 0, y: r });
	assert.equal(car.steering, 0.75, 'a chord through the hub is ignored');
	rail.emit('touchstart', { y: rail.height * 0.3 });
	assert.ok(car.throttle > 0 && car.throttle < 1);
	rail.emit('touchmove', { y: rail.height });
	assert.equal(car.throttle, -1);
	wheel.emit('touchcancel');
	assert.equal(car.steering, 0);
	assert.equal(car.throttle, -1);
	rail.emit('touchend');
	get('ra_arrows').emit('click');
	get('ra_buttons').emit('click');
	get('ra_left').emit('touchstart');
	get('ra_gas').emit('touchstart');
	assert.deepEqual([car.steering, car.throttle], [-1, 1]);
	app.emit('pause');
	assert.deepEqual([car.steering, car.throttle], [0, 0]);
	app.emit('resume');
	get('ra_brake').emit('touchstart');
	resize(780, 340);
	assert.equal(car.throttle, 0);
});

test('wheel tracks fractional turns across the wrap and unwinds immediately at either stop', () => {
	for (const platform of ['android', 'iphone']) {
		const { car, get, children } = demo('/racing-advanced', platform);
		get('ra_wheel').emit('click');
		const wheel = get('ra_wheel');
		const rim = children.find(n => n.image === '/assets/racing-wheel.png');
		const r = wheel.width / 2;
		function at(degrees, radius = r) {
			const a = degrees * Math.PI / 180;
			return { x: r + radius * Math.cos(a), y: r + radius * Math.sin(a) };
		}
		function move(point, expected) {
			wheel.emit('touchmove', point);
			assert.ok(Math.abs(car.steering - expected / 120) < 1e-9, 'steering at ' + expected);
			assert.ok(Math.abs(rim.transform.rotate - expected) < 1e-9, 'rim at ' + expected);
			if (platform === 'android') assert.equal(rim.animation.duration, 0);
			else assert.equal(rim.animation, undefined);
		}
		for (const sign of [-1, 1]) {
			wheel.emit('touchstart', at(179));
			for (let i = 1; i <= 8; i++) move(at(179 + sign * i / 4), sign * i / 4);
			wheel.emit('touchstart', at(45));
			wheel.emit('touchmove', { x: NaN, y: 0 });
			move(at(179 + sign * 3, r * 1.3), sign * 3);
			move(at(179 + sign * 60), sign * 60);
			move(at(179 + sign * 130), sign * 120);
			move(at(179 + sign * 129), sign * 119);
			move(at(179 + sign * 125, 0), sign * 119);
			move(at(179 + sign * 110), sign * 119);
			move(at(179 + sign * 109), sign * 118);
			wheel.emit('touchend');
			assert.equal(car.steering, 0);
			assert.equal(rim.transform.rotate, 0);
		}
	}
});

test('the invisible wheel square reaches the corner without changing the visible steering radius', () => {
	for (const os of ['android', 'iphone']) {
		const { get, resize, car, children } = demo('/racing-advanced', os);
		get('ra_wheel').emit('click');
		const dial = get('ra_wheel');
		const rim = children.find(n => n.image === '/assets/racing-wheel.png');
		for (const [w, h] of [[320, 480], [360, 680], [740, 320], [1024, 768], [820, 1180]]) {
			resize(w, h);
			const side = dial.width;
			assert.equal(dial.height, side);
			assert.equal(dial.left, 0);
			assert.equal(dial.top + side, h);
			assert.ok(rim.width < side && rim.width > 0);
			assert.equal(rim.left * 2 + rim.width, side);
			assert.equal(rim.top * 2 + rim.height, side);
			assert.equal(rim.touchEnabled, false);
			if (os === 'android') {
				const [rect] = dial.systemGestureExclusionRects;
				assert.deepEqual([rect.x, rect.y, rect.width, rect.height], [0, 0, side, side]);
			} else assert.equal(dial.systemGestureExclusionRects, undefined);
			for (const x of [1, side - 1]) for (const y of [1, side - 1]) {
				dial.emit('touchstart', { x, y });
				dial.emit('touchmove', { x, y: side / 2 });
				assert.ok(Math.abs(Math.abs(car.steering) - 45 / 120) < 1e-8);
				dial.emit('touchend');
			}
		}
		get('ra_arrows').emit('click');
		if (os === 'android') assert.equal(dial.systemGestureExclusionRects.length, 0);
	}
});

test('wheel keeps contact through inner turns, gas changes and duplicate resize events', () => {
	for (const os of ['android', 'iphone']) {
		const { car, get, children, resize, app } = demo('/racing-advanced', os);
		get('ra_wheel').emit('click');
		const wheel = get('ra_wheel'), gas = get('ra_gas');
		const rim = children.find(n => n.image === '/assets/racing-wheel.png');
		const r = wheel.width / 2;
		function at(degrees, radius) {
			const a = degrees * Math.PI / 180;
			return { x: r + radius * rim.width / 2 * Math.cos(a), y: r + radius * rim.width / 2 * Math.sin(a) };
		}
		assert.ok(!children.some(n => n.borderWidth && n.borderColor === '#59e4d9'));
		gas.emit('touchstart');
		wheel.emit('touchstart', at(-90, 0.4));
		assert.equal(rim.transform.rotate, 0);
		for (let i = -89; i <= -30; i++) wheel.emit('touchmove', at(i, 0.4));
		const inner = car.steering;
		assert.ok(inner > 0.3 && inner < 0.5, 'inner arc steers with reduced gain');
		resize(360, 680);
		assert.deepEqual([car.steering, car.throttle], [inner, 1]);
		gas.emit('touchend');
		wheel.emit('touchmove', at(-40, 0.4));
		assert.ok(car.steering < inner);
		assert.equal(car.throttle, 0);
		const before = car.steering;
		wheel.emit('touchmove', at(0, 0));
		wheel.emit('touchmove', at(140, 1.4));
		assert.equal(car.steering, before, 'crossing the axis does not flip the steering');
		wheel.emit('touchmove', at(130, 1.4));
		assert.ok(car.steering < before, 'tracking continues outside the rim');
		wheel.emit('touchcancel');
		wheel.emit('touchmove', at(120, 1));
		assert.deepEqual([car.steering, rim.transform.rotate], [0, 0]);
		wheel.emit('touchstart', at(0, 1));
		wheel.emit('touchmove', at(-30, 1));
		assert.ok(car.steering < 0);
		app.emit('pause');
		assert.deepEqual([car.steering, rim.transform.rotate], [0, 0]);
		app.emit('resume');
		wheel.emit('touchstart', at(0, 1));
		wheel.emit('touchmove', at(90, 1));
		resize(780, 340);
		assert.deepEqual([car.steering, rim.transform.rotate], [0, 0]);
	}
});

test('portrait controls center both rows using the visible rim, not its touch square', () => {
	for (const os of ['android', 'iphone']) {
		const { get, children, resize } = demo('/racing-advanced', os);
		const rim = children.find(n => n.image === '/assets/racing-wheel.png');
		const centerY = item => item.top + item.height / 2;
		for (const [w, h] of [[320, 480], [360, 688], [393, 852], [820, 1180]]) {
			resize(w, h);
			for (const mode of ['ra_wheel', 'ra_pedal', 'ra_arrows', 'ra_buttons']) {
				const turn = children.find(n => n.text === 'ra_wheel' || n.text === 'ra_arrows');
				const pedal = children.find(n => n.text === 'ra_pedal' || n.text === 'ra_buttons');
				const reset = get('ra_reset');
				assert.ok(Math.abs(turn.left - (w - pedal.left - pedal.width)) < 0.01);
				assert.equal(pedal.left - reset.left - reset.width, 4);
				if (turn.text === 'ra_arrows') {
					const dial = get('ra_wheel');
					const control = pedal.text === 'ra_pedal' ? get('ra_gas') : get('ra_pedal');
					const margin = w - control.left - control.width;
					assert.ok(Math.abs(dial.left + rim.left - margin) < 0.01);
					assert.ok(Math.abs(dial.top + centerY(rim) - centerY(control)) < 0.01);
					assert.equal(centerY(control), centerY(get('ra_turbo')));
					if (os === 'android') assert.equal(control.systemGestureExclusionRects.length, 1);
				}
				children.find(n => n.text === mode && n.listenerCount('click')).emit('click');
			}
		}
	}
});

test('steering, pedals and actions stay on screen and separate after resizing', () => {
	const { resize, children } = demo();
	for (const [w, h] of [[320, 480], [360, 680], [740, 320], [1024, 768]]) {
		resize(w, h);
		for (const mode of ['ra_wheel', 'ra_pedal', 'ra_arrows', 'ra_buttons']) {
			const buttons = children.filter(n => n.rect && n.visible !== false && n.listenerCount('click') + n.listenerCount('touchstart'));
			for (const [i, a] of buttons.entries()) {
				assert.ok(a.left >= 0 && a.top >= 0 && a.left + a.width <= w && a.top + a.height <= h);
				for (const b of buttons.slice(i + 1)) {
					assert.ok(a.left + a.width <= b.left || b.left + b.width <= a.left ||
						a.top + a.height <= b.top || b.top + b.height <= a.top, 'overlap at ' + w + 'x' + h);
				}
			}
			children.find(n => n.text === mode && n.listenerCount('click')).emit('click');
		}
	}
});

test('only the perimeter is solid and driving stays active at all four grass edges', () => {
	const { car, tick, get, children, view } = demo();
	const walls = children.filter(n => car.solidWith.includes(n.collisionGroup));
	const blocked = (x, y) => walls.some(w => Math.abs(x - w.x) <= w.width / 2 && Math.abs(y - w.y) <= w.height / 2);
	const size = require('../../example/racing-circuit').size;
	const halfCar = car.width * car.hitboxScale / 2;
	for (const edge of [0, size]) {
		for (const along of [0, size / 2, size]) {
			assert.ok(blocked(edge, along) && blocked(along, edge));
		}
		const contact = edge === 0 ? halfCar + 1 : edge - halfCar - 1;
		for (const [x, y] of [[contact, size / 2], [size / 2, contact]]) {
			assert.ok(!blocked(x, y));
			get('ra_gas').emit('touchstart');
			tick(x, y);
			assert.ok(get('ra_grass'));
			assert.equal(view.timeScale, 1);
			assert.equal(car.throttle, 1);
			get('ra_gas').emit('touchend');
			get('ra_brake').emit('touchstart');
			get('ra_left').emit('touchstart');
			tick(x, y);
			assert.deepEqual([car.throttle, car.steering], [-1, -1]);
			get('ra_brake').emit('touchend');
			get('ra_left').emit('touchend');
			tick(680, 1816);
			assert.ok(get('ra_asphalt'));
		}
	}
	assert.ok(!blocked(size / 2, size / 2));
});

test('native follow leaves room for corrections and frames the car between fixed controls', () => {
	const { view, get, car, tick, win, resize, children } = demo();
	const verge = children.find(n => n.sheet && n.sheet.image === 'assets/racing-verge.png');
	const map = children.find(n => n.sheet?.image === 'assets/racing-circuit.png');
	const png = fs.readFileSync(path.join(__dirname, '../../example', map.sheet.image));
	assert.equal(png.readUInt32BE(16), map.sheet.frameWidth);
	assert.equal(png.readUInt32BE(20), map.sheet.frameHeight);
	assert.equal(map.sheet.frameWidth, map.width);
	assert.equal(map.sheet.frameHeight, map.height);
	assert.equal(verge.x, map.x);
	assert.equal(verge.y, map.y);
	assert.ok(verge.width > map.width);
	for (const [w, h] of [[360, 680], [780, 340]]) {
		resize(w, h);
		const options = view.followOptions;
		assert.equal(view.followTarget, car);
		assert.ok(options.leftMargin < 0.5 && options.rightMargin > 0.5);
		assert.ok(options.topMargin < options.bottomMargin);
		assert.ok(options.smoothing > 0 && options.smoothing < 1);
		assert.ok(options.lookAheadX > 0 && options.lookAheadY > 0 && options.lookAheadSmoothing > 0);
		const y = h + (car.y - view.cameraY - h) * view.cameraScale;
		assert.ok(Math.abs(y - (options.topMargin + options.bottomMargin) * h) < 0.01);
		assert.ok(y > 2 * 54 && y < (w > h ? 2 * h : 2 * get('ra_reset').top));
		assert.ok(map.width * view.cameraScale > Math.min(w, h) * 2);
		const start = [view.cameraX, view.cameraY];
		view.cameraX += 110;
		view.cameraY -= 80;
		tick();
		assert.deepEqual([view.cameraX, view.cameraY], [start[0] + 110, start[1] - 80]);
		get('ra_reset').emit('click');
		assert.deepEqual([view.cameraX, view.cameraY], start);
	}
	win.emit('close');
	assert.equal(view.followTarget, null);
});

test('full track and zoom preserve an active run and fit the circuit after resizing', () => {
	const { view, get, car, tick, resize, children } = demo();
	get('ra_gas').emit('touchstart');
	get('ra_left').emit('touchstart');
	get('ra_turbo').emit('click');
	car.velocityX = 710;
	tick(1816, 1480);
	tick(1816, 1440);
	const driving = () => [car.x, car.y, car.velocityX, car.steering, car.throttle, car.maxSpeed];
	const before = driving();
	const scale = view.cameraScale;
	get('ra_close_view').emit('click');
	assert.ok(view.cameraScale > scale);
	assert.equal(view.followTarget, car);
	assert.deepEqual(driving(), before);
	get('ra_full_track').emit('click');
	assert.equal(view.followTarget, null);
	const stationary = [view.cameraX, view.cameraY];
	tick(1816, 1420);
	assert.deepEqual([view.cameraX, view.cameraY], stationary);
	get('ra_zoom_in').emit('click');
	assert.deepEqual(driving(), [1816, 1420, ...before.slice(2)]);
	assert.ok(get('ra_lap 1 1 9'));
	assert.equal(view.followTarget, car);
	assert.equal(view.cameraX + view.rect.width, car.x);
	get('ra_close_view').emit('click');
	get('ra_full_track').emit('click');
	get('ra_reset').emit('click');
	const map = children.find(n => n.sheet?.image === 'assets/racing-circuit.png');
	for (const [w, h] of [[360, 680], [780, 340]]) {
		resize(w, h);
		assert.equal(view.followTarget, null);
		const top = get('ra_zoom_in').top + get('ra_zoom_in').height;
		const bottom = w > h ? h : get('ra_reset').top;
		const x = w + (map.x - view.cameraX - w) * view.cameraScale;
		const y = h + (map.y - view.cameraY - h) * view.cameraScale;
		const half = map.width * view.cameraScale / 2;
		assert.ok(x - half >= 0 && x + half <= 2 * w);
		assert.ok(y - half >= 2 * top && y + half <= 2 * bottom);
	}
	get('ra_zoom_in').emit('click');
	assert.equal(view.followTarget, car);
});

test('reset keeps the control modes, physics and a single timer', () => {
	const { get, tick, car, view, timers, resize } = demo();
	const initial = [car.x, car.y, view.cameraScale, view.cameraX, view.cameraY];
	const tuning = () => [car.maxSpeed, car.enginePower, car.grip, car.drag, car.maxLateralAcceleration, car.wheelbase, car.skidThreshold];
	const original = tuning();
	get('ra_wheel').emit('click');
	get('ra_pedal').emit('click');
	get('ra_turbo').emit('click');
	tick(1816, 1480);
	tick(1816, 1440);
	assert.ok(get('ra_lap 1 1 9'));
	get('ra_reset').emit('click');
	assert.ok(get('ra_lap 1 0 9') && get('ra_turbo') && get('ra_arrows') && get('ra_buttons'));
	assert.deepEqual(tuning(), original);
	assert.equal(view.cameraScale, initial[2]);
	const start = [car.x, car.y];
	tick(1100, 150);
	assert.ok(get('ra_gravel'));
	get('ra_reset').emit('click');
	assert.deepEqual([car.x, car.y], start);
	resize(780, 340);
	assert.equal(view.cameraX + view.rect.width, car.x);
	resize(360, 680);
	assert.deepEqual([car.x, car.y, view.cameraScale, view.cameraX, view.cameraY], initial);
	assert.equal(timers.size, 1);
	assert.deepEqual(tuning(), original);
});

test('circuit centerline stays within the steering range at low speed', () => {
	const { car } = demo();
	const { line } = require('../../example/racing-circuit');
	const minRadius = car.wheelbase / Math.tan(car.maxSteeringAngle * Math.PI / 180);
	// Recover each arc radius from three samples. Tangent arcs share endpoints.
	for (let i = 0; i < line.length; i++) {
		const [ax, ay] = line[(i + line.length - 1) % line.length];
		const [bx, by] = line[i];
		const [cx, cy] = line[(i + 1) % line.length];
		const cross = Math.abs((bx - ax) * (cy - ay) - (by - ay) * (cx - ax));
		if (cross < 1e-6) continue;
		const radius = Math.hypot(bx - ax, by - ay) * Math.hypot(cx - bx, cy - by) *
			Math.hypot(cx - ax, cy - ay) / (2 * cross);
		assert.ok(radius >= minRadius - 1e-6, 'turn near sample ' + i + ' requires a tighter radius');
	}
});

test('circuit follows the rendered line, rejects shortcuts and scores one forward lap', () => {
	const { tick, get } = demo();
	const course = require('../../example/racing-circuit');
	tick(1816, 1480);
	tick(1816, 1440);
	assert.ok(get('ra_lap 1 1 9'));
	tick(550, 450);
	assert.ok(get('ra_lap 1 1 9') && get('ra_grass'));
	tick(1240, 232);
	tick(1180, 232);
	assert.ok(get('ra_missed_gate').visible);
	assert.ok(get('ra_lap 1 1 9'));
	tick(990, course.startY);
	tick(1040, course.startY);
	assert.ok(get('ra_lap 1 1 9'), 'cutting back to the finish cannot score');
	get('ra_reset').emit('click');
	let last = [course.startX, course.startY];
	for (const point of [...course.line, [course.finishX + 80, course.startY]]) {
		const dx = point[0] - last[0], dy = point[1] - last[1];
		const samples = Math.ceil(Math.hypot(dx, dy) / 45);
		for (let i = 1; i <= samples; i++) {
			tick(last[0] + dx * i / samples, last[1] + dy * i / samples);
			assert.ok(get('ra_asphalt'));
		}
		last = point;
	}
	assert.ok(get('ra_lap 2 0 9'));
	tick(950, course.startY);
	tick(1100, course.startY);
	assert.ok(get('ra_lap 2 0 9'));
});

test('circuit accepts curb crossings, keeps earned gates and lets a driver recover a missed gate', () => {
	const { tick, get, children, sounds } = demo();
	const visible = () => children.filter(n => n.sheet?.image === 'assets/racing-gate.png' && n.visible);
	assert.equal(visible().length, 9);
	assert.equal(visible()[0].frame, 1);
	tick(1816 + 155, 1480);
	tick(1816 + 155, 1440);
	assert.ok(get('ra_grass') && get('ra_lap 1 1 9'));
	assert.deepEqual(visible().slice(0, 3).map(n => n.frame), [2, 1, 0]);
	tick(1700, 1000);
	tick(1700, 960);
	tick(1816, 520);
	tick(1816, 480);
	assert.ok(get('ra_missed_gate').visible);
	assert.ok(get('ra_lap 1 1 9'));
	tick(1456, 960);
	tick(1456, 1000);
	assert.ok(get('ra_lap 1 1 9'), 'crossing backwards does not validate the gate');
	tick(1456, 960);
	assert.ok(!get('ra_missed_gate').visible && get('ra_lap 1 2 9'));
	for (const [x, y] of [[1816, 520], [1816, 480], [1220, 232], [1180, 232],
		[274, 440], [274, 470], [640, 684], [680, 684], [1088, 890], [1088, 930],
		[720, 1136], [680, 1136], [218, 1450], [218, 1490]]) tick(x, y);
	assert.ok(get('ra_lap 1 9 9'));
	tick(900, 2020);
	assert.ok(get('ra_grass') && get('ra_lap 1 9 9'));
	tick(1000, 1957);
	tick(1040, 1957);
	assert.ok(get('ra_lap 2 0 9') && get('ra_grass'));
	assert.equal(sounds.lap.plays, 1);
	assert.equal(visible()[0].frame, 1);
});

test('speed limit cycles while racing and survives resets and camera changes', () => {
	const { car, get, tick, resize } = demo();
	const full = car.maxSpeed;
	get('ra_gas').emit('touchstart');
	get('ra_left').emit('touchstart');
	car.velocityX = 480;
	tick(1816, 1480);
	tick(1816, 1440);
	const driving = () => [car.x, car.y, car.velocityX, car.throttle, car.steering,
		car.maxSteeringAngle, car.maxLateralAcceleration, car.grip, car.enginePower, car.skidThreshold];
	const before = driving();
	const selector = get('ra_speed_limit 100');
	for (const percent of [95, 90, 85, 80, 75, 70, 65, 60, 55, 50, 100, 95]) {
		selector.emit('click');
		tick();
		assert.equal(selector.text, 'ra_speed_limit ' + percent);
		assert.equal(car.maxSpeed, full * (percent / 100));
		assert.deepEqual(driving(), before);
		assert.ok(get('ra_lap 1 1 9'));
	}
	for (const action of ['ra_close_view', 'ra_full_track', 'ra_reset', 'ra_zoom_in']) {
		get(action).emit('click');
		assert.equal(car.maxSpeed, full * 0.95);
	}
	resize(740, 320);
	assert.equal(car.maxSpeed, full * 0.95);
	assert.equal(selector.text, 'ra_speed_limit 95');
});

test('speed limit respects lower surface speeds and returns after turbo', () => {
	const { car, get, tick } = demo();
	const full = car.maxSpeed;
	const selector = get('ra_speed_limit 100');
	selector.emit('click');
	get('ra_turbo').emit('click');
	assert.equal(car.maxSpeed, full * 0.95 * 1.45);
	selector.emit('click');
	assert.equal(car.maxSpeed, full * 0.9 * 1.45);
	for (let i = 0; i < 30; i++) tick();
	assert.equal(car.maxSpeed, full * 0.9);
	tick(1100, 150);
	assert.equal(car.maxSpeed, full * 0.73);
	selector.emit('click');
	assert.equal(car.maxSpeed, full * 0.73);
	for (let i = 0; i < 3; i++) selector.emit('click');
	assert.equal(car.maxSpeed, full * 0.70);
	tick(1220, 500);
	assert.ok(Math.abs(car.maxSpeed - full * 0.52) < 1e-6);
	tick(1100, 1816);
	assert.equal(car.maxSpeed, full * 0.70);
});

test('turbo expires or ends on gravel, grass blends, reset and close clean up', () => {
	const { car, tick, get, children, app, win, view, timers } = demo();
	const smoke = children.filter(n => n.target);
	assert.equal(smoke.length, 2);
	const { maxSpeed, enginePower, maxLateralAcceleration, x, grip, drag } = car;
	const threshold = maxSpeed * 0.12;
	assert.equal(car.skidThreshold, threshold);
	Object.assign(car, { velocityX: 790, velocityY: -250, drifting: true });
	get('ra_turbo').emit('click');
	assert.equal(car.maxSpeed, maxSpeed * 1.45);
	assert.equal(car.skidThreshold, threshold);
	assert.equal(car.maxLateralAcceleration, maxLateralAcceleration);
	tick();
	assert.ok(smoke.every(e => e.rate > 0));
	for (let i = 1; i < 30; i++) tick();
	assert.equal(car.maxSpeed, maxSpeed);
	assert.equal(car.enginePower, enginePower);
	for (let i = 0; i < 100; i++) tick();
	get('ra_turbo').emit('click');
	tick(1100, 150);
	assert.equal(car.skidMarks, false);
	assert.ok(car.maxSpeed < maxSpeed && car.maxSpeed > maxSpeed * 0.52);
	assert.equal(car.enginePower, enginePower);
	assert.ok(car.maxLateralAcceleration < maxLateralAcceleration);
	const mean = k => [0, 4, 8, 12].reduce((sum, offset) => sum + car.wheelContacts[offset + k], 0) / 4;
	assert.ok(car.grip * mean(2) < grip && mean(3) > drag);
	assert.ok(smoke.every(e => e.rate === 0));
	tick(1100, 387);
	const halfway = car.maxLateralAcceleration;
	tick(1100, 417);
	assert.ok(car.maxSpeed > maxSpeed * 0.7 && car.maxSpeed < maxSpeed * 0.8);
	assert.ok(mean(3) > drag && mean(3) < 1.5);
	const grassGrip = mean(2);
	tick(1220, 500);
	assert.equal(car.skidMarks, false);
	assert.ok(car.maxLateralAcceleration < halfway && halfway < maxLateralAcceleration);
	assert.ok(mean(2) <= grassGrip);
	assert.equal(mean(3), 1.5);
	assert.ok(Math.abs(car.maxSpeed / maxSpeed - 0.52) < 1e-6);
	tick(1100, 1816);
	assert.equal(car.skidMarks, true);
	assert.equal(car.skidThreshold, threshold);
	assert.deepEqual([car.maxSpeed, car.enginePower, car.maxLateralAcceleration, car.grip, car.drag],
		[maxSpeed, enginePower, maxLateralAcceleration, grip, drag]);
	tick(50, 200);
	get('ra_reset').emit('click');
	assert.equal(view.timeScale, 1);
	assert.equal(car.x, x);
	assert.equal(car.enginePower, enginePower);
	win.emit('close');
	assert.equal(timers.size, 0);
	assert.ok(!children.some(n => n.target));
	assert.equal(app.listenerCount('resume'), 0);
});

test('one circuit opens without track buttons and rejects an early finish', () => {
	const { car, get, children, tick, sounds } = demo();
	const course = require('../../example/racing-circuit');
	assert.equal(children.filter(n => /^ra_track_/.test(n.text)).length, 0);
	assert.equal(children.filter(n => n.collisionGroup === 'wall').length, 4);
	const marker = children.find(n => n.sheet?.image === 'assets/racing-gate.png' && n.frame === 1 && n.visible);
	assert.deepEqual([marker.x, marker.y], [course.checkpoints[0].x, course.checkpoints[0].y]);
	tick(course.finishX + 20, car.y);
	assert.ok(get('ra_lap 1 0 9'));
	assert.equal(sounds.lap.plays, 0);
});

test('engine stays silent at rest and fades in and out with motion in either direction', () => {
	const { car, tick, sounds, get } = demo();
	const engine = [sounds.cruise, sounds.rev];
	tick();
	assert.ok(engine.every(sound => !sound.plays));
	for (const direction of [1, -1]) {
		car.throttle = direction;
		tick();
		assert.ok(engine.every(sound => !sound.playing));
		car.velocityX = direction * 20;
		tick();
		assert.ok(sounds.cruise.playing && sounds.cruise.volume > 0);
		const quiet = sounds.cruise.volume;
		car.velocityX = direction * 150;
		tick();
		assert.ok(sounds.cruise.volume > quiet);
		car.throttle = 0;
		tick();
		assert.ok(sounds.cruise.playing);
		const rolling = sounds.cruise.volume;
		car.velocityX = direction * 10;
		tick();
		assert.ok(sounds.cruise.volume > 0 && sounds.cruise.volume < rolling);
		car.velocityX = 0;
		tick();
		assert.ok(engine.every(sound => !sound.playing));
	}
	Object.assign(car, { engineRpm: 6000, velocityX: 500 });
	tick();
	get('ra_reset').emit('click');
	tick();
	assert.ok(engine.every(sound => !sound.playing));
});

test('bundled WAVs follow RPM, slip and terrain without stacking loops', () => {
	const { car, tick, app, win, get, sounds } = demo();
	for (const sound of Object.values(sounds)) {
		const wav = fs.readFileSync(path.join(__dirname, '../../example', sound.url));
		assert.equal(wav.toString('ascii', 0, 4), 'RIFF');
		assert.equal(wav.toString('ascii', 8, 12), 'WAVE');
		assert.equal(wav.readUInt32LE(4), wav.length - 8);
	}
	function active() {
		return Object.keys(sounds).filter(key => sounds[key].playing).sort();
	}
	car.velocityX = 150;
	tick();
	assert.deepEqual(active(), ['cruise']);
	car.engineRpm = 4200;
	tick();
	assert.deepEqual(active(), ['cruise', 'rev']);
	assert.equal(sounds.rev.volume, sounds.cruise.volume);
	const volume = sounds.cruise.volume;
	car.throttle = 1;
	tick();
	assert.ok(sounds.cruise.volume > volume);
	assert.equal(sounds.rev.plays, 1);
	assert.equal(sounds.cruise.plays, 1);
	Object.assign(car, { engineRpm: 4200, velocityX: 780, velocityY: 184, drifting: true });
	tick();
	assert.deepEqual(active(), ['cruise', 'rev', 'skid']);
	car.engineRpm = 7500;
	tick(1100, 150);
	assert.deepEqual(active(), ['gravel', 'rev']);
	tick(1220, 500);
	assert.deepEqual(active(), ['grass', 'rev']);
	app.emit('pause');
	tick();
	assert.deepEqual(active(), []);
	app.emit('resume');
	tick();
	assert.deepEqual(active(), ['grass', 'rev']);
	win.emit('blur');
	assert.deepEqual(active(), []);
	win.emit('focus');
	get('ra_reset').emit('click');
	get('ra_turbo').emit('click');
	assert.deepEqual(active(), ['turbo']);
	get('ra_reset').emit('click');
	assert.deepEqual(active(), []);
	Object.assign(car, { velocityX: 150, drifting: false });
	tick();
	assert.deepEqual(active(), ['rev']);
	win.emit('close');
	assert.deepEqual(active(), []);
});

test('a center grip slides horizontally and hands off to a circular turn on either platform', () => {
	for (const platform of ['iphone', 'android']) {
		const { car, get, children } = demo('/racing-advanced', platform);
		get('ra_wheel').emit('click');
		const wheel = get('ra_wheel'), r = wheel.width / 2;
		const radius = children.find(n => n.image === '/assets/racing-wheel.png').width / 2;
		const profile = get('ra_steer 120');
		wheel.emit('touchstart', { x: r, y: r });
		wheel.emit('touchmove', { x: r + radius / 2, y: r });
		assert.ok(Math.abs(car.steering - 0.5) < 1e-8);
		wheel.emit('touchmove', { x: r + radius / 2, y: r - radius / 2 });
		wheel.emit('touchmove', { x: r, y: 0 });
		assert.ok(Math.abs(car.steering - 0.125) < 1e-8);
		wheel.emit('touchend');
		for (const name of ['ra_steer 180', 'ra_steer 240', 'ra_steer 270', 'ra_soft', 'ra_medium', 'ra_direct', 'ra_short', 'ra_steer 120']) {
			profile.emit('click');
			assert.equal(profile.text, name);
			wheel.emit('touchstart', { x: r, y: r });
			wheel.emit('touchmove', { x: r - radius / 2, y: r });
			if (!name.startsWith('ra_steer')) assert.ok(car.steering > -0.5 && car.steering < 0);
			wheel.emit('touchmove', { x: r - radius, y: r });
			assert.equal(car.steering, -1);
			wheel.emit('touchcancel');
			assert.equal(car.steering, 0);
		}
	}
});

test('the contact patch follows the car axes and suspension loss only reduces lateral traction', () => {
	const { car, tick, get } = demo();
	tick(1100, 206);
	const loose = () => [0, 4, 8, 12].map(k => car.wheelContacts[k] < 1);
	assert.deepEqual(loose(), [true, false, true, false]);
	const previous = car.wheelContacts;
	tick();
	assert.equal(car.wheelContacts, previous);
	car.rotation = 0;
	tick();
	assert.deepEqual(loose(), [true, true, false, false]);
	const healthy = car.wheelContacts;
	get('ra_suspension').emit('click');
	healthy.forEach((value, i) => assert.equal(car.wheelContacts[i], i % 4 === 2 ? value * 0.64 : value));
	tick(1100, 1816);
	assert.equal(car.wheelContacts[2], 0.64);
	get('ra_reset').emit('click');
	assert.equal(car.wheelContacts[2], 1);
});
