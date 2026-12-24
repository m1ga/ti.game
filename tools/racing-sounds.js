// Run with Node to regenerate the bundled mono PCM effects. No runtime synthesis.
const fs = require('node:fs');
const path = require('node:path');
const rate = 22050;
const sin = cycles => Math.sin(2 * Math.PI * cycles);

function write(name, duration, sample) {
	const frames = Math.round(rate * duration);
	const wav = Buffer.alloc(44 + frames * 2);
	wav.write('RIFF');
	wav.writeUInt32LE(wav.length - 8, 4);
	wav.write('WAVEfmt ', 8);
	wav.writeUInt32LE(16, 16);
	wav.writeUInt16LE(1, 20);
	wav.writeUInt16LE(1, 22);
	wav.writeUInt32LE(rate, 24);
	wav.writeUInt32LE(rate * 2, 28);
	wav.writeUInt16LE(2, 32);
	wav.writeUInt16LE(16, 34);
	wav.write('data', 36);
	wav.writeUInt32LE(frames * 2, 40);
	const data = Array.from({ length: frames }, (_, i) => sample(i / rate, i));
	const mean = data.reduce((sum, x) => sum + x, 0) / frames;
	const peak = data.reduce((max, x) => Math.max(max, Math.abs(x - mean)), 0);
	data.forEach((x, i) => wav.writeInt16LE(Math.round(26000 * (x - mean) / peak), 44 + i * 2));
	fs.writeFileSync(path.join(__dirname, '../example/assets/racing-' + name + '.wav'), wav);
}

// One second of periodic, seeded noise. Wrap the filter at the loop seam.
let seed = 73;
const noise = Array.from({ length: rate }, () => (seed = seed * 16807 % 2147483647) / 1073741824 - 1);
function smooth(width) {
	return noise.map((_, i) => {
		let sum = 0;
		for (let k = 0; k < width; k++) sum += noise[(i + rate - k) % rate];
		return sum / Math.sqrt(width);
	});
}
const air = smooth(5), grit = smooth(18), rumble = smooth(80);

// Model each exhaust pulse separately. Wrap its decay into the next lap
// of the buffer so there is no gap or click when the one-second loop repeats.
function engine(name, pulses, brightness) {
	const exhaust = new Float64Array(rate);
	const cylinders = [1, 0.73, 0.91, 0.65];
	for (let n = 0; n < pulses; n++) {
		const cycle = n / pulses;
		const timing = 0.19 * sin(3 * cycle) + 0.09 * sin(7 * cycle) + 0.045 * noise[n];
		const start = Math.round((n + timing) * rate / pulses);
		const force = cylinders[n % 4] * (1 + 0.18 * noise[n + pulses]);
		for (let j = 0; j < rate * 0.05; j++) {
			const i = (rate + start + j) % rate;
			const t = j / rate;
			const attack = 1 - Math.exp(-2400 * t);
			const body = sin(118 * t + 0.32 * attack) * Math.exp(-115 * t);
			const crack = sin(390 * t + 0.18 * attack) + 0.45 * sin(710 * t) + 0.65 * air[i];
			exhaust[i] += force * attack * (body + brightness * crack * Math.exp(-330 * t));
		}
	}
	write(name, 1, (t, i) => Math.tanh(1.55 * exhaust[i] + 0.13 * rumble[i] + 0.1 * grit[i]));
}
engine('cruise', 76, 0.48);
engine('rev', 184, 0.86);

write('skid', 1, (t, i) => 0.48 * air[i] + 0.3 * noise[i] +
	0.42 * sin(946 * t + 1.2 * sin(19 * t)) + 0.2 * sin(1310 * t + 2 * sin(11 * t)));
write('grass', 1, (t, i) => (rumble[i] + 0.4 * grit[i]) * (0.8 + 0.2 * sin(9 * t)));
write('gravel', 1, (t, i) => grit[i] + 0.7 * rumble[i] + air[i] * (0.35 + 1.4 * noise[i] ** 8));
write('turbo', 0.7, (t, i) => Math.min(1, t / 0.035) * (1 - t / 0.7) ** 2 *
	(air[i] + 0.5 * grit[i] + 0.38 * sin(280 * t + 910 * t * t)));
write('lap', 0.48, t => {
	const elapsed = t < 0.14 ? t : t - 0.14;
	const phase = (t < 0.14 ? 659.25 : 987.77) * elapsed;
	return (sin(phase) + 0.23 * sin(2 * phase)) * Math.min(1, elapsed * 160) *
		Math.exp(-9 * elapsed) * Math.min(1, (0.48 - t) * 60);
});
