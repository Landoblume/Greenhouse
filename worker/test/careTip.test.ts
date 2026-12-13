import { describe, expect, it } from "vitest";
import { careTipPrompt, parseCareTip } from "../src/careTip";

describe("parseCareTip", () => {
  it("accepts a full request", () => {
    expect(parseCareTip({ species: " Monstera deliciosa ", medium: "leca", season: "winter", intervalDays: 7 })).toEqual({
      model: "haiku",
      species: "Monstera deliciosa",
      medium: "leca",
      season: "winter",
      intervalDays: 7,
    });
  });

  it("defaults medium to soil and leaves interval out", () => {
    expect(parseCareTip({ species: "Pothos", season: "summer" })).toEqual({ model: "haiku", species: "Pothos", medium: "soil", season: "summer", intervalDays: undefined });
  });

  it.each([
    [null, "JSON object"],
    [{ season: "winter" }, "species"],
    [{ species: "x".repeat(81), season: "winter" }, "species"],
    [{ species: "Pothos", season: "monsoon" }, "season"],
    [{ species: "Pothos", season: "winter", medium: "dirt" }, "medium"],
    [{ species: "Pothos", season: "winter", intervalDays: 0 }, "intervalDays"],
    [{ species: "Pothos", season: "winter", intervalDays: 2.5 }, "intervalDays"],
    [{ species: "Pothos", season: "winter", model: "opus" }, "model"],
  ])("refuses %j", (body, field) => {
    const result = parseCareTip(body);
    expect("error" in result && result.error).toContain(field);
  });
});

describe("careTipPrompt", () => {
  it("includes the interval only when given", () => {
    expect(careTipPrompt({ model: "haiku", species: "Pothos", medium: "soil", season: "winter", intervalDays: 7 })).toContain("every 7 days");
    expect(careTipPrompt({ model: "haiku", species: "Pothos", medium: "soil", season: "winter" })).not.toContain("interval");
  });
});
