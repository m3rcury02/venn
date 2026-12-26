// PostgREST answers with at most max_rows rows (1,000; supabase/config.toml
// and the hosted default) and says nothing about the rest. That is fine for a
// feed and wrong for "your list", "your stats" and "your data export", which
// one Letterboxd import can take past it. The cap covers embedded rows too.
//
// The query must have an order that no two rows tie on. Without one, Postgres
// may put a row on both pages or on neither.
//
// Throws rather than returning what it has: half a data export that looks
// whole is worse than an error.
const PAGE = 1000;

export async function allRows<Row>(
  page: (from: number, to: number) => PromiseLike<{ data: unknown[] | null; error: unknown }>,
): Promise<Row[]> {
  const rows: Row[] = [];
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await page(from, from + PAGE - 1);
    if (error) throw error;
    rows.push(...((data ?? []) as Row[]));
    if (!data || data.length < PAGE) return rows;
  }
}
