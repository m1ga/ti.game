var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('push_title'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	// Keep the dark frame of wall.png visible at contact.
	var view = Game.createGameView({ backgroundColor: '#eaf2f8', timeScale: 0.5 });
	win.add(view);
	var wall = Game.createSpriteSheet({ image: 'assets/wall.png', frameWidth: 32, frameHeight: 32, smoothing: false });
	var ball = Game.createSpriteSheet({ image: 'assets/ball.png', frameWidth: 64, frameHeight: 64 });
	var width, height, span;
	var blockWidth = 0.15, ballSize = 0.12, ballScale = 0.9;
	var leftAngles = [-25, 0, 25], rightAngles = [18, -18, 0];
	var leftIndex = 0, rightIndex = 0;
	var useBall = true;

	function body(sheet, x, y, rotation, mass, speed) {
		var round = sheet === ball;
		view.add(Game.createSprite({
			sheet: sheet, x: x, y: y, rotation: rotation, pixelSnap: true,
			width: span * (round ? ballSize : blockWidth), height: span * (round ? ballSize : 0.14),
			tintColor: speed ? '#ffdd72' : (round ? '#1686cc' : '#77efff'),
			hitboxShape: round ? 'circle' : 'rotatedRect', hitboxScale: round ? ballScale : 1,
			velocityX: speed, linearDamping: 1, solidMode: 'push', mass: mass, restitution: 0.8,
			collisionGroup: 'bodies', solidWith: ['bodies']
		}));
	}

	function replay() {
		if (!span) return;
		var tilt = leftAngles[leftIndex];
		// Aim at the face midpoint. At contact the ball centre sits one radius beyond it.
		var distance = span * (blockWidth + ballSize * ballScale) / 2;
		var offsetY = useBall ? distance * Math.sin(tilt * Math.PI / 180) : 0;
		view.removeAllSprites();
		[1, 3].forEach(function (mass, i) {
			var y = height * (i ? 0.66 : 0.27);
			body(wall, width / 2 - span * 0.36, y, tilt, 1, span * 0.68);
			body(useBall ? ball : wall, width / 2 + span * 0.03, y + offsetY, useBall ? 0 : rightAngles[rightIndex], mass, 0);
		});
	}

	view.addEventListener('resize', function (e) {
		width = e.width;
		height = e.height;
		// Leave room for the deflected block above and below each lane.
		span = Math.min(width, height * 0.64);
		replay();
	});
	[L('push_equal'), L('push_heavy')].forEach(function (text, i) {
		win.add(Ti.UI.createLabel({ text: text, color: '#122238', top: i ? '44%' : '5%',
			font: { fontWeight: 'bold', fontSize: 14 }, touchEnabled: false }));
	});

	function button(color, click) {
		var control = Ti.UI.createButton({ bottom: '4%', height: 44, borderRadius: 10,
			color: '#122238', backgroundColor: color, font: { fontSize: 13 } });
		control.addEventListener('click', click);
		win.add(control);
		return control;
	}
	var target = button('#c9deee', function () {
		useBall = !useBall;
		updateControls();
		replay();
	});
	var left = button('#ffe0a6', function () {
		leftIndex = (leftIndex + 1) % leftAngles.length;
		updateControls();
		replay();
	});
	var right = button('#a9e5ef', function () {
		rightIndex = (rightIndex + 1) % rightAngles.length;
		updateControls();
		replay();
	});
	var again = button('#60e6ce', replay);
	again.title = L('push_again');

	function updateControls() {
		target.title = useBall ? L('push_blocks') : L('push_balls');
		left.title = String.format(useBall ? L('push_angle') : L('push_left'), leftAngles[leftIndex]);
		right.title = String.format(L('push_right'), rightAngles[rightIndex]);
		right.visible = !useBall;
		var controls = useBall ? [target, left, again] : [target, left, right, again];
		var step = 96 / controls.length;
		controls.forEach(function (control, i) {
			control.width = (step - 2) + '%';
			control.left = (3 + i * step) + '%';
		});
	}
	updateControls();
	require('/backnav')(win);
	win.open();
};
