import Anthropic from "@anthropic-ai/sdk";
import { CARE_TIP_SYSTEM, careTipPrompt, parseCareTip } from "./careTip";

// Set with `npx wrangler secret put`; not in wrangler.jsonc, so not in the generated Env.
type Secrets = { ANTHROPIC_API_KEY: string; APP_TOKEN: string };
type WorkerEnv = Env & Secrets;

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

export default {
  async fetch(request: Request, env: WorkerEnv): Promise<Response> {
    const url = new URL(request.url);
    if (request.method !== "POST" || url.pathname !== "/care-tip") return json({ error: "Not found." }, 404);

    // Only the app knows this token. Without the check, anyone who found the
    // URL could spend the $5.
    if (!env.APP_TOKEN || request.headers.get("x-greenhouse-token") !== env.APP_TOKEN) {
      return json({ error: "Unauthorized." }, 401);
    }

    const device = request.headers.get("x-device-id") ?? "unknown";
    const { success } = await env.DEVICE_LIMITER.limit({ key: device });
    if (!success) return json({ error: "Slow down a sec.", code: "rate_limited" }, 429);

    let body: unknown;
    try {
      body = await request.json();
    } catch {
      return json({ error: "Body must be JSON." }, 400);
    }
    const parsed = parseCareTip(body);
    if ("error" in parsed) return json(parsed, 400);

    const client = new Anthropic({ apiKey: env.ANTHROPIC_API_KEY });
    try {
      const response = await client.beta.messages.create({
        model: env.MODEL,
        max_tokens: 2048, // a two-sentence tip; this also caps the cost of any one call
        output_config: { effort: "low" },
        // If the model declines, the API retries on a fallback model in the same call.
        betas: ["server-side-fallback-2026-07-01"],
        fallbacks: "default",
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
      // The workspace spend cap, Anthropic rate limits and outages all land here.
      // The app shows one friendly message either way.
      if (error instanceof Anthropic.APIError) {
        console.error(`Anthropic ${error.status}:`, error.message);
        return json({ error: "AI is tapped out right now. Try again later.", code: "ai_unavailable" }, 503);
      }
      throw error;
    }
  },
} satisfies ExportedHandler<WorkerEnv>;
