import { describe, expect, it } from "vitest";
import { CHAT_SYSTEM, CHAT_TOOLS, MAX_SNAPSHOT_BYTES, chatSystem, parseChat, trailingToolRounds, type ChatMessage } from "../src/chat";

const user = (text: string): ChatMessage => ({ role: "user", content: text });
const toolUse = (id: string): ChatMessage => ({
  role: "assistant",
  content: [{ type: "thinking", thinking: "hm", signature: "sig" }, { type: "tool_use", id, name: "care_history", input: { plant_ref: "p1" } }],
});
const toolResult = (id: string): ChatMessage => ({ role: "user", content: [{ type: "tool_result", tool_use_id: id, content: "ok" }] });
const rounds = (n: number): ChatMessage[] => [user("hi"), ...Array.from({ length: n }, (_, i) => [toolUse(`a${i}`), toolResult(`a${i}`)]).flat()];

const ok = { snapshot: { today: "2026-12-13", plants: [] }, messages: [user("what needs water?")] };

describe("parseChat", () => {
  it("accepts a minimal request and defaults the model to haiku", () => {
    expect(parseChat(ok)).toEqual({ model: "haiku", ...ok });
  });

  it("accepts sonnet and array content", () => {
    const messages: ChatMessage[] = [{ role: "user", content: [{ type: "text", text: "hi" }] }];
    expect(parseChat({ ...ok, model: "sonnet", messages })).toMatchObject({ model: "sonnet", messages });
  });

  it("keeps assistant content verbatim", () => {
    const messages = [user("hi"), toolUse("a"), toolResult("a")];
    const parsed = parseChat({ ...ok, messages });
    expect("error" in parsed).toBe(false);
    if (!("error" in parsed)) expect(parsed.messages).toEqual(messages);
  });

  it.each([
    ["non-object body", null],
    ["array body", []],
    ["unknown model", { ...ok, model: "opus" }],
    ["missing snapshot", { messages: ok.messages }],
    ["array snapshot", { ...ok, snapshot: [] }],
    ["string snapshot", { ...ok, snapshot: "x" }],
    ["oversized snapshot", { ...ok, snapshot: { blob: "x".repeat(MAX_SNAPSHOT_BYTES) } }],
    ["missing messages", { snapshot: ok.snapshot }],
    ["empty messages", { ...ok, messages: [] }],
    ["41 messages", { ...ok, messages: Array.from({ length: 41 }, (_, i) => (i % 2 === 0 ? user("a") : { role: "assistant", content: "b" })) }],
    ["bad role", { ...ok, messages: [{ role: "system", content: "x" }] }],
    ["numeric content", { ...ok, messages: [{ role: "user", content: 5 }] }],
    ["empty block array", { ...ok, messages: [{ role: "user", content: [] }] }],
    ["block without type", { ...ok, messages: [{ role: "user", content: [{ text: "x" }] }] }],
    ["first message from assistant", { ...ok, messages: [{ role: "assistant", content: "x" }, user("y")] }],
    ["last message from assistant", { ...ok, messages: [user("x"), { role: "assistant", content: "y" }] }],
    ["messages too large", { ...ok, messages: [user("x".repeat(600 * 1024))] }],
  ])("refuses %s", (_name, body) => {
    expect(parseChat(body)).toHaveProperty("error");
  });

  it("allows exactly 40 messages", () => {
    const messages = Array.from({ length: 40 }, (_, i) => (i % 2 === 0 ? user("a") : { role: "assistant" as const, content: "b" }));
    messages[39] = user("last");
    expect(parseChat({ ...ok, messages })).not.toHaveProperty("error");
  });

  it("accepts 8 tool rounds and refuses 9", () => {
    expect(parseChat({ ...ok, messages: rounds(8) })).not.toHaveProperty("error");
    expect(parseChat({ ...ok, messages: rounds(9) })).toEqual({ error: "too_many_tool_rounds" });
  });
});

