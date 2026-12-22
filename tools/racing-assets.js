// Rebuild the small Classic example assets with Node and librsvg.
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const root = path.join(__dirname, '../example');

function render(file, width, height, body) {
	const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="' + width + '" height="' + height + '">' + body + '</svg>';
	execFileSync('rsvg-convert', ['-o', path.join(root, 'assets', file + '.png')], { input: svg });
}

// Pending, next and cleared. Leave the racing line and road arrows visible.
const gates = ['#e7efff', '#42fff2', '#93f4b2'].map((color, frame) => {
	const active = frame === 1;
	const end = frame === 2
		? '<path d="M-14 0L-4 11L16 -12" fill="none" stroke="#16342e" stroke-width="8"/>'
		: '<path d="M-16 7L0 -10L16 7" fill="none" stroke="#102338" stroke-width="8"/>';
	const flags = [32, 352].map(x => `<g transform="translate(${x} 48)">
		<rect x="-28" y="-34" width="56" height="68" rx="12" fill="#0e2031" stroke="#0e2031" stroke-width="6"/>
		<rect x="-25" y="-31" width="50" height="62" rx="10" fill="${color}"/>${end}
	</g>`).join('');
	return `<g transform="translate(${frame * 384} 0)" opacity="${active ? 1 : frame === 0 ? 0.72 : 0.45}">
		<path d="M32 48H142M242 48H352" stroke="#132534" stroke-width="${active ? 18 : 11}" stroke-dasharray="16 8"/>
		<path d="M32 48H142M242 48H352" stroke="${color}" stroke-width="${active ? 12 : 6}" stroke-dasharray="16 8"/>
		${flags}</g>`;
}).join('');
render('racing-gate', 1152, 96, gates);

render('racing-wheel', 288, 288, `
<defs>
 <linearGradient id="rubber" x2="0" y2="1">
  <stop stop-color="#536178"/><stop offset=".48" stop-color="#182238"/><stop offset="1" stop-color="#394863"/>
 </linearGradient>
</defs>
<g transform="translate(144 144)">
 <path d="M-124 -25 L-48 -18 L0 -30 L48 -18 L124 -25 V16 L48 24 L23 48 L16 123 H-16 L-23 48 L-48 24 L-124 16Z" fill="#9fbbcd" stroke="#0b1322" stroke-width="9"/>
 <path d="M-115 -6H115 M0 28V124" stroke="#40506b" stroke-width="11"/>
 <circle r="122" fill="none" stroke="#7287a1" stroke-width="39"/>
 <circle r="122" fill="none" stroke="#080f1c" stroke-width="34"/>
 <circle r="122" fill="none" stroke="url(#rubber)" stroke-width="26"/>
 <path d="M-110 -52 A122 122 0 0 0 -110 52 M110 -52 A122 122 0 0 1 110 52" stroke="#101a2c" stroke-width="31" stroke-linecap="round" fill="none"/>
 <path d="M-103 -61 A120 120 0 0 1 -36 -114 M103 -61 A120 120 0 0 0 36 -114" stroke="#53dfdd" stroke-width="5" fill="none"/>
 <rect x="-9" y="-140" width="18" height="36" rx="3" fill="#ffc947"/>
 <circle r="58" fill="#111b2d" stroke="#566984" stroke-width="6"/>
 <circle r="51" fill="#17253b" stroke="#070f20" stroke-width="5"/>
</g>`);

// Fixed seed keeps the gravel reproducible. The patch covers half a lane.
let seed = 42;
function random(n) {
	seed = seed * 16807 % 2147483647;
	return seed % n;
}
let gravel = '<rect width="96" height="24" fill="#bf8548"/>';
for (let i = 0; i < 480; i++) {
	gravel += '<rect x="' + random(96) + '" y="' + random(24) + '" width="2" height="1" fill="' +
		['#97613a', '#deab64', '#efc37a', '#a97144'][random(4)] + '"/>';
}

