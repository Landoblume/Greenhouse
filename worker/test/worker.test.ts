import { beforeEach, describe, expect, it, vi } from "vitest";

// The SDK is mocked: nothing here can reach Anthropic.
const create = vi.fn();
vi.mock("@anthropic-ai/sdk", () => {
  class APIError extends Error {
    constructor(public status: number | undefined, message: string) {
      super(message);
    }
  }
  class Anthropic {
    static APIError = APIError;
    beta = { messages: { create } };
  }
  return { default: Anthropic };
});

import Anthropic from "@anthropic-ai/sdk";
import worker from "../src/index";

// The mocked class takes (status, message); the real one takes more, so go through any.
const apiError = (status: number | undefined, message: string) => new (Anthropic.APIError as any)(status, message) as Error;

const limit = vi.fn();
const env = { ANTHROPIC_API_KEY: "test-key", APP_TOKEN: "test-token", DEVICE_LIMITER: { limit } } as never;

const call = (path: string, body: unknown, headers: Record<string, string> = { "x-greenhouse-token": "test-token", "x-device-id": "dev-1" }, method = "POST") =>
  worker.fetch(
    new Request(`https://example.test${path}`, {
      method,
      headers: { "content-type": "application/json", ...headers },
      body: method === "POST" ? (typeof body === "string" ? body : JSON.stringify(body)) : undefined,
    }),
    env,
  );

const chatBody = { snapshot: { today: "2026-12-13", plants: [] }, messages: [{ role: "user", content: "hi" }] };
const reply = { content: [{ type: "text", text: "Hello" }], stop_reason: "end_turn", model: "claude-haiku-5-5" };

beforeEach(() => {
  create.mockReset();
  limit.mockReset().mockResolvedValue({ success: true });
  vi.spyOn(console, "error").mockImplementation(() => {});
});

describe("routing and auth", () => {
  it("404s other paths and methods, before auth", async () => {
    expect((await call("/nope", {})).status).toBe(404);
    expect((await call("/chat", {}, {}, "GET")).status).toBe(404);
    expect(create).not.toHaveBeenCalled();
  });

  it("401s a bad or missing token without calling Anthropic", async () => {
    expect((await call("/chat", chatBody, { "x-greenhouse-token": "wrong" })).status).toBe(401);
    expect((await call("/chat", chatBody, {})).status).toBe(401);
    expect(create).not.toHaveBeenCalled();
  });

  it("429s when the device limiter says so", async () => {
    limit.mockResolvedValue({ success: false });
    const res = await call("/chat", chatBody);
    expect(res.status).toBe(429);
    expect(await res.json()).toMatchObject({ code: "rate_limited" });
    expect(create).not.toHaveBeenCalled();
  });
});

describe("/chat validation never calls Anthropic", () => {
  it.each([
    ["bad JSON", "{nope"],
    ["unknown model", { ...chatBody, model: "opus" }],
    ["oversized snapshot", { ...chatBody, snapshot: { blob: "x".repeat(25 * 1024) } }],
    ["no messages", { ...chatBody, messages: [] }],
    ["41 messages", { ...chatBody, messages: Array.from({ length: 41 }, (_, i) => ({ role: i % 2 ? "assistant" : "user", content: "x" })) }],
    ["9 tool rounds", {
      ...chatBody,
      messages: [
        { role: "user", content: "hi" },
        ...Array.from({ length: 9 }, (_, i) => [
          { role: "assistant", content: [{ type: "tool_use", id: `t${i}`, name: "care_history", input: { plant_ref: "p1" } }] },
          { role: "user", content: [{ type: "tool_result", tool_use_id: `t${i}`, content: "ok" }] },
        ]).flat(),
      ],
    }],
  ])("%s -> 400", async (_name, body) => {
    const res = await call("/chat", body);
    expect(res.status).toBe(400);
    expect(await res.json()).toHaveProperty("error");
    expect(create).not.toHaveBeenCalled();
  });

  it("names the tool-round reason", async () => {
    const messages = [
      { role: "user", content: "hi" },
      ...Array.from({ length: 9 }, (_, i) => [
        { role: "assistant", content: [{ type: "tool_use", id: `t${i}`, name: "care_history", input: {} }] },
        { role: "user", content: [{ type: "tool_result", tool_use_id: `t${i}`, content: "ok" }] },
      ]).flat(),
    ];
    expect(await (await call("/chat", { ...chatBody, messages })).json()).toEqual({ error: "too_many_tool_rounds" });
  });
});

