var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('scale_title'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	var view = Game.createGameView({ backgroundColor: '#101b32' });
	win.add(view);
	function label(top, text) {
		var item = Ti.UI.createLabel({ text: text, top: top, width: 250, height: 30, borderRadius: 8,
			backgroundColor: '#162445', color: '#cffaff', textAlign: 'center', touchEnabled: false,
			font: { fontSize: 15, fontWeight: 'bold' } });
		win.add(item);
		return item;
	}
	var dimensions = label('26%', ''), position = label('78%', L('scale_tap'));
	var wall = Game.createSpriteSheet({ image: 'assets/wall.png', frameWidth: 32, frameHeight: 32,
		smoothing: false, repeat: true });
	var pattern = Game.createSprite({ sheet: wall, tileRepeat: true, pixelSnap: true, opacity: 0.7, touchEnabled: false });
	view.add(pattern);
	var dot = Game.createSpriteSheet({ image: 'assets/ball.png', frameWidth: 64, frameHeight: 64 });
	function line() {
		var sprite = Game.createSprite({ sheet: dot, tintColor: '#69fffa', pixelSnap: true, touchEnabled: false, zIndex: 1 });
		view.add(sprite);
		return sprite;
	}
	var horizontal = line(), vertical = line();
	function target(x, y) {
		horizontal.x = vertical.x = Math.round(x);
		horizontal.y = vertical.y = Math.round(y);
	}
	view.addEventListener('resize', function (e) {
		var size = Math.round(Math.min(e.width, e.height) * 0.23);
		pattern.width = e.width;
		pattern.height = e.height;
		pattern.x = e.width / 2;
		pattern.y = e.height / 2;
		vertical.height = horizontal.width = size;
		vertical.width = horizontal.height = 2;
		target(e.width / 2, e.height / 2);
		dimensions.text = String.format(L('scale_size'), e.width, e.height);
		position.text = L('scale_tap');
	});
	view.addEventListener('tap', function (e) {
		target(e.x, e.y);
		position.text = String.format(L('scale_point'), Math.round(e.x), Math.round(e.y));
	});
	require('/backnav')(win);
	win.open();
};
