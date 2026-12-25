var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('scale_window'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	var view = Game.createGameView({ backgroundColor: '#101b32' });
	win.add(view);
	var android = Ti.Platform.osname === 'android';
	var info = Ti.UI.createView({ layout: 'vertical', top: '4%', left: 16, right: 16, height: Ti.UI.SIZE,
		backgroundColor: '#162445', borderRadius: 8, touchEnabled: false });
	if (!android) {
		// Apple examples have a back button instead of a title bar.
		info.add(Ti.UI.createLabel({ text: L('scale_window'), top: 10, color: '#cffaff',
			font: { fontSize: 16, fontWeight: 'bold' }, textAlign: 'center', touchEnabled: false }));
	}
	info.add(Ti.UI.createLabel({ text: L('scale_hint'), top: 10, bottom: 10, left: 12, right: 12,
		height: Ti.UI.SIZE, color: '#ffffff', textAlign: 'center', font: { fontSize: 14 }, touchEnabled: false }));
	win.add(info);
	function label(top, text) {
		var item = Ti.UI.createLabel({ text: text, top: top, width: 250, height: 30, borderRadius: 8,
			backgroundColor: '#162445', color: '#cffaff', textAlign: 'center', touchEnabled: false,
			font: { fontSize: 15, fontWeight: 'bold' } });
		win.add(item);
		return item;
	}
	var dimensions = label('30%', ''), position = label('78%', L('scale_tap'));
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
		if (!android) {
			var landscape = e.width > e.height;
			info.top = landscape ? 8 : 88;
			info.left = landscape ? 120 : 16;
		}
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
