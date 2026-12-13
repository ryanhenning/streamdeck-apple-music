import { describe, expect, it, vi } from "vitest";
import { ListCache } from "../src/actions/playlist-dial-helpers";

describe("ListCache", () => {
	it("fetches once and serves later calls from memory", async () => {
		const fetch = vi.fn(async () => ["a", "b"]);
		const cache = new ListCache(fetch);
		expect(await cache.get()).toEqual(["a", "b"]);
		expect(await cache.get()).toEqual(["a", "b"]);
		expect(fetch).toHaveBeenCalledTimes(1);
	});

	it("shares one fetch between concurrent callers", async () => {
		const fetch = vi.fn(async () => ["a"]);
		const cache = new ListCache(fetch);
		await Promise.all([cache.get(), cache.get(), cache.get(true)]);
		expect(fetch).toHaveBeenCalledTimes(1);
	});

	it("fetches again on refresh", async () => {
		let n = 0;
		const cache = new ListCache(async () => [++n]);
		await cache.get();
		expect(await cache.get(true)).toEqual([2]);
		expect(await cache.get()).toEqual([2]);
	});

	it("does not cache a failure", async () => {
		const fetch = vi.fn().mockRejectedValueOnce(new Error("down")).mockResolvedValueOnce(["a"]);
		const cache = new ListCache<string>(fetch);
		await expect(cache.get()).rejects.toThrow("down");
		expect(await cache.get()).toEqual(["a"]);
	});
});