// Each texture pixel covers four world pixels.
const circuit = require('../example/racing-circuit');
function renderCircuit(arrows) {
	const pixels = circuit.size / 4;
	const density = (circuit.size / 2048) ** 2;
	const route = circuit.line.map(p => p.map(Math.round).join(',')).join(' ');
	const width = circuit.halfWidth * 2;
	let art = `<defs>
	 <pattern id="lawn" width="128" height="128" patternUnits="userSpaceOnUse">
	  <rect width="128" height="128" fill="#468751"/>
	  <path d="M0 0H64V64H0ZM64 64H128V128H64Z" fill="#4a9053"/>
	 </pattern>
	 <pattern id="flag" width="56" height="56" patternUnits="userSpaceOnUse">
	  <rect width="56" height="56" fill="#faf9f0"/>
	  <path d="M0 0H28V28H0ZM28 28H56V56H28Z" fill="#141823"/>
	 </pattern>
	 <path id="road" d="M${route}Z" fill="none" stroke-linejoin="round"/>
	</defs><g transform="scale(${pixels / circuit.size})">
	<rect width="${circuit.size}" height="${circuit.size}" fill="url(#lawn)"/>`;
	for (let n = 0; n < 1100 * density; n++) {
		art += `<rect x="${random(circuit.size)}" y="${random(circuit.size)}" width="12" height="6" fill="#abd465" opacity=".3"/>`;
	}
	art += `<use href="#road" stroke="#224f41" stroke-width="${width + 56}"/>
	<use href="#road" stroke="#f3f3dc" stroke-width="${width + 40}"/>
	<use href="#road" stroke="#ec5346" stroke-width="${width + 40}" stroke-dasharray="52 52"/>
	<use href="#road" stroke="#343743" stroke-width="${width}"/>
	<use href="#road" stroke="#505361" stroke-width="${width - 20}"/>
	<use href="#road" stroke="#464955" stroke-width="${width - 48}"/>
	<use href="#road" stroke="#888c96" stroke-width="6" stroke-dasharray="36 42"/>`;
	for (let n = 0; n < 3000 * density; n++) {
		const x = random(circuit.size), y = random(circuit.size);
		if (circuit.depth(x, y) < -14) art += `<rect x="${x}" y="${y}" width="8" height="5" fill="#979aa1" opacity=".22"/>`;
	}
	const patch = circuit.gravel;
	art += `<g transform="translate(${patch.x} ${patch.y}) scale(${patch.width / 96} ${patch.height / 24})">${gravel}</g>
	<rect x="${circuit.finishX - 28}" y="${circuit.startY - circuit.halfWidth}" width="56" height="${width}" fill="url(#flag)"/>`;
	for (const [x, y, angle] of arrows) {
		art += `<path transform="translate(${x} ${y}) rotate(${angle})" d="M-40 -36L-10 0L-40 36M6 -36L36 0L6 36"
			fill="none" stroke="#ffcf64" stroke-width="15" stroke-linejoin="round"/>`;
	}
	render('racing-circuit', pixels, pixels, art + '</g>');
}

renderCircuit([[1250, 1816, 0], [1456, 980, -90], [840, 232, 180],
	[666, 684, 0], [700, 1136, 180], [218, 1476, 90]]);

// Give the scenery its own seed so changes to the road leave the trees in place.
seed = 2028955321;
// The middle 512 px sit under the active map. The rail meets the solid perimeter.
let verge = `<defs>
 <pattern id="turf" width="64" height="64" patternUnits="userSpaceOnUse">
  <rect width="64" height="64" fill="#427945"/>
  <path d="M0 0h32v32H0zM32 32h32v32H32z" fill="#497f47"/>
 </pattern>
 <g id="tree">
  <circle cx="4" cy="6" r="16" fill="#173e30" opacity=".45"/>
  <circle r="16" fill="#174936"/>
  <circle cy="-2" r="14" fill="#28643c"/>
  <circle cx="-4" cy="-6" r="9" fill="#438346"/>
  <circle cx="6" cy="-4" r="6" fill="#38773e"/>
  <circle cx="-6" cy="-9" r="4" fill="#66974a"/>
 </g>
</defs>
<rect width="1024" height="1024" fill="url(#turf)"/>`;
seed = 716;
for (let i = 0; i < 2400; i++) {
	const x = random(1024), y = random(1024);
	if (Math.max(Math.abs(x - 512), Math.abs(y - 512)) < 286) continue;
	verge += '<rect x="' + x + '" y="' + y + '" width="4" height="2" fill="#b0c361" opacity=".3"/>';
}
for (let i = 0; i < 640; i++) {
	const x = random(1024), y = random(1024);
	if (Math.max(Math.abs(x - 512), Math.abs(y - 512)) < 301) continue;
	verge += '<use href="#tree" transform="translate(' + x + ' ' + y + ') scale(' + (0.55 + random(80) / 100) + ')"/>';
}
verge += `<g fill="none">
 <rect x="242" y="242" width="540" height="540" stroke="#284f33" stroke-width="20"/>
 <rect x="242" y="242" width="540" height="540" stroke="#a69978" stroke-width="16"/>
 <rect x="242" y="242" width="540" height="540" stroke="#c2b18c" stroke-width="11"/>
 <rect x="251" y="251" width="522" height="522" stroke="#212b36" stroke-width="10"/>
 <rect x="251" y="251" width="522" height="522" stroke="#66747c" stroke-width="6"/>
 <rect x="251" y="251" width="522" height="522" stroke="#d7e0dd" stroke-width="3"/>
 <rect x="251" y="251" width="522" height="522" stroke="#394b54" stroke-width="7" stroke-dasharray="2 16"/>
</g>`;
render('racing-verge', 1024, 1024, verge);

// The module runner needs the English strings in Android's default resources.
const dir = path.join(root, 'platform/android/res/values');
fs.mkdirSync(dir, { recursive: true });
fs.copyFileSync(path.join(root, 'i18n/en/strings.xml'), path.join(dir, 'examples.xml'));
