var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('motion_title'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	var view = Game.createGameView({ backgroundColor: '#0c1531', maxFps: 60 });
	win.add(view);
	var stars = Game.createSpriteSheet({ image: 'assets/stars.png', frameWidth: 512, frameHeight: 512, repeat: true });
	var ships = Game.createSpriteSheet({ image: 'assets/ship.png', frameWidth: 64, frameHeight: 64 });
	var sky = Game.createSprite({ sheet: stars, tileRepeat: true, touchEnabled: false, opacity: 0.6 });
	// Native dragging also selects low-latency presentation on supported
	// Android devices. The ghost and camera need no presentation settings.
	var source = Game.createSprite({ sheet: ships, draggable: true, zIndex: 2 });
	var ghost = Game.createSprite({ sheet: ships, touchEnabled: false, tintColor: '#60faff', opacity: 0.7, visible: false });
	view.add(sky);
	view.add(source);
	view.add(ghost);
	var hint = Ti.UI.createLabel({ text: L('motion_hint'), color: '#ffffff', top: '26%', width: '94%', textAlign: 'center',
		font: { fontSize: 15, fontWeight: 'bold' }, touchEnabled: false });
	win.add(hint);
	var timer, width, height, saved, duration, generation = 0;
	var mode = 'idle';
	var capacity = 4096;
	function button(title, left, action) {
		var control = Ti.UI.createButton({ title: title, left: left, width: '40%', bottom: '5%',
			height: 44, borderRadius: 9, backgroundColor: '#80e9ea', color: '#101935', font: { fontSize: 13 } });
		control.addEventListener('click', action);
		win.add(control);
		return control;
	}
	var compare = button(L('motion_compare'), '8%', function () {
		var cancel = mode === 'armed' || mode === 'ready' || mode === 'following';
		stop();
		if (!cancel) {
			mode = 'armed';
			compare.title = L('motion_cancel');
		}
		hint.text = cancel ? L('motion_hint') : L('motion_loop');
	});
	var replay = button(L('motion_play'), '52%', function () {
		if (!saved) return;
		stop();
		if (!view.beginMotionTrack(source, capacity)) return fail();
		play();
	});
	replay.enabled = false;

	function stop() {
		if (mode === 'ready') view.timeScale = 1;
		mode = 'idle';
		generation++;
		if (timer != null) view.cancelTimer(timer);
		timer = null;
		view.endMotionTrack();
		view.endMotionCapture(false);
		compare.enabled = true;
		compare.title = L('motion_compare');
		replay.enabled = !!saved;
	}
	function later(ms, action) {
		var current = generation;
		timer = view.after(ms, function () {
			if (current !== generation) return;
			timer = null;
			action();
		});
	}
	function fail() {
		stop();
		hint.text = L('motion_error');
	}
	function play(crossing) {
		if (!view.playMotionTrack(ghost, -1, saved, Math.round(duration))) return fail();
		hint.text = crossing >= 0 ? String.format(L('motion_cross'), Math.round(crossing)) : L('motion_playing');
		later(Math.ceil(duration), function () {
			stop();
			hint.text = L('motion_done');
		});
	}
	// MotionCapture hides the ghost at the end of the reference pass.
	function finishComparison() {
		if (ghost.visible) return later(100, finishComparison);
		var csv = view.endMotionCapture(true);
		if (!csv) return fail();
		stop();
		var rows = csv.trim().split('\n');
		var distance = 0, samples = 0;
		for (var i = 1; i < rows.length; i++) {
			var row = rows[i].split(',');
			if (row[0] !== '2' || !row[10]) continue;
			// Only rows with a visible copy contain copyX and copyY.
			distance += Math.hypot(row[2] - row[10], row[3] - row[11]);
			samples++;
		}
		hint.text = samples ? String.format(L('motion_result'), Math.round(distance / samples), rows.length - 1) : L('motion_error');
	}
	source.addEventListener('dragstart', function () {
		// Record the native motion directly. The throttled drag event is
		// intended for observers and would miss intermediate positions.
		if (!width || mode === 'following') return;
		if (mode === 'ready') {
			if (!view.playMotionCapture(ghost, -1)) return fail();
			view.timeScale = 1;
			mode = 'following';
			hint.text = L('motion_ghost');
			later(100, finishComparison);
			return;
		}
		var armed = mode === 'armed';
		stop();
		var started = armed ? view.startMotionCapture(source, capacity) : view.beginMotionTrack(source, capacity);
		if (!started) return fail();
		mode = armed ? 'reference' : 'recording';
		compare.enabled = replay.enabled = false;
		hint.text = armed ? L('motion_reference') : L('motion_drag');
	});
	source.addEventListener('dragend', function () {
		if (mode === 'reference') {
			// Freeze sampling between passes. Touch still works at timeScale 0.
			view.timeScale = 0;
			mode = 'ready';
			compare.title = L('motion_cancel');
			compare.enabled = true;
			hint.text = L('motion_ready');
			return;
		}
		if (mode !== 'recording') return;
		var time = view.motionTrackTime();
		if (time <= 0) {
			stop();
			hint.text = L('motion_hint');
			return;
		}
		var crossing = view.motionCrossing(width / 2, height / 2, 1, 0, height / 2, 0);
		var data = view.splitMotionTrack(time, true);
		if (!data) return fail();
		saved = data;
		duration = time;
		mode = 'idle';
		compare.enabled = replay.enabled = true;
		play(crossing);
	});
	view.addEventListener('resize', function (e) {
		if (!e.width || !e.height || (width === e.width && height === e.height)) return;
		saved = null;
		stop();
		sky.width = width = e.width;
		sky.height = height = e.height;
		sky.x = width / 2;
		sky.y = height / 2;
		source.width = source.height = ghost.width = ghost.height = Math.min(width, height) * 0.18;
		source.x = width * 0.24;
		source.y = height * 0.55;
		hint.text = L('motion_hint');
	});
	win.addEventListener('close', stop);
	require('/backnav')(win);
	win.open();
};
