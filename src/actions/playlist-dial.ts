import {
	action,
	DialAction,
	DialDownEvent,
	DialRotateEvent,
	DidReceiveSettingsEvent,
	SingletonAction,
	TouchTapEvent,
	WillAppearEvent,
	WillDisappearEvent,
	streamDeck
} from "@elgato/streamdeck";
import type { JsonObject } from "@elgato/utils";
import { appleMusicApp, AppPlaylist, AppStation } from "../services/apple-music-app";
import { DialSource, itemsFor, ListCache, sourceOf, truncate, wrapIndex } from "./playlist-dial-helpers";

export type PlaylistDialSettings = JsonObject & {
	/** What the dial scrolls through: "playlists" (default), "stations" or "both". */
	source?: DialSource;
	/** Name of the item last shown, so the dial comes back to it. */
	currentName?: string;
	/** Whether that item is a "playlist" or a "station" (both can share a name). */
	currentKind?: string;
};

type DialItem = AppPlaylist | AppStation;

/** Per-dial state, so one dial can browse stations while another browses playlists. */
type DialState = {
	source: DialSource;
	items: DialItem[];
	index: number;
	loading: Promise<void> | null;
	busy: boolean;
	/** The latest press that arrived while a play was still running; it runs as soon as that one finishes. */
	pending: { item: DialItem; shuffle: boolean } | null;
};

const NOUN: Record<DialSource, string> = { playlists: "playlists", stations: "stations", both: "music" };

/**
 * Stream Deck+ dial that browses the Apple Music app's playlists, its Home page stations, or both.
 * - Rotate: scroll (cover art + name on the touch strip)
 * - Push: play the shown playlist in order, or start the shown station
 * - Tap the touch strip: shuffle the shown playlist (stations just start)
 * - Hold the touch strip: reload the list from the app
 */
@action({ UUID: "com.ryan-henning.streamdeck-apple-music.playlist-dial" })
export class PlaylistDialAction extends SingletonAction<PlaylistDialSettings> {
	private dials = new Map<string, DialState>();
	/** Lists shared by every dial and kept across page switches; only a touch-strip hold asks the app again. */
	private playlists = new ListCache<AppPlaylist>(() => appleMusicApp.getPlaylists());
	private stations = new ListCache<AppStation>(() => appleMusicApp.getStations());

	override async onWillAppear(ev: WillAppearEvent<PlaylistDialSettings>): Promise<void> {
		if (!ev.action.isDial()) return;
		await ev.action.setFeedbackLayout("layouts/apple-music-dial.json");
		const state = this.stateFor(ev.action.id, ev.payload.settings);
		if (state.items.length > 0) {
			await this.render(ev.action, state);
			return;
		}
		await this.load(ev.action, state, ev.payload.settings);
	}

	override onWillDisappear(ev: WillDisappearEvent<PlaylistDialSettings>): void {
		const state = this.dials.get(ev.action.id);
		if (state && !state.busy && !state.loading) this.dials.delete(ev.action.id);
	}

	override async onDidReceiveSettings(ev: DidReceiveSettingsEvent<PlaylistDialSettings>): Promise<void> {
		if (!ev.action.isDial()) return;
		const state = this.stateFor(ev.action.id, ev.payload.settings);
		const source = sourceOf(ev.payload.settings.source);
		if (source === state.source) return;
		state.source = source;
		// A load for the old source bails out when it sees the change; let it finish so this one isn't merged into it.
		if (state.loading) await state.loading;
		state.items = [];
		state.index = 0;
		await this.load(ev.action, state, ev.payload.settings);
	}

	override async onDialRotate(ev: DialRotateEvent<PlaylistDialSettings>): Promise<void> {
		const state = this.stateFor(ev.action.id, ev.payload.settings);
		if (state.items.length === 0) {
			await this.load(ev.action, state);
			return;
		}
		state.index = wrapIndex(state.index + ev.payload.ticks, state.items.length);
		await this.render(ev.action, state);
		const current = state.items[state.index];
		await ev.action.setSettings({ ...ev.payload.settings, currentName: current.name, currentKind: current.kind });
	}

	override async onDialDown(ev: DialDownEvent<PlaylistDialSettings>): Promise<void> {
		await this.playCurrent(ev.action, this.stateFor(ev.action.id, ev.payload.settings), false);
	}

	override async onTouchTap(ev: TouchTapEvent<PlaylistDialSettings>): Promise<void> {
		const state = this.stateFor(ev.action.id, ev.payload.settings);
		if (ev.payload.hold) {
			const current = state.items[state.index];
			await this.load(ev.action, state, current ? { currentName: current.name, currentKind: current.kind } : undefined, true);
			return;
		}
		await this.playCurrent(ev.action, state, true);
	}

