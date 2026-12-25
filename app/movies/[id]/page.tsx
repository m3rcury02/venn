import type { Metadata } from "next";
import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import type { Hype, Rating } from "@/app/status/actions";
import { AppHeader, navLinkClass } from "@/components/app-header";
import {
  MovieDetailStatus,
  type MovieVotePercentages,
} from "@/components/movie-detail-status";
import { Poster } from "@/components/poster";
import { ReportButton } from "@/components/report-button";
import { buttonClass } from "@/components/ui/button";
import { Panel } from "@/components/ui/panel";
import { Screen } from "@/components/ui/screen";
import { afterCreditsUrl } from "@/lib/after-credits";
import {
  PROVIDER_NAME,
  provider,
  type MediaType,
  type WatchAvailability,
  type WatchProvider,
  type WatchProviderType,
} from "@/lib/providers";
import { withinRateLimit } from "@/lib/rate-limit";
import { getClaims } from "@/lib/supabase/claims";
import { createClient } from "@/lib/supabase/server";

type MovieDetailRow = {
  id: string;
  title: string;
  original_title: string | null;
  year: number | null;
  poster_path: string | null;
  backdrop_path: string | null;
  runtime: number | null;
  overview: string | null;
  rating_external: number | null;
  release_date: string | null;
  media_type: MediaType;
  user_movie_status: {
    watched: boolean;
    rating: Rating | null;
    hype: Hype | null;
  }[];
};

type MovieDetailPageProps = {
  params: Promise<{ id: string }>;
};

// The film's own title in the tab and in any link preview a signed-in user
// sees. Same UUID guard as the page; a malformed id just gets the default.
export async function generateMetadata({ params }: MovieDetailPageProps): Promise<Metadata> {
  const { id } = await params;
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)) return {};
  const supabase = await createClient();
  const { data } = await supabase.from("movies").select("title, year").eq("id", id).maybeSingle();
  return data ? { title: data.year ? `${data.title} (${data.year})` : data.title } : {};
}

const WATCH_SECTIONS: {
  type: WatchProviderType;
  title: string;
}[] = [
  { type: "flatrate", title: "Stream" },
  { type: "rent", title: "Rent" },
  { type: "buy", title: "Buy" },
];

const UUID =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

function externalSearchQuery(movie: MovieDetailRow) {
  return `${movie.title}${movie.year ? ` ${movie.year}` : ""}`;
}

function letterboxdSearchUrl(query: string) {
  return `https://letterboxd.com/search/films/${encodeURIComponent(query)}/`;
}

function rottenTomatoesSearchUrl(query: string) {
  return `https://www.rottentomatoes.com/search?search=${encodeURIComponent(query)}`;
}

function formatRuntime(minutes: number | null) {
  if (minutes === null) return null;
  const hours = Math.floor(minutes / 60);
  const remainder = minutes % 60;
  return hours > 0 ? `${hours}h ${remainder}m` : `${remainder}m`;
}

function formatReleaseDate(value: string | null) {
  if (!value) return null;
  return new Intl.DateTimeFormat("en", {
    dateStyle: "medium",
    timeZone: "UTC",
  }).format(new Date(`${value}T00:00:00Z`));
}

function ProviderList({ providers }: { providers: WatchProvider[] }) {
  return (
    <ul className="grid grid-cols-2 gap-2 sm:grid-cols-3">
      {providers.map((watchProvider) => (
        <li
          key={`${watchProvider.type}:${watchProvider.name}`}
          className="flex min-h-14 items-center gap-3 rounded-ctl border border-hairline bg-surface-2 px-3 py-2"
        >
          {watchProvider.logoPath ? (
            // eslint-disable-next-line @next/next/no-img-element -- hotlinked provider CDN, never re-hosted
            <img
              src={provider.getImageUrl(watchProvider.logoPath, "w92")}
              alt=""
              className="h-8 w-8 shrink-0 rounded-ctl object-cover"
            />
          ) : null}
          <span className="t-body text-[13px] text-fg">{watchProvider.name}</span>
        </li>
      ))}
    </ul>
  );
}

