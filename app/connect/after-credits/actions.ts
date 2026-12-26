"use server";

import { randomBytes } from "node:crypto";
import { redirect } from "next/navigation";
import { AFTER_CREDITS_ORIGIN } from "@/lib/after-credits";
import { hashToken } from "@/lib/ingest/tokens";
import { createClient } from "@/lib/supabase/server";

// The code goes after a #, which browsers don't send to servers, so it stays
// out of logs on both sides. On its own it's useless: swapping it needs the
// secret behind `challenge`, which only the browser that started this has.
export async function connectAfterCredits(formData: FormData): Promise<void> {
  const state = String(formData.get("state") ?? "");
  const challenge = String(formData.get("challenge") ?? "");
  const code = randomBytes(32).toString("base64url");

  const supabase = await createClient();
  const { error } = await supabase.rpc("after_credits_start", {
    p_code_hash: hashToken(code),
    p_challenge: challenge,
  });

  if (error) {
    console.error("[venn] after credits connect failed", error.message);
    redirect(`/connect/after-credits?${new URLSearchParams({ state, challenge, failed: "1" })}`);
  }
  redirect(`${AFTER_CREDITS_ORIGIN}/venn#${new URLSearchParams({ code, state })}`);
}
