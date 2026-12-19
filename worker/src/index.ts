import { IDENTIFY_SYSTEM, parseIdentify, parseSpecies, speciesTool } from "./identify";
import Anthropic from "@anthropic-ai/sdk";
import { CARE_TIP_SYSTEM, careTipPrompt, parseCareTip } from "./careTip";
import { CHAT_TOOLS, chatSystem, parseChat } from "./chat";
import { modelParams } from "./models";

// Set with `npx wrangler secret put`; not in wrangler.jsonc, so not in the generated Env.
type Secrets = { ANTHROPIC_API_KEY: string; APP_TOKEN: string };
type WorkerEnv = Env & Secrets;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

/**
 * The workspace spend cap, Anthropic rate limits and outages all land here.
 * Anthropic's own 429 reads as "slow down"; everything else as "tapped out".
 */
function apiErrorResponse(error: unknown): Response {
  if (error instanceof Anthropic.APIError) {
    console.error(`Anthropic ${error.status}:`, error.message);
    if (error.status === 429) return json({ error: "Slow down a sec.", code: "rate_limited" }, 429);
  } else {
    // Anything else (a bug, a bad response shape) still gets the app's friendly line, not a bare 500.
    console.error("Unexpected error:", error);
  }
  return json({ error: "AI is tapped out right now. Try again later.", code: "ai_unavailable" }, 503);
}

async function readBody(request: Request): Promise<{ body: unknown } | { response: Response }> {
  try {
    return { body: await request.json() };
  } catch {
    return { response: json({ error: "Body must be JSON." }, 400) };
  }
}

async function careTip(body: unknown, env: WorkerEnv): Promise<Response> {
  const parsed = parseCareTip(body);
  if ("error" in parsed) return json(parsed, 400);

  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  try {
    const response = await client.beta.messages.create({
      ...modelParams(parsed.model),
      max_tokens: 2048, // a two-sentence tip; this also caps the cost of any one call
      output_config: { effort: "low" },
      system: CARE_TIP_SYSTEM,
      messages: [{ role: "user", content: careTipPrompt(parsed) }],
    });

    if (response.stop_reason === "refusal") return json({ error: "No tip for that one.", code: "refused" }, 422);
    const tip = response.content
      .map((block) => (block.type === "text" ? block.text : ""))
      .join("")
      .trim();
    return json({ tip });
  } catch (error) {
    return apiErrorResponse(error);
  }
}

async function chat(body: unknown, env: WorkerEnv): Promise<Response> {
  const parsed = parseChat(body);
  if ("error" in parsed) return json(parsed, 400);

  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  try {
    const params = modelParams(parsed.model);
    const response = await client.beta.messages.create({
      ...params,
      // The snapshot sits in `system` and changes after every applied change, so
      // earlier thinking blocks no longer match their conversation. Drop those
      // blocks instead of failing the whole request with a 400.
      betas: [...(params.betas ?? []), "thinking-binding-controls-2026-08-01"],
      thinking: { type: "adaptive", block_binding: { prefix_mismatch_behavior: "drop_block" } },
      max_tokens: 4096, // also caps the cost of any one call
      output_config: { effort: "low" },
      system: chatSystem(parsed.snapshot),
      tools: [...CHAT_TOOLS],
      messages: parsed.messages as Anthropic.Beta.Messages.BetaMessageParam[],
    });

    if (response.stop_reason === "refusal") return json({ error: "I can't help with that one.", code: "refused" }, 422);
    // Content goes back untouched: the app appends it to the history as-is.
    return json({ content: response.content, stop_reason: response.stop_reason, model: response.model });
  } catch (error) {
    return apiErrorResponse(error);
  }
}

async function identify(body: unknown, env: WorkerEnv): Promise<Response> {
  const parsed = parseIdentify(body);
  if ("error" in parsed) return json(parsed, 400);

  const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
  try {
    const response = await client.beta.messages.create({
      ...modelParams(parsed.model),
      max_tokens: 1024,
      system: IDENTIFY_SYSTEM,
      tools: [speciesTool],
      tool_choice: { type: "tool", name: speciesTool.name },
      messages: [{ role: "user", content: [{ type: "image", source: parsed.source }] }],
    });
    if (response.stop_reason === "refusal") return json({ error: "Can't identify that photo.", code: "refused" }, 422);
    const report = response.content.find(block => block.type === "tool_use" && block.name === speciesTool.name);
    if (report?.type !== "tool_use") throw new Error("Missing species report");
    return json(parseSpecies(report.input));
  } catch (error) {
    return apiErrorResponse(error);
  }
}

const routes: Record<string, (body: unknown, env: WorkerEnv) => Promise<Response>> = {
  "/care-tip": careTip,
  "/chat": chat,
  "/identify": identify,
};

export default {
  async fetch(request: Request, env: WorkerEnv): Promise<Response> {
    const url = new URL(request.url);
    const handler = request.method === "POST" ? routes[url.pathname] : undefined;
    if (!handler) return json({ error: "Not found." }, 404);

    // Only the app knows this token. Without the check, anyone who found the
    // URL could spend the $5.
    if (!env.APP_TOKEN || request.headers.get("x-greenhouse-token") !== env.APP_TOKEN) {
      return json({ error: "Unauthorized." }, 401);
    }

    const device = request.headers.get("x-device-id") ?? "unknown";
    const { success } = await env.DEVICE_LIMITER.limit({ key: device });
    if (!success) return json({ error: "Slow down a sec.", code: "rate_limited" }, 429);

    const read = await readBody(request);
    if ("response" in read) return read.response;
    return handler(read.body, env);
  },
} satisfies ExportedHandler<WorkerEnv>;