export default async function MovieDetailPage({ params }: MovieDetailPageProps) {
  const { id } = await params;
  if (!UUID.test(id)) notFound();

  const supabase = await createClient();

  const { data: claims } = await getClaims(supabase);
  const userId = claims?.claims?.sub;
  if (typeof userId !== "string") redirect("/login");

  const [movieResult, profileResult, mappingResult, percentagesResult, notesResult] =
    await Promise.all([
      supabase
        .from("movies")
        .select(
          "id, title, original_title, year, poster_path, backdrop_path, runtime, overview, rating_external, release_date, media_type, user_movie_status(watched, rating, hype)",
        )
        .eq("id", id)
        .maybeSingle(),
      supabase.from("profiles").select("region").eq("id", userId).maybeSingle(),
      supabase
        .from("movie_external_ids")
        .select("external_id")
        .eq("movie_id", id)
        .eq("provider", PROVIDER_NAME)
        .maybeSingle(),
      supabase.rpc("get_movie_vote_percentages", { p_movie_id: id }),
      supabase
        .from("list_items")
        .select("list_id, note, added_by, profiles(display_name, username)")
        .eq("movie_id", id)
        .not("note", "is", null),
    ]);

  if (movieResult.error) throw movieResult.error;
  if (profileResult.error) throw profileResult.error;
  if (mappingResult.error) throw mappingResult.error;
  if (percentagesResult.error) throw percentagesResult.error;
  if (!movieResult.data) notFound();

  const movie = movieResult.data as unknown as MovieDetailRow;
  const percentages =
    (
      percentagesResult.data as unknown as MovieVotePercentages[] | null
    )?.[0] ?? {
      hyped_percent: null,
      loved_percent: null,
    };
  const region = profileResult.data?.region ?? "IN";
  const externalId = mappingResult.data?.external_id ?? null;

  let availability: WatchAvailability | null = null;
  let availabilityFailed = false;
  let imdbId: string | null = null;

  // Live availability is two TMDB calls per page view, so it has a budget
  // (lib/rate-limit.ts). Past it the page still renders from the cache and
  // shows the same "couldn't load availability" state a TMDB outage does.
  const withinBudget = externalId
    ? await withinRateLimit(supabase, "detail")
    : false;
  if (externalId && !withinBudget) availabilityFailed = true;

  if (externalId && withinBudget) {
    const [watchResult, idsResult] = await Promise.allSettled([
      provider.getWatchProviders(externalId, region),
      provider.getExternalIds(externalId),
    ]);

    if (watchResult.status === "fulfilled") {
      availability = watchResult.value;
    } else {
      availabilityFailed = true;
      console.error("[venn] watch availability failed", watchResult.reason);
    }

    if (idsResult.status === "fulfilled") {
      imdbId = idsResult.value.imdbId;
    } else {
      console.error("[venn] external ids failed", idsResult.reason);
    }
  }

  const status = movie.user_movie_status[0] ?? null;
  const query = externalSearchQuery(movie);
  const runtime = formatRuntime(movie.runtime);
  const metadata = [
    formatReleaseDate(movie.release_date) ?? (movie.year ? String(movie.year) : null),
    runtime,
  ].filter((value): value is string => value !== null);
  const watchSections = WATCH_SECTIONS.map((section) => ({
    ...section,
    providers:
      availability?.providers.filter(
        (watchProvider) => watchProvider.type === section.type,
      ) ?? [],
  })).filter((section) => section.providers.length > 0);

  const posterUrl = movie.poster_path
    ? provider.getImageUrl(movie.poster_path, "w500")
    : null;
  const backdropUrl = movie.backdrop_path
    ? provider.getImageUrl(movie.backdrop_path, "w1280")
    : null;

  const notes = (notesResult.data ?? []) as unknown as {
    list_id: string;
    note: string;
    added_by: string;
    profiles: { display_name: string | null; username: string | null } | null;
  }[];

  return (
    <Screen>
      <AppHeader
        subtitle={movie.media_type === "tv" ? "Show details" : "Movie details"}
        actions={
          <>
            <Link href="/" className={navLinkClass}>
              My list
            </Link>
            <Link href="/search" className={navLinkClass}>
              Search
            </Link>
            <Link href="/groups" className={navLinkClass}>
              Groups
            </Link>
          </>
        }
      />

      <section className="relative overflow-hidden rounded-card border border-hairline">
        {backdropUrl ? (
          // eslint-disable-next-line @next/next/no-img-element -- hotlinked provider CDN, never re-hosted
          <img
            src={backdropUrl}
            alt=""
            aria-hidden
            className="absolute inset-0 h-full w-full scale-105 object-cover opacity-55 blur-sm saturate-[1.6]"
          />
        ) : null}
        <div
          aria-hidden
          className="absolute inset-0 bg-gradient-to-r from-ink via-ink/90 to-ink/45"
        />

        <div className="relative grid gap-7 p-5 sm:grid-cols-[minmax(180px,260px)_1fr] sm:items-end sm:p-8">
          <Poster
            src={posterUrl}
            alt={movie.title}
            glow={false}
            markSize={44}
            className="w-full max-w-[260px]"
          />

          <div className="min-w-0">
            <h1 className="t-display text-[clamp(44px,11vw,96px)] text-fg">
              {movie.title}
            </h1>
            {metadata.length > 0 ? (
              <p className="t-label mt-5 text-fg">{metadata.join(" · ")}</p>
            ) : null}
            {movie.original_title && movie.original_title !== movie.title ? (
              <p className="t-body mt-3 text-[14px] text-fg-dim">
                Original title: {movie.original_title}
              </p>
            ) : null}
          </div>
        </div>
        <div className="grain-art" aria-hidden />
      </section>

      <div className="grid gap-8 md:grid-cols-[minmax(0,1.4fr)_minmax(260px,0.6fr)]">
        <div className="flex flex-col gap-8">
          <section>
            <h2 className="t-label text-fg-faint">Synopsis</h2>
            <p className="t-body mt-4 max-w-3xl text-[17px] leading-7 text-fg-dim">
              {movie.overview ??
                `No synopsis is available for this ${movie.media_type === "tv" ? "show" : "movie"}.`}
            </p>
          </section>

          {notes.length > 0 ? (
            <section>
              <h2 className="t-label text-fg-faint">Notes from members</h2>
              <div className="mt-4 flex flex-col gap-3">
                {notes.map((n) => (
                  <Panel key={n.list_id} className="flex flex-col gap-2">
                    <div className="flex items-center justify-between gap-2">
                      <span className="t-label text-xs text-fg-dim">
                        {n.profiles?.display_name || n.profiles?.username || "Member"}
                      </span>
                      <ReportButton
                        targetType="list_item"
                        targetId={n.list_id}
                        targetMovieId={movie.id}
                        label="Report note"
                        className="t-label text-xs text-fg-faint hover:text-fg"
                      />
                    </div>
                    <p className="t-body text-sm text-fg">{n.note}</p>
                  </Panel>
                ))}
              </div>
            </section>
          ) : null}

          <section>
            <div className="flex flex-wrap items-end justify-between gap-3">
              <div>
                <h2 className="t-section text-3xl text-fg">Where to watch</h2>
                <p className="t-label mt-2 text-fg-faint">Region · {region}</p>
              </div>
              {availability?.link ? (
                <a
                  href={availability.link}
                  target="_blank"
                  rel="noreferrer"
                  className={buttonClass("ghost")}
                >
                  See current options
                </a>
              ) : null}
            </div>

            {availabilityFailed || !externalId ? (
              <Panel className="mt-5">
                <p className="t-body text-[14px] text-fg-dim">
                  {availabilityFailed
                    ? "Viewing availability is temporarily unavailable."
                    : `Viewing availability is not available for this ${movie.media_type === "tv" ? "show" : "movie"}.`}
                </p>
              </Panel>
            ) : watchSections.length > 0 ? (
              <div className="mt-5 flex flex-col gap-6">
                {watchSections.map((section) => (
                  <div key={section.type}>
                    <h3 className="t-label mb-3 text-fg-faint">{section.title}</h3>
                    <ProviderList providers={section.providers} />
                  </div>
                ))}
              </div>
            ) : (
              <Panel className="mt-5">
                <p className="t-body text-[14px] text-fg-dim">
                  No streaming, rental, or purchase options were found for {region}.
                </p>
              </Panel>
            )}

            <p className="t-body mt-4 text-[12px] text-fg-faint">
              Availability data by JustWatch via{" "}
              <a
                href="https://www.themoviedb.org"
                target="_blank"
                rel="noreferrer"
                className="text-fg-dim underline underline-offset-2 hover:text-fg"
              >
                TMDB
              </a>
              . Provider availability changes frequently.
            </p>
          </section>
        </div>

        <aside className="flex flex-col gap-5">
          <Panel>
            <h2 className="t-label text-fg-faint">Rating</h2>
            <p className="t-data mt-3 text-4xl text-marquee">
              {movie.rating_external !== null
                ? `${Number(movie.rating_external).toFixed(1)}/10`
                : "—"}
            </p>
            <dl className="mt-5 flex flex-col divide-y divide-hairline border-t border-hairline">
              {imdbId ? (
                <ExternalRatingLink
                  label="IMDb"
                  href={`https://www.imdb.com/title/${encodeURIComponent(imdbId)}/`}
                />
              ) : null}
              {/* Letterboxd and Rotten Tomatoes' search links are film-only:
                  Letterboxd has no TV catalog at all, and neither site is worth
                  wiring in for shows without a real identifier. */}
              {movie.media_type === "movie" ? (
                <>
                  <ExternalRatingLink
                    label="Letterboxd"
                    href={letterboxdSearchUrl(query)}
                  />
                  <ExternalRatingLink
                    label="Rotten Tomatoes"
                    href={rottenTomatoesSearchUrl(query)}
                  />
                </>
              ) : null}
            </dl>
          </Panel>

          <MovieDetailStatus
            movieId={movie.id}
            initialWatched={status?.watched ?? false}
            initialRating={status?.rating ?? null}
            initialHype={status?.hype ?? null}
            initialPercentages={percentages}
            discussUrl={afterCreditsUrl(externalId)}
          />
        </aside>
      </div>
    </Screen>
  );
}

function ExternalRatingLink({ label, href }: { label: string; href: string }) {
  return (
    <div className="flex min-h-14 items-center justify-between gap-4 py-3">
      <dt className="t-body text-[14px] text-fg">{label}</dt>
      <dd>
        <a
          href={href}
          target="_blank"
          rel="noreferrer"
          className="t-label text-beam-b transition-colors hover:text-fg"
        >
          View rating ↗
        </a>
      </dd>
    </div>
  );
}
