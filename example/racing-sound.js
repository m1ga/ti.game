// All samples ship with the example. Only ti.game is needed for playback.
var Game = require('ti.game');

module.exports = function () {
	function sample(name, loop, volume) {
		return Game.createSound({ url: 'assets/racing-' + name + '.wav', loop: loop, volume: volume });
	}
	var bell = sample('lap', false, 0.24);
	var burst = sample('turbo', false, 0.42);

	// Start a loop only when it becomes audible. Calling play on every
	// update would overlap multiple copies of the same effect.
	function loop(name) {
		var sound = sample(name, true, 0);
		var level = 0;
		return function (volume) {
			if (level === volume) return;
			if (volume > 0) {
				sound.volume = volume;
				if (!level) sound.play();
			} else {
				sound.stop();
			}
			level = volume;
		};
	}
	var cruise = loop('cruise'), rev = loop('rev');
	var skid = loop('skid'), grass = loop('grass'), gravel = loop('gravel');

	function update(rpm, throttle, drift, ground, speedRatio) {
		// Crossfade the two running sounds from 900 to 7500 RPM.
		// RPM stays at 900 when parked. Fade to silence over the first
		// 15% of road speed, including when coasting or reversing.
		var mix = Math.max(0, Math.min(1, (rpm - 900) / 6600));
		var volume = (0.09 + 0.07 * Math.abs(throttle)) * Math.min(1, speedRatio / 0.15);
		cruise(volume * Math.sqrt(1 - mix));
		rev(volume * Math.sqrt(mix));

		var rolling = 0.26 * Math.min(1, speedRatio * 2);
		skid(ground === 'asphalt' ? 0.22 * drift : 0);
		grass(ground === 'grass' ? rolling : 0);
		gravel(ground === 'gravel' ? rolling : 0);
	}

	function stop() {
		[cruise, rev, skid, grass, gravel].forEach(function (setVolume) { setVolume(0); });
		bell.stop();
		burst.stop();
	}

	return {
		update: update, stop: stop,
		lap: function () { bell.play(); },
		boost: function () { burst.play(); }
	};
};
