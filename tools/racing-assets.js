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

// The circuit uses the Speedway palette and bend-only kerbs from Titanium Racer.
// Arc samples are at most 24 units apart. Longer segments are the straights.
const circuit = require('../example/racing-circuit');
function renderCircuit(arrows) {
	const { line, size, halfWidth, finishX, startY, gravel: patch } = circuit;
	const route = line.map(([x, y]) => [x.toFixed(2), y.toFixed(2)].join(','));
	const bends = route.map((p, i) => {
		const [x, y] = line[i], prev = line[(i + line.length - 1) % line.length];
		return (Math.hypot(x - prev[0], y - prev[1]) > 24 ? 'M' : 'L') + p;
	}).join('');
	const width = halfWidth * 2;
	const grain = Array.from({ length: 220 }, () => `<rect x="${random(256)}" y="${random(256)}" width="4" height="2"/>`).join('');
	const fans = ['#fc4b40', '#faf5ca', '#3caada', '#ffcd35', '#39465d'];
	const crowd = Array.from({ length: 64 }, (_, i) =>
		`<circle cx="${15 + (i % 16) * 10.5}" cy="${16 + Math.floor(i / 16) * 16}" r="4" fill="${fans[random(fans.length)]}"/>`).join('');
	let art = `<defs>
	 <pattern id="grain" width="256" height="256" patternUnits="userSpaceOnUse">
	  <g fill="#d4dfeb" opacity=".19">${grain}</g>
	 </pattern>
	 <linearGradient id="turf" x2=".32" y2="1">
	  <stop stop-color="#3b8844"/><stop offset=".55" stop-color="#69aa41"/><stop offset="1" stop-color="#418b41"/>
	 </linearGradient>
	 <pattern id="mown" width="152" height="152" patternUnits="userSpaceOnUse" patternTransform="rotate(-12)">
	  <rect width="76" height="152" fill="#214d39" opacity=".13"/>
	 </pattern>
	 <pattern id="flag" width="56" height="56" patternUnits="userSpaceOnUse">
	  <rect width="56" height="56" fill="#fffdf0"/>
	  <path d="M0 0H28V28H0ZM28 28H56V56H28Z" fill="#141823"/>
	 </pattern>
	 <path id="road" d="M${route.join(' ')}Z" fill="none" stroke-linejoin="round"/>
	 <path id="bends" d="${bends}" fill="none" stroke-linejoin="round"/>
	 <g id="tree">
	  <circle cx="8" cy="13" r="37" fill="#123933" opacity=".38"/>
	  <circle r="36" fill="#164e40"/>
	  <circle cx="-12" cy="-9" r="22" fill="#33824c"/>
	  <circle cx="12" cy="-12" r="21" fill="#33824c"/>
	  <circle cx="3" cy="7" r="20" fill="#33824c"/>
	  <circle cx="-10" cy="-17" r="15" fill="#88b841"/>
	  <circle cx="11" cy="-20" r="9" fill="#a0cc4a"/>
	 </g>
	 <g id="stand">
	  <rect x="6" y="12" width="187" height="92" rx="5" fill="#153e32" opacity=".52"/>
	  <rect width="188" height="90" rx="5" fill="#182e43"/>
	  <rect x="4" y="4" width="180" height="82" fill="#aab8c3"/>
	  <rect x="9" y="8" width="170" height="70" fill="#2e4669"/>
	  <path d="M14 16h160M14 32h160M14 48h160M14 64h160" stroke="#182e43" stroke-width="12"/>
	  ${crowd}
	  <path d="M94 8v70" stroke="#384559" stroke-width="13"/>
	  <rect x="4" y="70" width="180" height="16" fill="#fff4d7"/>
	 </g>
	 <g id="pennant">
	  <ellipse cx="5" cy="21" rx="12" ry="6" fill="#24442f" opacity=".6"/>
	  <path d="M0 20V-30" stroke="#fff5d4" stroke-width="5"/>
	  <path d="M2 -30L40 -18L2 -6Z"/>
	 </g>
	</defs>
	<rect width="${size}" height="${size}" fill="url(#turf)"/>
	<rect width="${size}" height="${size}" fill="url(#mown)"/>`;
	for (let i = 0; i < 2400; i++) {
		art += `<rect x="${random(size)}" y="${random(size)}" width="7" height="3" fill="#cfeb72" opacity=".32"/>`;
	}
	// Keep scenery clear of the road, including the gate posts.
	for (let i = 0; i < 350; i++) {
		const x = random(size), y = random(size);
		if (Math.min(x, y, size - x, size - y) < 58) continue;
		if (circuit.depth(x, y) < 73 || (y > 1320 && y < 1600 && x > 420 && x < 1550)) continue;
		art += `<use href="#tree" transform="translate(${x} ${y}) scale(${0.55 + random(62) / 100})"/>`;
	}
	for (let i = 0; i < 5; i++) {
		art += `<use href="#stand" x="${finishX - 475 + 190 * i}" y="${startY - 391}"/>`;
	}
	for (let i = 0; i < 11; i++) {
		art += `<use href="#pennant" x="${finishX - 470 + i * 94}" y="${startY - 419}" fill="${i % 2 ? '#ffdf43' : '#ff303e'}"/>`;
	}
	// Asphalt masks the center of the kerbs so the contact boundary stays exact.
	art += `<use href="#road" stroke="#28643d" stroke-width="${width + 72}"/>
	<use href="#road" stroke="#202d42" stroke-width="${width + 46}"/>
	<use href="#bends" stroke="#fffbeb" stroke-width="${width + 34}" stroke-linecap="round"/>
	<use href="#bends" stroke="#ef4444" stroke-width="${width + 34}" stroke-dasharray="42 42"/>
	<use href="#road" stroke="#353e4a" stroke-width="${width}"/>
	<use href="#road" stroke="#fbf6dc" stroke-width="${width - 12}"/>
	<use href="#road" stroke="#404a56" stroke-width="${width - 20}"/>
	<use href="#road" stroke="#495360" stroke-width="${width - 46}"/>
	<use href="#road" stroke="#424c58" stroke-width="132"/>
	<use href="#road" stroke="#3c4550" stroke-width="77"/>
	<use href="#road" stroke="#424c58" stroke-width="49"/>
	<use href="#road" stroke="url(#grain)" stroke-width="${width - 28}"/>
	<use href="#road" stroke="#b8c1c7" stroke-width="5" stroke-dasharray="38 50"/>`;
	art += `<g transform="translate(${patch.x} ${patch.y}) scale(${patch.width / 96} ${patch.height / 24})">${gravel}</g>
	<rect x="${finishX - 28}" y="${startY - halfWidth}" width="56" height="${width}" fill="url(#flag)"/>`;
	for (let i = 0; i < 6; i++) {
		art += `<path transform="translate(${finishX - 90 - 78 * i} ${startY + (i % 2 ? 65 : -65)})"
			d="M-30 -33H0V33H-30" stroke="#fff5d7" stroke-width="5" fill="none"/>`;
	}
	for (const [x, y, angle] of arrows) {
		art += `<path transform="translate(${x} ${y}) rotate(${angle})" d="M-40 -36L-10 0L-40 36M6 -36L36 0L6 36"
			fill="none" stroke="#ffcf64" stroke-width="15" stroke-linejoin="round"/>`;
	}
	render('racing-circuit', size, size, art);
}

renderCircuit([[1250, 1816, 0], [1650, 735, -20], [840, 232, 180],
	[850, 684, 0], [530, 1136, 180], [270, 1656, 58]]);

// Give the scenery its own seed so changes to the road leave the trees in place.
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
