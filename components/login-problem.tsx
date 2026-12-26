"use client";

import { useSearchParams } from "next/navigation";
import { errorClass } from "@/components/ui/input";

const PROBLEMS: Record<string, string> = {
  link_invalid: "That sign-in link has expired or was already used. Send yourself a new one below.",
  google_failed: "Signing in with Google didn’t finish. Try again, or use your email.",
};

/** Why app/auth/* sent someone back here. */
export function LoginProblem() {
  const problem = PROBLEMS[useSearchParams().get("error") ?? ""];
  return problem ? (
    <p role="alert" className={`${errorClass} mt-5`}>
      {problem}
    </p>
  ) : null;
}
