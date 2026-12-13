import { describe, expect, it } from "vitest";
import { modelParams, parseModelChoice } from "../src/models";

describe("parseModelChoice", () => {
  it("defaults to haiku", () => expect(parseModelChoice(undefined)).toBe("haiku"));
  it("accepts the two choices", () => {
    expect(parseModelChoice("haiku")).toBe("haiku");
    expect(parseModelChoice("sonnet")).toBe("sonnet");
  });
  it.each([["opus"], [""], [null], [5], ["claude-opus-5-5"], ["toString"], ["__proto__"]])("refuses %j", (value) => {
    expect(parseModelChoice(value)).toHaveProperty("error");
  });
});

describe("modelParams", () => {
  it("maps haiku with no betas or fallbacks", () => {
    const params = modelParams("haiku");
    expect(params).toEqual({ model: "claude-haiku-5-5" });
    expect(params).not.toHaveProperty("betas");
    expect(params).not.toHaveProperty("fallbacks");
  });
  it("maps sonnet with server-side fallback", () => {
    expect(modelParams("sonnet")).toEqual({
      model: "claude-sonnet-5-5",
      betas: ["server-side-fallback-2026-07-01"],
      fallbacks: "default",
    });
  });
});
