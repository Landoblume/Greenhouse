import { expect, it } from "vitest";
import { parseIdentify, parseSpecies } from "../src/identify";

const image = { media_type: "image/jpeg", data: "YWJj" };
const candidate = { latin: "Aloe vera", common: "Aloe", confidence: "high" };

it("accepts a photo and defaults to haiku", () => {
  expect(parseIdentify({ image })).toEqual({ model: "haiku", source: { ...image, type: "base64" } });
});

it("rejects missing, remote, unsupported, malformed and oversized photos", () => {
  for (const body of [{}, { image: { type: "url", url: "https://example.org" } },
    { image: { ...image, media_type: "image/gif" } }, { image: { ...image, data: "!!!!" } },
    { image: { ...image, data: "a".repeat(400004) } }, { image, model: "other" }]) {
    expect(parseIdentify(body)).toHaveProperty("error");
  }
});

it("keeps the first three reports and allows no match", () => {
  expect(parseSpecies({ candidates: Array(4).fill(candidate) }).candidates).toEqual(Array(3).fill(candidate));
  const empty = { candidates: [], note: "Try a closer photo." };
  expect(parseSpecies(empty)).toEqual(empty);
});

it("rejects malformed reports", () => {
  for (const input of [null, {}, { candidates: [{}] }, { candidates: [{ ...candidate, confidence: "sure" }] }]) {
    expect(() => parseSpecies(input)).toThrow();
  }
});
