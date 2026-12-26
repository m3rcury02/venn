"use client";

import { useState, useTransition } from "react";
import { disconnectAfterCredits } from "@/app/settings/actions";
import { buttonClass } from "@/components/ui/button";
import { errorClass } from "@/components/ui/input";

// Shows what the action answered rather than waiting for the page to refresh
// itself, which it doesn't always do. Someone ending a connection has to be
// able to trust what this says.
export function AfterCreditsPanel({
  initialConnected,
  connectUrl,
}: {
  initialConnected: boolean;
  connectUrl: string;
}) {
  const [connected, setConnected] = useState(initialConnected);
  const [error, setError] = useState<string | null>(null);
  const [isPending, startTransition] = useTransition();

  function disconnect() {
    setError(null);
    startTransition(async () => {
      const result = await disconnectAfterCredits().catch(() => ({ ok: false }));
      if (result.ok) setConnected(false);
      else setError("Couldn't disconnect. Try again.");
    });
  }

  return (
    <section className="flex flex-col items-start gap-4">
      <div className="flex flex-col gap-2">
        <h2 className="t-label text-fg-faint">After Credits</h2>
        <p className="t-body max-w-md text-[15px] text-fg-dim">
          {connected
            ? "Connected. A film you rate in one app is rated in the other. Disconnecting keeps the ratings you’ve already given."
            : "A chat room for every film, for when you’ve watched one alone. Connect it, and a film you rate in one app is rated in the other."}
        </p>
      </div>
      {connected ? (
        <button
          type="button"
          onClick={disconnect}
          disabled={isPending}
          className={buttonClass("ghost")}
        >
          {isPending ? "Disconnecting…" : "Disconnect After Credits"}
        </button>
      ) : (
        <a href={connectUrl} className={buttonClass("ghost")}>
          Connect After Credits
        </a>
      )}
      {error ? (
        <p role="alert" className={errorClass}>
          {error}
        </p>
      ) : null}
    </section>
  );
}
