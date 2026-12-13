import streamDeck from "@elgato/streamdeck";
import { ChildProcessWithoutNullStreams, spawn } from "node:child_process";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { createInterface } from "node:readline";
import { fileURLToPath } from "node:url";
import { playlistItemId, readArtworkIndex } from "./playlist-artwork";

const pluginDir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const bridgeScript = path.join(pluginDir, "scripts", "apple-music-bridge.ps1");

/** Picture shown for stations: the app's station covers come from the network and aren't cached on disk. */
const stationArtFile = path.join(pluginDir, "imgs", "actions", "playlist-dial", "station.png");

/** Size of the cover thumbnails pushed to the touch strip, in pixels. */
const THUMB_SIZE = 144;

/** A playlist from the Apple Music app's sidebar. */
export interface AppPlaylist {
	kind: "playlist";
	name: string;
	/** UI Automation id of the sidebar item; used to open and play it. */
	automationId: string;
	/** Small PNG of the cover as a data URL, when the app has one cached. */
	artwork?: string;
}

/** A station tile from the "Stations for You" shelf on the Apple Music Home page. */
export interface AppStation {
	kind: "station";
	/** The tile's title, e.g. "Ryan's Station"; used to find and press the tile. */
	name: string;
	artwork?: string;
}

/** The current track as Windows media controls report it. */
export interface NowPlaying {
	title: string;
	/** Apple Music reports "Artist — Album" here. */
	artist: string;
	status: string;
}

export type StationKind = "personal" | "discovery";

/** `changed` is true once the now-playing title moved on, which proves the station started. */
export type StationPlayResult = { status: string | null; changed: boolean; title: string | null };

type BridgeResponse = { id: number; ok: boolean; result?: unknown; error?: string };
type SidebarItem = { name: string; aid: string; isFolder: boolean };
type LibraryInfo = { myMusic: string; candidates: string[]; existing: string[] };

/**
 * Talks to the Apple Music for Windows app through a long-running PowerShell process
 * (`scripts/apple-music-bridge.ps1`) that uses Windows UI Automation. No Apple Music API key is needed:
 * playlist names come from the app's sidebar and covers from the artwork cache in the user's library.
 */
export class AppleMusicApp {
	private child: ChildProcessWithoutNullStreams | null = null;
	private ready: Promise<void> | null = null;
	private nextId = 1;
	private pending = new Map<number, { resolve: (v: unknown) => void; reject: (e: Error) => void; timer: NodeJS.Timeout }>();
	private queue: Promise<unknown> = Promise.resolve();
	private libraryPathOverride: string | undefined;

	/** Use this `Apple Music Library.musiclibrary` folder instead of looking for it. */
	setLibraryPath(libraryPath: string | undefined): void {
		this.libraryPathOverride = libraryPath?.trim() || undefined;
	}

	/** Lists the sidebar playlists (folders left out), with their cover art where available. */
	async getPlaylists(): Promise<AppPlaylist[]> {
		const items = (await this.request<SidebarItem[]>("listPlaylists", {}, 30_000)) ?? [];
		const playlists = items.filter((i) => !i.isFolder);
		const withArt = await this.attachArtwork(playlists);
		streamDeck.logger.info(`Apple Music app: ${withArt.length} playlists, ${withArt.filter((p) => p.artwork).length} with artwork`);
		return withArt;
	}

	/**
	 * Lists the stations on the Home page's "Stations for You" shelf (opens Home in the app).
	 * 30 s like listPlaylists: a cold start of the app plus waiting for Home can take more than 20 s.
	 */
	async getStations(): Promise<AppStation[]> {
		const names = (await this.request<string[]>("listStations", {}, 30_000)) ?? [];
		streamDeck.logger.info(`Apple Music app: ${names.length} stations on the Home page`);
		const artwork = this.stationArtwork();
		return names.map((name) => ({ kind: "station", name, artwork }));
	}

	/** Opens the playlist in the app and presses Play (in order) or Shuffle. */
	async play(playlist: AppPlaylist, shuffle: boolean): Promise<string | null> {
		const result = await this.request<{ status: string | null }>("play", { aid: playlist.automationId, shuffle }, 20_000);
		return result?.status ?? null;
	}

	/** What Apple Music is playing, from Windows media controls; null when it has no session. */
	async nowPlaying(): Promise<NowPlaying | null> {
		return (await this.request<NowPlaying | null>("nowPlaying", {}, 5_000)) ?? null;
	}

	/** Presses the Favorite button in the app's now-playing bar. Returns the button's name before and after. */
	async favoriteCurrent(): Promise<{ before: string; after: string }> {
		return this.request("favorite", {}, 5_000);
	}

	/** Starts the personal station ("<Name>'s Station") or Discovery Station from the app's Home page. */
	async playStation(kind: StationKind): Promise<StationPlayResult> {
		return this.request("playStation", { kind }, 20_000);
	}

	/** Presses the Home page station tile with this title. */
	async playStationNamed(title: string): Promise<StationPlayResult> {
		return this.request("playStation", { title }, 20_000);
	}

