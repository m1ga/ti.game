var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('motion_title'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	var view = Game.createGameView({ backgroundColor: '#0c1531', maxFps: 60 });
	win.add(view);
	var stars = Game.createSpriteSheet({ image: 'assets/stars.png', frameWidth: 512, frameHeight: 512, repeat: true });
	var ships = Game.createSpriteSheet({ image: 'assets/ship.png', frameWidth: 64, frameHeight: 64 });
	var sky = Game.createSprite({ sheet: stars, tileRepeat: true, touchEnabled: false, opacity: 0.6 });
	var source = Game.createSprite({ sheet: ships, draggable: true, zIndex: 2 });
	var ghost = Game.createSprite({ sheet: ships, touchEnabled: false, tintColor: '#60faff', opacity: 0.7, visible: false });
	view.add(sky);
	view.add(source);
	view.add(ghost);
	var hint = Ti.UI.createLabel({ text: L('motion_hint'), color: '#ffffff', top: '26%', textAlign: 'center',
		font: { fontSize: 15, fontWeight: 'bold' }, touchEnabled: false });
	win.add(hint);
	var timer, width, height, saved, duration, generation = 0;
	function button(title, left, action) {
		var control = Ti.UI.createButton({ title: title, left: left, width: '30%', bottom: '5%',
			height: 44, borderRadius: 9, backgroundColor: '#80e9ea', color: '#101935', font: { fontSize: 13 } });
		control.addEventListener('click', action);
		win.add(control);
		return control;
	}
	button(L('motion_track'), '3%', function () { record(true); });
	button(L('motion_compare'), '35%', function () { record(false); });
	var replay = button(L('motion_play'), '67%', function () {
		if (!saved) return;
		stop();
		if (!view.beginMotionTrack(source, 2048)) return fail();
		play();
	});
	replay.enabled = false;

	function stop() {
		generation++;
		if (timer != null) view.cancelTimer(timer);
		timer = null;
		view.endMotionTrack();
		view.endMotionCapture(false);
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
		if (!view.playMotionTrack(ghost, -1, saved, duration)) return fail();
		hint.text = crossing >= 0 ? String.format(L('motion_cross'), Math.round(crossing)) : L('motion_ghost');
		later(duration, function () {
			stop();
			hint.text = L('motion_done');
		});
	}
	function record(track) {
		if (!width) return;
		stop();
		replay.enabled = false;
		var started = track ? view.beginMotionTrack(source, 2048) : view.startMotionCapture(source, 2048);
		if (!started) return fail();
		hint.text = L('motion_drag');
		later(4000, function () {
			if (track) {
				var crossing = view.motionCrossing(width / 2, height / 2, 1, 0, height / 2, 0);
				var time = view.motionTrackTime();
				var data = view.splitMotionTrack(time, true);
				if (!data) return fail();
				saved = data;
				duration = Math.round(time);
				play(crossing);
			} else {
				if (!view.playMotionCapture(ghost, -1)) return fail();
				hint.text = L('motion_ghost');
				later(4000, function () {
					var csv = view.endMotionCapture(true);
					hint.text = csv ? String.format(L('motion_rows'), csv.trim().split('\n').length - 1) : L('motion_error');
					replay.enabled = !!saved;
				});
			}
		});
	}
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
