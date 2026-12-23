// Native Titanium controls sit over the GL view. The touch surface stays
// still while its child rotates, so event coordinates never rotate with it.
module.exports = function (win, car, reset, turbo, toggleCamera, setSpeedLimit, toggleSuspension) {
	var analog = false, wheel = false;
	var lock = 120, diameter = 0, center = 0, rimSize = 0, last, centerGrip, angle = 0, pressing = false;
	var android = Ti.Platform.osname === 'android';
	var held = {};
	var blue = '#233650', aqua = '#59e4d9', gold = '#ffcb54';

	function label(text, color, background) {
		var item = Ti.UI.createLabel({
			text: text, textAlign: 'center', color: color || '#ffffff',
			backgroundColor: background || 'transparent', borderRadius: 10,
			font: { fontSize: 13, fontWeight: 'bold' }, touchEnabled: !!background
		});
		win.add(item);
		return item;
	}

	// Keep the moving map behind the instruments and thumb controls.
	function panel() {
		var cover = Ti.UI.createView({ backgroundColor: '#101a2c', touchEnabled: false });
		win.add(cover);
		return cover;
	}
	var header = panel(), bottomPanel = panel(), leftPanel = panel(), rightPanel = panel();
	var lap = label('', aqua), speed = label(''), gear = label(''), road = label('', gold, blue);
	road.accessibilityLabel = L('ra_suspension');
	road.addEventListener('click', toggleSuspension);
	var warning = label(L('ra_missed_gate'), gold, '#101a2c');
	warning.touchEnabled = warning.visible = false;
	var camera = label(L('ra_close_view'), aqua, blue);
	camera.addEventListener('click', function () {
		var mode = toggleCamera();
		camera.text = mode === 'overview' ? L('ra_zoom_in') : mode === 'close' ? L('ra_full_track') : L('ra_close_view');
	});
	var limits = [100, 95, 90, 85, 80, 75, 70, 65, 60, 55, 50], limitIndex = 0;
	var limit = label(String.format(L('ra_speed_limit'), limits[limitIndex]), gold, blue);
	limit.addEventListener('click', function () {
		limitIndex = (limitIndex + 1) % limits.length;
		setSpeedLimit(limits[limitIndex]);
		limit.text = String.format(L('ra_speed_limit'), limits[limitIndex]);
	});
	var turnMode = label('', aqua, blue), pedalMode = label('', aqua, blue);
	var restart = label(L('ra_reset'), '#ffffff', blue);
	var boost = label(L('ra_turbo'), '#141d2f', gold);
	restart.addEventListener('click', reset);
	boost.addEventListener('click', turbo);

	var dial = Ti.UI.createView({ accessibilityLabel: L('ra_wheel') });
	var rim = Ti.UI.createImageView({ image: '/assets/racing-wheel.png', touchEnabled: false });
	dial.add(rim);
	win.add(dial);
	var degrees = label('', gold);
	var rail = Ti.UI.createView({ backgroundColor: '#192942', borderRadius: 19, accessibilityLabel: L('ra_pedal') });
	win.add(rail);
	function railPart(props) {
		props.touchEnabled = false;
		props.textAlign = 'center';
		props.font = { fontSize: 12, fontWeight: 'bold' };
		rail.add(Ti.UI.createLabel(props));
	}
	railPart({ text: L('ra_gas'), color: aqua, top: '3%', height: '14%' });
	railPart({ text: L('ra_brake'), color: '#ff8c7e', bottom: '3%', height: '14%' });
	railPart({ backgroundColor: aqua, width: 6, top: '19%', height: '31%' });
	railPart({ backgroundColor: '#ff786a', width: 6, bottom: '19%', height: '31%' });
	var thumb = Ti.UI.createLabel({
		backgroundColor: '#ffffff', color: '#152138', width: '94%', height: '18%',
		borderRadius: 8, textAlign: 'center', touchEnabled: false, font: { fontSize: 14, fontWeight: 'bold' }
	});
	rail.add(thumb);

	// Linear profiles change travel. The others soften small corrections.
	var profiles = [
		{ lock: 120 }, { lock: 180 }, { lock: 240 }, { lock: 270 },
		{ lock: 95, dead: 5, gain: 0.2, title: L('ra_soft') },
		{ lock: 85, dead: 3, gain: 0.35, title: L('ra_medium') },
		{ lock: 75, dead: 2, gain: 0.5, title: L('ra_direct') },
		{ lock: 50, dead: 5, exponent: 2.3, title: L('ra_short') }
	];
	var profileIndex = 0, profile = profiles[0];
	var sensitivity = label(String.format(L('ra_steer'), lock), gold, blue);
	sensitivity.addEventListener('click', function () {
		if (diameter) return;
		profileIndex = (profileIndex + 1) % profiles.length;
		profile = profiles[profileIndex];
		lock = profile.lock;
		sensitivity.text = profile.title || String.format(L('ra_steer'), lock);
	});

	function steer(value) {
		angle = value;
		var dead = profile.dead || 0;
		var amount = Math.max(0, Math.abs(angle) - dead) / (lock - dead);
		var gain = profile.gain || 1;
		var turn = profile.exponent ? Math.pow(amount, profile.exponent) : amount * (gain + (1 - gain) * amount);
		car.steering = turn ? Math.sign(angle) * turn : 0;
		var transform = Ti.UI.createMatrix2D({ rotate: angle });
		// Apply each drag sample immediately on Android. Only the label rounds.
		if (android && diameter) rim.animate(Ti.UI.createAnimation({ duration: 0, transform: transform }));
		else rim.transform = transform;
		degrees.text = String.format(L('ra_steer'), Math.round(angle));
	}
	function releaseWheel() {
		diameter = 0;
		last = null;
		degrees.color = gold;
		steer(0);
	}
	function point(e) {
		return { x: e.x - center, y: e.y - center };
	}
	dial.addEventListener('touchstart', function (e) {
		if (diameter || !Number.isFinite(e.x) || !Number.isFinite(e.y)) return;
		if (rimSize <= 0) return;
		diameter = rimSize;
		last = point(e);
		centerGrip = Math.hypot(last.x, last.y) <= diameter * 0.12;
		degrees.color = aqua;
	});
	function rotate(delta) {
		var next = Math.max(-lock, Math.min(lock, angle + delta));
		if (next !== angle) steer(next);
	}
	dial.addEventListener('touchmove', function (e) {
		if (!diameter || !Number.isFinite(e.x) || !Number.isFinite(e.y)) return;
		var a = last, b = last = point(e);
		if (centerGrip) {
			// A new grip on the badge can slide sideways, then continue around the rim.
			if (Math.abs(b.y) >= diameter * 0.25) centerGrip = false;
			rotate((b.x - a.x) * 2 * lock / diameter);
			return;
		}
		var cross = a.x * b.y - a.y * b.x, dot = a.x * b.x + a.y * b.y;
		// A swipe across the axis can look like a half turn. Re-anchor
		// on the far side without releasing the wheel or changing its angle.
		if (dot < 0 && Math.abs(cross) < diameter * 0.2 * Math.hypot(b.x - a.x, b.y - a.y)) return;
		// Keep tracking inside the hub. Reduce the leverage of small
		// movements near the axis, where a pixel can span a large angle.
		var hub = diameter * 0.22;
		var gain = Math.min(1, (a.x * a.x + a.y * a.y) / (hub * hub),
			(b.x * b.x + b.y * b.y) / (hub * hub));
		var delta = Math.atan2(cross, dot) * gain;
		rotate(delta * 180 / Math.PI);
	});

	function pedal(position) {
		var power = position * (0.25 + 0.75 * Math.abs(position));
		car.throttle = power;
		thumb.top = (41 - 23 * position) + '%';
		thumb.text = String.format(L('ra_percent'), Math.round(Math.abs(power) * 100));
	}
	function slide(e) {
		if (!pressing || !Number.isFinite(e.y) || !rail.rect.height) return;
		var y = 0.5 - e.y / rail.rect.height;
		// A neutral band in the middle, with full power before the ends.
		pedal(Math.sign(y) * Math.min(1, Math.max(0, (Math.abs(y) - 0.03) / 0.29)));
	}
	rail.addEventListener('touchstart', function (e) {
		if (pressing || !Number.isFinite(e.y)) return;
		pressing = true;
		slide(e);
	});
	rail.addEventListener('touchmove', slide);
	function onRelease(view, fn) {
		view.addEventListener('touchend', fn);
		view.addEventListener('touchcancel', fn);
	}
	onRelease(dial, function () { if (diameter) releaseWheel(); });
	onRelease(rail, function () { pressing = false; pedal(0); });

	function button(text, key, apply) {
		var item = label(text, '#ffffff', blue);
		function hold(down) {
			item.backgroundColor = down ? '#387187' : blue;
			held[key] = down;
			apply();
		}
		item.addEventListener('touchstart', function () { hold(true); });
		onRelease(item, function () { hold(false); });
		return item;
	}
	function arrows() { if (!wheel) car.steering = Number(held.right) - Number(held.left); }
	function pedals() { if (!analog) car.throttle = Number(held.gas) - Number(held.brake); }
	var left = button('◀', 'left', arrows), right = button('▶', 'right', arrows);
	left.accessibilityLabel = L('ra_left');
	right.accessibilityLabel = L('ra_right');
	var brake = button(L('ra_brake'), 'brake', pedals), gas = button(L('ra_gas'), 'gas', pedals);

	function release() {
		pressing = false;
		held = { left: false, right: false, gas: false, brake: false };
		left.backgroundColor = right.backgroundColor = brake.backgroundColor = gas.backgroundColor = blue;
		releaseWheel();
		pedal(0);
	}
	var screenWidth, screenHeight;
	function positionModes(buttonX, buttonY, buttonWidth) {
		var half = (buttonWidth - 4) / 2;
		box(turnMode, wheel ? buttonX - (half + 4) / 2 : buttonX, buttonY, wheel ? half : buttonWidth, 40);
		box(sensitivity, buttonX + (half + 4) / 2, buttonY, half, 40);
		turnMode.font = sensitivity.font = { fontSize: wheel ? Math.min(13, Math.floor(half / 4.5)) : 13, fontWeight: 'bold' };
	}
	// Each gesture exclusion is local to the control that receives the touch.
	function protect(item, active, width, height) {
		if (android) item.systemGestureExclusionRects = active ? [{ x: 0, y: 0, width: width, height: height }] : [];
	}
	function modes() {
		sensitivity.visible = dial.visible = degrees.visible = wheel;
		left.visible = right.visible = !wheel;
		rail.visible = analog;
		brake.visible = gas.visible = !analog;
		turnMode.text = wheel ? L('ra_arrows') : L('ra_wheel');
		pedalMode.text = analog ? L('ra_buttons') : L('ra_pedal');
		if (screenWidth) layout(screenWidth, screenHeight);
	}
	turnMode.addEventListener('click', function () { wheel = !wheel; modes(); });
	pedalMode.addEventListener('click', function () { analog = !analog; modes(); });
	modes();

	function box(item, x, y, w, h) {
		item.applyProperties({ left: x - w / 2, top: y - h / 2, width: w, height: h });
	}
	function layout(w, h) {
		screenWidth = w;
		screenHeight = h;
		release();
		var wide = w > h * 1.25;
		var top = android ? 0 : 82;
		var room = h - top;
		var controls = Math.min(206, room * 0.33, w * 0.45);
		var side = wide ? Math.min(180, w * 0.21) : controls;
		var size = Math.min(side - 8, wide ? room - 116 : w * 0.36, 168);
		var y = h - (wide ? (room - 98) / 2 : controls / 2) - 4;
		var x = wide ? side / 2 : w * 0.2;
		var hudWidth = Math.min(520, wide ? w - 2 * side : w);
		var start = (w - hudWidth) / 2;
		var headerHeight = top + 78;
		box(warning, w / 2, headerHeight + 25, Math.min(hudWidth - 12, 252), 34);
		var font = { fontWeight: 'bold', fontSize: Math.min(13, Math.floor(hudWidth / 27)) };
		var cursor = start;
		[lap, road, speed, gear].forEach(function (item, i) {
			var width = hudWidth * [0.26, 0.19, 0.25, 0.30][i];
			item.font = font;
			box(item, cursor + width / 2, top + 15, width, 26);
			cursor += width;
		});
		var actionWidth = Math.min(hudWidth / 2 - 5, 150);
		box(camera, w / 2 - (actionWidth + 6) / 2, top + 50, actionWidth, 40);
		box(limit, w / 2 + (actionWidth + 6) / 2, top + 50, actionWidth, 40);
		var modeY = wide ? top + 78 : h - controls - 28;
		var gap = 4, margin = 12;
		var modeWidth = wide ? side - 12 : Math.min(side - 12, Math.round(w * 0.34));
		var action = wide ? side - 12 : Math.min(148, (w - modeWidth) / 2 - margin - gap);
		var rowLeft = (w - modeWidth) / 2 - action - gap;
		positionModes(wide ? x : rowLeft + modeWidth / 2, modeY, modeWidth);
		box(restart, wide ? x : w - rowLeft - 1.5 * action - gap, wide ? top + 26 : modeY, action, 40);
		box(pedalMode, wide ? w - x : w - rowLeft - action / 2, modeY, action, 40);

		// Anchor the transparent square at the corner. Only the visible rim counts toward the margin.
		var square = Math.floor(Math.min(wide ? side : size + 2 * margin, h - modeY - 24, 200));
		rimSize = Math.min(size, square - (wide ? 12 : 2 * margin));
		center = square / 2;
		box(dial, center, h - center, square, square);
		box(rim, center, center, rimSize, rimSize);
		box(degrees, center, h - center, 54, 24);
		protect(dial, wheel, square, square);

		var key = Math.min(65, (side - 14) / 2, wide ? side : w * 0.17);
		var keyWidth = key, keyX = x, railWidth = Math.min(76, side * 0.57);
		var boostWidth = Math.min(104, w * 0.21), boostX = w / 2, railX = w - x;
		var wheelRow = wheel && !wide;
		if (wheelRow) {
			y = h - center;
			var available = w - square - margin - 3 * gap;
			boostWidth = Math.min(boostWidth, available - 2 * 48);
			keyWidth = Math.min(key, (available - boostWidth) / 2);
			keyX = margin + keyWidth + gap / 2;
			railX = w - margin - railWidth / 2;
			var pedalLeft = w - margin - (analog ? railWidth : 2 * keyWidth + gap);
			boostX = (square + pedalLeft) / 2;
		} else if (android) {
			// Keep the two pairs of held buttons clear of the back gesture.
			var edge = 32;
			var pairWidth = 2 * (48 + gap);
			if (!wide) boostWidth = Math.min(boostWidth, Math.max(48, w - 2 * (edge + pairWidth)));
			var roomForKeys = wide ? side : (w - boostWidth) / 2;
			keyWidth = Math.min(key, (roomForKeys - edge) / 2 - gap);
			keyX = Math.max(x, edge + keyWidth + gap / 2);
		}
		box(rail, railX, y, railWidth, size);
		[left, right, brake, gas].forEach(function (item, i) {
			var pairX = i < 2 ? keyX : w - keyX;
			box(item, pairX + (i % 2 ? 1 : -1) * (keyWidth + gap) / 2, y, keyWidth, key);
		});
		protect(gas, wheelRow && !analog, keyWidth, key);
		protect(rail, wheelRow && analog, railWidth, size);
		box(boost, wide ? w - x : boostX, wide ? top + 26 : y, wide ? action : boostWidth, wide ? 40 : 64);
		var inset = wide ? side : 0;
		var footer = wide ? 0 : controls + 56;
		box(header, w / 2, headerHeight / 2, w, headerHeight);
		box(bottomPanel, w / 2, h - footer / 2, w, footer);
		box(leftPanel, inset / 2, h / 2, inset, h);
		box(rightPanel, w - inset / 2, h / 2, inset, h);
		return { top: headerHeight, bottom: footer, side: inset };
	}
	function display(state) {
		lap.text = String.format(L('ra_lap'), state.lap, state.gates, state.total);
		if (warning.visible !== state.missed) warning.visible = state.missed;
		speed.text = String.format(L('ra_speed'), state.speed);
		gear.text = String.format(L('ra_gear'), car.gear, car.engineRpm);
		road.backgroundColor = state.damaged ? '#902e25' : blue;
		road.text = state.surface === 'grass' ? L('ra_grass') :
			state.surface === 'gravel' ? L('ra_gravel') : car.drifting ? L('ra_drift') : L('ra_asphalt');
		boost.text = state.charge === 100 ? L('ra_turbo') : String.format(L('ra_charge'), state.charge);
		boost.backgroundColor = state.surface === 'asphalt' && state.charge === 100 ? gold : '#8b99ae';
	}
	return { layout: layout, display: display, release: release };
};
