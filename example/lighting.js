var Game = require('ti.game');

module.exports = function () {
	var win = Ti.UI.createWindow({ title: L('light_title'), extendSafeArea: false, theme: 'Theme.Titanium.DayNight' });
	var view = Game.createGameView({ backgroundColor: '#080c1c' });
	win.add(view);
	function sheet(name, width, height) {
		return Game.createSpriteSheet({ image: 'assets/' + name + '.png', frameWidth: width, frameHeight: height });
	}
	var meadow = sheet('meadow', 270, 480), ship = sheet('ship', 64, 64);
	var beam = sheet('spotlight', 256, 256), bridge = sheet('street', 512, 64);
	var enabled = true, primary, accent;
	function add(texture, mode, x, y, width, height, z, tint) {
		var sprite = Game.createSprite({ sheet: texture, blend: mode, tintColor: tint, touchEnabled: false,
			x: x, y: y, width: width, height: height, zIndex: z });
		view.add(sprite);
		return sprite;
	}
	view.addEventListener('resize', function (e) {
		view.removeAllSprites();
		var w = e.width, h = e.height, size = Math.min(w, h);
		var scale = Math.max(w / 270, h / 480);
		add(meadow, 'lit', w / 2, h / 2, 270 * scale, 480 * scale, 0, '#142047');
		add(ship, 'litBase', w * 0.32, h * 0.5, size * 0.26, size * 0.26, 1, '#465684');
		add(ship, 'litBody', w * 0.68, h * 0.5, size * 0.26, size * 0.26, 1, '#465684');
		primary = add(beam, 'light', w * 0.2, h * 0.4, size * 0.8, size * 0.8, 2, '#ffe7a3');
		// A deck hides the lower beam. The movable light above it still reaches the deck.
		add(bridge, 'litCover', w / 2, h * 0.71, w, size * 0.11, 3, '#344269');
		accent = add(beam, 'lightAccent', w * 0.68, h * 0.55, size * 0.7, size * 0.7, 4, '#7eefff');
		primary.visible = accent.visible = enabled;
		primary.followPath([[w * 0.2, h * 0.4], [w * 0.8, h * 0.4], [w * 0.8, h * 0.74], [w * 0.2, h * 0.74]],
			{ speed: w * 0.2, loop: true, smoothing: size * 0.09 });
	});
	view.addEventListener('tap', function (e) {
		if (enabled && accent) accent.animate({ x: e.x, y: e.y, duration: 220 });
	});
	win.add(Ti.UI.createLabel({ text: L('light_hint'), top: '25%', touchEnabled: false,
		color: '#ffffff', backgroundColor: '#172541', borderRadius: 10, width: 248, height: 32,
		textAlign: 'center', font: { fontSize: 14 } }));
	var toggle = Ti.UI.createButton({ title: L('light_off'), bottom: '5%', width: 152,
		height: 42, borderRadius: 10, color: '#14223c', backgroundColor: '#7eefff' });
	toggle.addEventListener('click', function () {
		enabled = !enabled;
		if (primary) primary.visible = accent.visible = enabled;
		toggle.title = enabled ? L('light_off') : L('light_on');
	});
	win.add(toggle);
	require('/backnav')(win);
	win.open();
};
