// An upload takes seconds. One that's still "uploading" after this long lost
// its tab halfway: the files never left that browser, so nothing can finish it.
const STALLED_AFTER_MS = 2 * 60 * 1000;

export const STALLED_MESSAGE = "The upload was interrupted. Start it again.";

export const stalledBefore = () => new Date(Date.now() - STALLED_AFTER_MS).toISOString();

export const isStalled = (job: { status: string; created_at: string }) =>
  job.status === "uploading" && Date.parse(job.created_at) < Date.now() - STALLED_AFTER_MS;
