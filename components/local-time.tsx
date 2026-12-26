"use client";

import { useSyncExternalStore } from "react";

const never = () => () => {};

/** A moment in the reader's own time zone. The server only knows its own. */
export function LocalTime({ iso }: { iso: string }) {
  const text = useSyncExternalStore(
    never,
    () => new Date(iso).toLocaleString([], { dateStyle: "medium", timeStyle: "short" }),
    () => "",
  );
  // Holds its line until the browser fills it in.
  return <time dateTime={iso}>{text || "\u00a0"}</time>;
}
