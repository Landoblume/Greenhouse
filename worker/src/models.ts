// The app picks "haiku" or "sonnet"; only this table decides which model id is
// actually called. Kept free of Worker and SDK imports so tests can run it directly.

export const MODEL_IDS = {
  haiku: "claude-haiku-5-5",
  sonnet: "claude-sonnet-5-5",
} as const;

export type ModelChoice = keyof typeof MODEL_IDS;
export const DEFAULT_MODEL: ModelChoice = "haiku";

/** Returns the choice (default haiku when absent), or a short reason it was refused. */
export function parseModelChoice(value: unknown): ModelChoice | { error: string } {
  if (value === undefined) return DEFAULT_MODEL;
  if (typeof value === "string" && Object.hasOwn(MODEL_IDS, value)) return value as ModelChoice;
  return { error: `model must be one of ${Object.keys(MODEL_IDS).join(", ")}.` };
}

/**
 * Per-model request fields. Sonnet gets server-side fallback; Haiku 5.5 doesn't
 * support it, so it gets neither `betas` nor `fallbacks`.
 */
export function modelParams(choice: ModelChoice) {
  const model = MODEL_IDS[choice];
  if (choice === "sonnet") {
    return { model, betas: ["server-side-fallback-2026-07-01"], fallbacks: "default" as const };
  }
  return { model };
}