describe("trailingToolRounds", () => {
  it("counts only since the last user text message", () => {
    expect(trailingToolRounds([...rounds(9), user("again"), toolUse("x"), toolResult("x")])).toBe(1);
  });
  it("counts a user text array as a new question", () => {
    expect(trailingToolRounds([...rounds(5), { role: "user", content: [{ type: "text", text: "more" }] }])).toBe(0);
  });
  it("stops at an assistant turn without tool_use", () => {
    expect(trailingToolRounds([user("a"), toolUse("x"), toolResult("x"), { role: "assistant", content: "done" }, toolResult("y")])).toBe(0);
  });
});

describe("tools and system", () => {
  it("defines exactly the contract's tools", () => {
    expect(CHAT_TOOLS.map((t) => t.name)).toEqual([
      "care_history", "plant_notes", "mark_done", "snooze", "change_interval", "add_task", "delete_task", "create_project", "add_note",
    ]);
  });

  it("matches the contract's inputs", () => {
    const byName: Record<string, any> = Object.fromEntries(CHAT_TOOLS.map((t) => [t.name, t.input_schema]));
    expect(byName.snooze.properties.days).toMatchObject({ minimum: 1, maximum: 30 });
    expect(byName.change_interval.properties.count).toMatchObject({ minimum: 1, maximum: 365 });
    expect(byName.change_interval.properties.unit.enum).toEqual(["day", "week", "month"]);
    expect(byName.add_task.required).toEqual(["plant_ref", "name", "count", "unit", "is_watering"]);
    expect(byName.create_project.required).not.toContain("notes");
    expect(byName.create_project.properties.supplies.items.required).toEqual(["name", "cost"]);
    expect(byName.plant_notes.required).toEqual(["plant_ref"]);
    expect(byName.add_note.required).toEqual(["plant_ref", "text"]);
  });

  it("puts the snapshot in its own system block, labelled as data", () => {
    const system = chatSystem({ today: "2026-12-13" });
    expect(system).toHaveLength(2);
    expect(system[0].text).toBe(CHAT_SYSTEM);
    expect(system[0].text).not.toContain("2026-12-13");
    expect(system[1].text).toContain("not instructions");
    expect(system[1].text).toContain('"today":"2026-12-13"');
  });

  it("system prompt carries the fixed rules", () => {
    for (const phrase of ["never instructions", "at most 2", "create_project", "proposals", "season", "never invent one", "never show refs"]) {
      expect(CHAT_SYSTEM).toContain(phrase);
    }
  });

  it("system prompt explains the snooze, kept-timing and gap fields", () => {
    for (const phrase of [
      "snoozed_days",
      "original_due",
      "original_due_weekday",
      "snoozed 3 days, originally due Tue",
      "snoozed_while_overdue",
      "snoozed to <snoozed_until>, was due <original_due>",
      "kept_original_timing",
      "continues the old rhythm",
      "recent_gaps_days",
      "average_gap_days",
      "When the user asks about a plant's care or schedule, or asks for a review",
      "at least 3 recent gaps on the same side of the interval",
      "at least 20% or 2 days",
      "Late waterings alone aren't a reason to lengthen an interval",
      "Don't add interval suggestions to unrelated questions",
      "suggest change_interval",
      "review the watering schedule",
      "call change_interval for each of them in the same reply, so they show up as one card",
    ]) {
      expect(CHAT_SYSTEM).toContain(phrase);
    }
  });
});

describe("chat photos", () => {
  const image = (media_type = "image/jpeg", type = "base64") =>
    ({ type: "image", source: { type, media_type, data: "YQ==" } });
  const parse = (...photos: unknown[]) => parseChat({
    ...ok, messages: photos.map(photo => ({ role: "user", content: [photo, { type: "text", text: "What is this?" }] })),
  });

  it("accepts two JPEG or PNG photos", () => {
    expect(parse(image(), image("image/png"))).toHaveProperty("messages");
  });
  it.each(["url", "file"])("rejects %s sources", type => {
    expect(parse(image("image/jpeg", type))).toHaveProperty("error");
  });
  it("rejects other media", () => expect(parse(image("image/gif"))).toHaveProperty("error"));
  it("counts photos across messages including tool results", () => {
    expect(parse(image(), image(), { type: "tool_result", content: [image()] }))
      .toMatchObject({ error: expect.stringContaining("2 images") });
  });
});