	dispose(): void {
		this.child?.kill();
		this.child = null;
		this.ready = null;
	}

	private async attachArtwork(items: SidebarItem[]): Promise<AppPlaylist[]> {
		const playlists: AppPlaylist[] = items.map((i) => ({ kind: "playlist", name: i.name, automationId: i.aid }));
		try {
			const library = await this.findLibrary();
			if (!library) {
				streamDeck.logger.warn("Apple Music library folder not found; playlists will show without artwork");
				return playlists;
			}

			const ids = new Map<AppPlaylist, bigint>();
			for (const p of playlists) {
				const id = playlistItemId(p.automationId);
				if (id !== undefined) ids.set(p, id);
			}
			const covers = readArtworkIndex(library, [...ids.values()]);

			const cacheDir = path.join(process.env.LOCALAPPDATA ?? pluginDir, "streamdeck-apple-music", "thumbs");
			const jobs: { src: string; dst: string }[] = [];
			const thumbFor = new Map<AppPlaylist, string>();
			for (const [p, id] of ids) {
				const src = covers.get(id);
				if (!src) continue;
				const dst = path.join(cacheDir, `${path.parse(src).name}-${THUMB_SIZE}.png`);
				thumbFor.set(p, dst);
				if (!existsSync(dst)) jobs.push({ src, dst });
			}
			if (jobs.length > 0) {
				await this.request("thumbnails", { items: jobs, size: THUMB_SIZE }, 60_000);
			}
			for (const [p, file] of thumbFor) {
				if (existsSync(file)) {
					p.artwork = `data:image/png;base64,${readFileSync(file).toString("base64")}`;
				}
			}
		} catch (err) {
			streamDeck.logger.warn(`Could not load playlist artwork: ${(err as Error).message}`);
		}
		return playlists;
	}

	private stationArt: string | undefined;

	private stationArtwork(): string | undefined {
		if (this.stationArt === undefined && existsSync(stationArtFile)) {
			this.stationArt = `data:image/png;base64,${readFileSync(stationArtFile).toString("base64")}`;
		}
		return this.stationArt;
	}

	private async findLibrary(): Promise<string | undefined> {
		if (this.libraryPathOverride) {
			return this.libraryPathOverride;
		}
		const info = await this.request<LibraryInfo>("libraryInfo", {}, 10_000);
		return info?.existing?.[0];
	}

	private request<T>(cmd: string, args: object, timeoutMs: number): Promise<T> {
		// The bridge handles one command at a time; queue so a dial press never interleaves with a refresh.
		const run = async (): Promise<T> => {
			await this.start();
			const id = this.nextId++;
			return new Promise<T>((resolve, reject) => {
				const timer = setTimeout(() => {
					this.pending.delete(id);
					reject(new Error(`Apple Music bridge timed out on ${cmd}`));
					// A stuck UI Automation call would block every later command, so start over.
					this.dispose();
				}, timeoutMs);
				this.pending.set(id, { resolve: resolve as (v: unknown) => void, reject, timer });
				this.child!.stdin.write(JSON.stringify({ id, cmd, args }) + "\n");
			});
		};
		const result = this.queue.then(run, run);
		this.queue = result.catch(() => undefined);
		return result;
	}

	private start(): Promise<void> {
		if (this.ready) return this.ready;
		if (process.platform !== "win32") {
			return Promise.reject(new Error("The Apple Music app bridge only runs on Windows"));
		}

		const child = spawn(
			"powershell.exe",
			["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", bridgeScript],
			{ windowsHide: true }
		);
		this.child = child;

		this.ready = new Promise<void>((resolve, reject) => {
			const startTimer = setTimeout(() => reject(new Error("Apple Music bridge did not start")), 15_000);
			createInterface({ input: child.stdout }).on("line", (line) => {
				let msg: BridgeResponse;
				try {
					msg = JSON.parse(line);
				} catch {
					streamDeck.logger.debug(`bridge: ${line}`);
					return;
				}
				if (msg.id === 0) {
					clearTimeout(startTimer);
					resolve();
					return;
				}
				const waiter = this.pending.get(msg.id);
				if (!waiter) return;
				this.pending.delete(msg.id);
				clearTimeout(waiter.timer);
				if (msg.ok) waiter.resolve(msg.result);
				else waiter.reject(new Error(msg.error ?? "Apple Music bridge error"));
			});
			child.stderr.on("data", (d) => streamDeck.logger.warn(`bridge stderr: ${String(d).trim()}`));
			child.on("exit", (code) => {
				clearTimeout(startTimer);
				reject(new Error(`Apple Music bridge exited (${code})`));
				for (const [, w] of this.pending) {
					clearTimeout(w.timer);
					w.reject(new Error("Apple Music bridge exited"));
				}
				this.pending.clear();
				if (this.child === child) {
					this.child = null;
					this.ready = null;
				}
			});
		});
		return this.ready;
	}
}

export const appleMusicApp = new AppleMusicApp();
