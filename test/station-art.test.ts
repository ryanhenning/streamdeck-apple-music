import { describe, expect, it } from "vitest";
import { hslHex, initialsOf, markFor, stationArt } from "../src/services/station-art";

describe("station art", () => {
	it("takes initials from the artist of a similar-artists station", () => {
		expect(initialsOf("Brian Eno & Similar Artists Station")).toBe("BE");
		expect(initialsOf("My Chemical Romance & Similar Artists Station")).toBe("MC");
		expect(initialsOf("blink-182 & Similar Artists Station")).toBe("B");
		expect(initialsOf("Rockin' Holiday Station")).toBe("RH");
	});

	it("uses glyphs for the personal and Discovery stations", () => {
		expect(markFor("Ryan Henning’s Station")).not.toContain("<text");
		expect(markFor("Discovery Station")).not.toContain("<text");
	});

	it("escapes text and is stable per name, different across names", () => {
		expect(markFor("<A> & Similar Artists Station")).not.toMatch(/>[<]A/);
		expect(stationArt("Brian Eno & Similar Artists Station")).toBe(stationArt("Brian Eno & Similar Artists Station"));
		expect(stationArt("Brian Eno & Similar Artists Station")).not.toBe(stationArt("David Bowie & Similar Artists Station"));
		expect(stationArt("x")).toMatch(/^data:image\/svg\+xml;base64,/);
	});

	it("writes colours as hex, which Stream Deck's SVG renderer draws", () => {
		expect(hslHex(0, 1, 0.5)).toBe("#ff0000");
		expect(hslHex(120, 1, 0.25)).toBe("#008000");
		expect(hslHex(240, 0.5, 0.5)).toBe("#4040bf");
		const svg = Buffer.from(stationArt("Brian Eno & Similar Artists Station").split(",")[1], "base64").toString();
		expect(svg).not.toContain("hsl(");
	});

	it("gives the dial's personal station the same cover as the Play Station key's", () => {
		expect(stationArt("Ryan Henning\u2019s Station")).toBe(stationArt("My Station"));
		expect(stationArt("Ryan Henning's Station")).toBe(stationArt("My Station"));
		expect(stationArt("Discovery Station")).not.toBe(stationArt("My Station"));
	});
});
