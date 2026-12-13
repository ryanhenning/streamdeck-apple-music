/**
 * Cover pictures for Home page stations, drawn from the station's name. The app's own station covers come from
 * the network and nothing on disk ties them to a station, so each station gets a stable colour (from a hash of
 * its name) and a mark: initials for "<Artist> & Similar Artists Station" and other named stations, a radio mast
 * for your personal station, a compass for Discovery Station. Returns an SVG data URL for the touch strip.
 */
export function stationArt(name: string, options: { titleBelow?: boolean } = {}): string {
	// The personal station's name includes your name, which a Play Station key doesn't know; a fixed seed lets the
	// key and the dial show the same colour for it.
	const hue = hashOf(isPersonal(name) ? PERSONAL : name) % 360;
	const mark = markFor(name, options.titleBelow);
	const svg =
		`<svg xmlns="http://www.w3.org/2000/svg" width="144" height="144" viewBox="0 0 144 144">` +
		`<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">` +
		`<stop offset="0" stop-color="${hslHex(hue, 0.55, 0.52)}"/><stop offset="1" stop-color="${hslHex((hue + 40) % 360, 0.6, 0.24)}"/>` +
		`</linearGradient></defs>` +
		`<rect width="144" height="144" rx="20" fill="url(#g)"/>` +
		mark +
		`</svg>`;
	return `data:image/svg+xml;base64,${Buffer.from(svg).toString("base64")}`;
}

/** The text or glyph drawn on the cover. Exported for tests. */
export function markFor(name: string, titleBelow = false): string {
	if (name === DISCOVERY) return glyph(COMPASS, titleBelow);
	if (isPersonal(name)) return glyph(MAST, titleBelow);
	const text = initialsOf(name);
	const size = text.length > 1 ? 58 : 70;
	// Baseline set so capitals (about 0.7 em tall) sit centred: Stream Deck's SVG renderer ignores dy and
	// dominant-baseline, which left the initials sitting high.
	const baseline = Math.round(72 + size * 0.35);
	return (
		`<text x="72" y="${baseline}" text-anchor="middle" font-family="Segoe UI, Arial, sans-serif" ` +
		`font-weight="600" font-size="${size}" fill="#FFFFFF">${escapeXml(text)}</text>`
	);
}

/** "Brian Eno & Similar Artists Station" → "BE"; "blink-182 & Similar Artists Station" → "B". */
export function initialsOf(name: string): string {
	const subject = name.replace(/ & Similar Artists Station$/, "").replace(/ Station$/, "");
	const words = subject.split(/\s+/).filter((w) => /[\p{L}\p{N}]/u.test(w));
	const first = (w: string) => (w.match(/[\p{L}\p{N}]/u)?.[0] ?? "").toUpperCase();
	if (words.length === 0) return "";
	if (words.length === 1) return first(words[0]);
	return first(words[0]) + first(words[1]);
}

/** FNV-1a: a small, stable string hash, so a station keeps its colour between runs. */
function hashOf(text: string): number {
	let h = 0x811c9dc5;
	for (let i = 0; i < text.length; i++) {
		h ^= text.charCodeAt(i);
		h = Math.imul(h, 0x01000193);
	}
	return h >>> 0;
}

/** HSL to "#rrggbb": Stream Deck's SVG renderer ignores hsl() colours, which left the covers without a background. */
export function hslHex(h: number, s: number, l: number): string {
	const a = s * Math.min(l, 1 - l);
	const f = (n: number) => {
		const k = (n + h / 30) % 12;
		const c = l - a * Math.max(-1, Math.min(k - 3, 9 - k, 1));
		return Math.round(c * 255)
			.toString(16)
			.padStart(2, "0");
	};
	return `#${f(0)}${f(8)}${f(4)}`;
}

function escapeXml(text: string): string {
	return text.replace(/[<>&"']/g, (c) => `&#${c.charCodeAt(0)};`);
}

/** Name the Play Station key uses for the personal station; any "<Name>'s Station" gets the same cover. */
export const PERSONAL = "My Station";
export const DISCOVERY = "Discovery Station";

function isPersonal(name: string): boolean {
	return name === PERSONAL || (/[\u2019']s Station$/.test(name) && name !== DISCOVERY);
}

/** Draws a 24-unit glyph in the middle of the 144 px cover, or smaller and raised to leave room for a key title. */
function glyph(body: string, titleBelow = false): string {
	const place = titleBelow ? "translate(39 12) scale(2.75)" : "translate(30 30) scale(3.5)";
	return `<g transform="${place}" fill="#FFFFFF" stroke="#FFFFFF" stroke-width="1.6">${body}</g>`;
}

const MAST =
	`<g fill="none" stroke-linecap="round" stroke-linejoin="round">` +
	`<path d="M8.8 6.8a4.5 4.5 0 0 0 0 6.4M15.2 6.8a4.5 4.5 0 0 1 0 6.4M5.9 3.9a8.6 8.6 0 0 0 0 12.2M18.1 3.9a8.6 8.6 0 0 1 0 12.2"/>` +
	`<path d="M12 11.5 9.2 21M12 11.5l2.8 9.5M10 18h4"/></g><circle cx="12" cy="10" r="1.7" stroke="none"/>`;

const COMPASS =
	`<circle cx="12" cy="12" r="9" fill="none"/>` +
	`<path d="M15.5 8.5 13.4 13.4 8.5 15.5l2.1-4.9z" stroke-linejoin="round"/>`;
