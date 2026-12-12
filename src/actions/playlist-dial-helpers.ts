/** Wraps an index into [0, length), so scrolling past either end loops around. */
export function wrapIndex(index: number, length: number): number {
	if (length <= 0) return 0;
	return ((index % length) + length) % length;
}

/** Shortens text to at most `max` characters, ending in an ellipsis when cut. */
export function truncate(text: string, max: number): string {
	return text.length > max ? text.slice(0, max - 1) + "…" : text;
}

/** What the playlist dial scrolls through. */
export type DialSource = "playlists" | "stations" | "both";

/** Reads the dial's source setting; anything unknown (or missing, as on dials set up before it existed) means playlists. */
export function sourceOf(value: unknown): DialSource {
	return value === "stations" || value === "both" ? value : "playlists";
}

/** The dial's list for a source: with both, stations come first since there are only a few of them. */
export function itemsFor<S, P>(source: DialSource, stations: S[], playlists: P[]): (S | P)[] {
	if (source === "stations") return [...stations];
	if (source === "playlists") return [...playlists];
	return [...stations, ...playlists];
}