	private stateFor(id: string, settings: PlaylistDialSettings): DialState {
		let state = this.dials.get(id);
		if (!state) {
			state = { source: sourceOf(settings.source), items: [], index: 0, loading: null, busy: false, pending: null };
			this.dials.set(id, state);
		}
		return state;
	}

	private async playCurrent(dial: DialAction<PlaylistDialSettings>, state: DialState, shuffle: boolean): Promise<void> {
		if (state.items.length === 0) {
			await this.load(dial, state);
			return;
		}
		await this.playItem(dial, state, state.items[state.index], shuffle);
	}

	private async playItem(dial: DialAction<PlaylistDialSettings>, state: DialState, selected: DialItem | undefined, shuffle: boolean): Promise<void> {
		if (!selected) return;
		const shuffled = shuffle && selected.kind === "playlist";
		if (state.busy) {
			// Don't drop the press: remember it (latest wins) and run it when the current play finishes.
			state.pending = { item: selected, shuffle };
			await dial.setFeedback({ subtitle: shuffled ? "Shuffling next…" : "Playing next…" });
			return;
		}
		state.busy = true;
		try {
			await dial.setFeedback({ subtitle: shuffled ? "Shuffling…" : "Starting…" });
			if (selected.kind === "station") {
				const result = await appleMusicApp.playStationNamed(selected.name);
				streamDeck.logger.info(`Started station "${selected.name}": "${result.title}" status=${result.status} changed=${result.changed}`);
				await dial.setFeedback({ subtitle: result.status === "Playing" && result.changed ? "Playing" : "Check Apple Music" });
			} else {
				const status = await appleMusicApp.play(selected, shuffled);
				streamDeck.logger.info(`Played "${selected.name}" (shuffle=${shuffled}), status=${status}`);
				await dial.setFeedback({ subtitle: status === "Playing" ? (shuffled ? "Shuffling" : "Playing") : "Check Apple Music" });
			}
		} catch (err) {
			streamDeck.logger.error(`Could not play "${selected.name}": ${(err as Error).message}`);
			await dial.showAlert();
			await dial.setFeedback({ subtitle: "Couldn't play" });
		} finally {
			state.busy = false;
		}
		const next = state.pending;
		state.pending = null;
		if (next) await this.playItem(dial, state, next.item, next.shuffle);
	}

	private load(
		dial: DialAction<PlaylistDialSettings>,
		state: DialState,
		keep?: Pick<PlaylistDialSettings, "currentName" | "currentKind">,
		refresh = false
	): Promise<void> {
		state.loading ??= (async () => {
			const source = state.source;
			const noun = NOUN[source];
			await dial.setFeedback({ title: "Apple Music", subtitle: `Loading ${noun}…`, counter: "", art: "" });
			try {
				// Stations first: listing them opens the Home page, and listing playlists doesn't navigate.
				const stations = source === "playlists" ? [] : await this.getStations(source, refresh);
				const playlists = source === "stations" ? [] : await this.playlists.get(refresh);
				// The setting may have changed while this was loading; that change starts its own load.
				if (state.source !== source) return;
				state.items = itemsFor<DialItem, DialItem>(source, stations, playlists);
				const at = keep?.currentName
					? state.items.findIndex((i) => i.name === keep.currentName && (!keep.currentKind || i.kind === keep.currentKind))
					: -1;
				state.index = at >= 0 ? at : wrapIndex(state.index, state.items.length);
				if (state.items.length === 0) {
					await dial.setFeedback({ title: `No ${noun}`, subtitle: "Hold strip to retry", counter: "" });
					return;
				}
				await this.render(dial, state);
			} catch (err) {
				streamDeck.logger.error(`Could not load ${noun}: ${(err as Error).message}`);
				await dial.setFeedback({ title: "Apple Music", subtitle: "Not reachable", counter: "Hold to retry" });
			}
		})().finally(() => {
			state.loading = null;
		});
		return state.loading;
	}

	/** With both, a station failure (no Home shelf, timeout) still leaves the playlists to browse. */
	private async getStations(source: DialSource, refresh: boolean): Promise<AppStation[]> {
		try {
			return await this.stations.get(refresh);
		} catch (err) {
			if (source !== "both") throw err;
			streamDeck.logger.warn(`Could not load stations, showing playlists only: ${(err as Error).message}`);
			return [];
		}
	}

	private async render(dial: DialAction<PlaylistDialSettings>, state: DialState): Promise<void> {
		const current = state.items[state.index];
		if (!current) return;
		await dial.setFeedback({
			art: current.artwork ?? "",
			title: truncate(current.name, 14),
			subtitle: current.kind === "station" ? "Station · Push: play" : "Push: play · Tap: shuffle",
			counter: `${state.index + 1} / ${state.items.length}`
		});
	}
}