describe("/chat model mapping", () => {
  it("defaults to haiku with no fallbacks, dropping stale thinking blocks", async () => {
    create.mockResolvedValue(reply);
    expect((await call("/chat", chatBody)).status).toBe(200);
    const params = create.mock.calls[0][0];
    expect(params.model).toBe("claude-haiku-5-5");
    expect(params.betas).toEqual(["thinking-binding-controls-2026-08-01"]);
    expect(params).not.toHaveProperty("fallbacks");
    expect(params.output_config).toEqual({ effort: "low" });
    expect(params.thinking).toEqual({ type: "adaptive", block_binding: { prefix_mismatch_behavior: "drop_block" } });
    expect(params).not.toHaveProperty("temperature");
  });

  it("sends sonnet with server-side fallback", async () => {
    create.mockResolvedValue({ ...reply, model: "claude-sonnet-5-5" });
    await call("/chat", { ...chatBody, model: "sonnet" });
    const params = create.mock.calls[0][0];
    expect(params.model).toBe("claude-sonnet-5-5");
    expect(params.betas).toEqual(["server-side-fallback-2026-07-01", "thinking-binding-controls-2026-08-01"]);
    expect(params.fallbacks).toBe("default");
    expect(params.output_config).toEqual({ effort: "low" });
  });

  it("sends tools, the fixed system block and the snapshot block, and messages verbatim", async () => {
    create.mockResolvedValue(reply);
    const messages = [
      { role: "user", content: "hi" },
      { role: "assistant", content: [{ type: "thinking", thinking: "x", signature: "s" }, { type: "tool_use", id: "t1", name: "care_history", input: { plant_ref: "p1" } }] },
      { role: "user", content: [{ type: "tool_result", tool_use_id: "t1", content: "ok" }] },
    ];
    await call("/chat", { ...chatBody, messages });
    const params = create.mock.calls[0][0];
    expect(params.messages).toEqual(messages);
    expect(params.tools).toHaveLength(9);
    expect(params.system).toHaveLength(2);
    expect(params.system[1].text).toContain("2026-12-13");
    expect(params.system[0].text).not.toContain("2026-12-13");
  });
});

describe("/chat responses", () => {
  it("returns content, stop_reason and model untouched", async () => {
    const content = [
      { type: "text", text: "Checking." },
      { type: "tool_use", id: "t1", name: "mark_done", input: { task_refs: ["t1"] } },
    ];
    create.mockResolvedValue({ content, stop_reason: "tool_use", model: "claude-haiku-5-5", usage: { input_tokens: 1 } });
    const res = await call("/chat", chatBody);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ content, stop_reason: "tool_use", model: "claude-haiku-5-5" });
  });

  it("422s a refusal", async () => {
    create.mockResolvedValue({ content: [], stop_reason: "refusal", model: "claude-haiku-5-5" });
    const res = await call("/chat", chatBody);
    expect(res.status).toBe(422);
    expect(await res.json()).toMatchObject({ code: "refused" });
  });

  it("429s when Anthropic rate limits", async () => {
    create.mockRejectedValue(apiError(429, "rate"));
    const res = await call("/chat", chatBody);
    expect(res.status).toBe(429);
    expect(await res.json()).toMatchObject({ code: "rate_limited" });
  });

  it("503s a non-API error instead of throwing", async () => {
    create.mockRejectedValue(new TypeError("unexpected"));
    const res = await call("/chat", chatBody);
    expect(res.status).toBe(503);
    expect(await res.json()).toMatchObject({ code: "ai_unavailable" });
    create.mockRejectedValue(new TypeError("unexpected"));
    expect((await call("/care-tip", { species: "Pothos", season: "winter" })).status).toBe(503);
  });

  it.each([[400], [402], [500], [529], [undefined]])("503s Anthropic status %s", async (status) => {
    create.mockRejectedValue(apiError(status as number, "boom"));
    const res = await call("/chat", chatBody);
    expect(res.status).toBe(503);
    expect(await res.json()).toMatchObject({ code: "ai_unavailable" });
  });
});

describe("/care-tip model choice", () => {
  const tip = { species: "Pothos", season: "winter" };
  const tipReply = { content: [{ type: "text", text: " Water less. " }], stop_reason: "end_turn", model: "claude-haiku-5-5" };

  it("defaults to haiku without fallbacks", async () => {
    create.mockResolvedValue(tipReply);
    const res = await call("/care-tip", tip);
    expect(await res.json()).toEqual({ tip: "Water less." });
    const params = create.mock.calls[0][0];
    expect(params.model).toBe("claude-haiku-5-5");
    expect(params).not.toHaveProperty("betas");
    expect(params).not.toHaveProperty("fallbacks");
  });

  it("uses sonnet with fallbacks when asked", async () => {
    create.mockResolvedValue(tipReply);
    await call("/care-tip", { ...tip, model: "sonnet" });
    const params = create.mock.calls[0][0];
    expect(params.model).toBe("claude-sonnet-5-5");
    expect(params.betas).toEqual(["server-side-fallback-2026-07-01"]);
    expect(params.fallbacks).toBe("default");
  });

  it("400s an unknown model without calling Anthropic", async () => {
    expect((await call("/care-tip", { ...tip, model: "opus" })).status).toBe(400);
    expect(create).not.toHaveBeenCalled();
  });

  it("maps errors like /chat", async () => {
    create.mockRejectedValueOnce(apiError(429, "rate"));
    expect((await call("/care-tip", tip)).status).toBe(429);
    create.mockRejectedValueOnce(apiError(500, "down"));
    expect((await call("/care-tip", tip)).status).toBe(503);
  });
});
