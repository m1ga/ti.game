var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('push_title'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	var view = Game.createGameView({ backgroundColor: '#101e32' });
	win.add(view);
	var sheet = Game.createSpriteSheet({ image: 'assets/wall.png', frameWidth: 32, frameHeight: 32, smoothing: false });
	var width, height;
	function block(x, y, angle, mass, speed) {
		var size = Math.min(width * 0.13, height * 0.14);
		view.add(Game.createSprite({
			sheet: sheet, x: x, y: y, width: size, height: size * 0.76, rotation: angle,
			tintColor: speed ? '#ffdd72' : '#77efff', velocityX: speed, linearDamping: 1,
			hitboxShape: 'rotatedRect', solidMode: 'push', mass: mass, restitution: 0.8,
			collisionGroup: 'blocks', solidWith: ['blocks']
		}));
	}
	function replay() {
		if (!width) return;
		view.removeAllSprites();
		[1, 3].forEach(function (mass, i) {
			var y = height * (0.41 + 0.29 * i);
			block(width * 0.15, y, -14, 1, width * 0.65);
			block(width * 0.57, y, 18, mass, 0);
		});
	}
	view.addEventListener('resize', function (e) {
		width = e.width;
		height = e.height;
		replay();
	});
	[L('push_equal'), L('push_heavy')].forEach(function (text, i) {
		win.add(Ti.UI.createLabel({ text: text, color: '#b7e7ff', top: i ? '53%' : '24%',
			font: { fontWeight: 'bold', fontSize: 14 }, touchEnabled: false }));
	});
	var button = Ti.UI.createButton({ title: L('push_again'), bottom: '4%', height: 42,
		width: 170, borderRadius: 10, color: '#122238', backgroundColor: '#60e6ce' });
	button.addEventListener('click', replay);
	win.add(button);
	require('/backnav')(win);
	win.open();
};
