import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { connectAfterCredits } from "@/app/connect/after-credits/actions";
import { ConnectButton } from "@/components/connect-button";
import { buttonClass } from "@/components/ui/button";
import { errorClass } from "@/components/ui/input";
import { Panel } from "@/components/ui/panel";
import { Screen } from "@/components/ui/screen";
import { VennMark } from "@/components/venn-mark";
import { AFTER_CREDITS_ORIGIN } from "@/lib/after-credits";
import { getClaims } from "@/lib/supabase/claims";
import { createClient } from "@/lib/supabase/server";

export const metadata: Metadata = {
  title: "Connect After Credits",
  robots: { index: false },
};

type ConnectPageProps = {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
};

// Where After Credits sends someone to approve the connection. Signed-out
// visitors go through /login first and come back here: see RETURN_COOKIE in
// lib/supabase/proxy.ts.
export default async function ConnectAfterCreditsPage({ searchParams }: ConnectPageProps) {
  const { state, challenge, failed } = await searchParams;

  const supabase = await createClient();
  const { data } = await getClaims(supabase);
  if (!data?.claims) redirect("/login");

  const complete =
    typeof state === "string" &&
    /^[\w-]{20,100}$/.test(state) &&
    typeof challenge === "string" &&
    /^[\w-]{43}$/.test(challenge);

  const { data: profile } = await supabase
    .from("profiles")
    .select("username, display_name")
    .eq("id", data.claims.sub)
    .maybeSingle();
  const name = profile?.display_name || (profile?.username ? `@${profile.username}` : null);

  return (
    <Screen width="narrow">
      <div className="flex items-center gap-3">
        <VennMark size={30} />
        <span className="font-display text-2xl uppercase tracking-[0.08em] text-fg">Venn</span>
      </div>

      {complete ? (
        <>
          <div className="flex flex-col gap-3">
            <h1 className="t-display text-[clamp(44px,13vw,88px)] leading-[0.95] text-fg">Connect After Credits</h1>
            <p className="t-body max-w-lg text-[16px] text-fg-dim">
              Rate a film in either app, and the other one has it too.
            </p>
          </div>

          <Panel className="flex flex-col gap-3">
            <p className="t-body text-[15px] text-fg">
              After Credits will see how you rated a film when you open its room, and
              save the ratings you give there. Those films count as watched here.
            </p>
            <p className="t-body text-[15px] text-fg-dim">
              It can&rsquo;t see your name, email, lists or groups.
            </p>
            <p className="t-body text-[15px] text-fg-dim">
              Ratings are private in Venn. In an After Credits room where you&rsquo;ve
              written something, yours shows next to your nickname.
            </p>
          </Panel>

          <form action={connectAfterCredits} className="flex flex-col gap-4">
            <input type="hidden" name="state" value={state} />
            <input type="hidden" name="challenge" value={challenge} />
            {failed ? <p className={errorClass}>That didn&rsquo;t work. Try again.</p> : null}
            <div className="flex flex-wrap gap-3">
              <ConnectButton />
              <a href={`${AFTER_CREDITS_ORIGIN}/venn#error=declined`} className={buttonClass("ghost")}>
                Not now
              </a>
            </div>
            {name ? (
              <p className="t-body text-[14px] text-fg-faint">Signed in to Venn as {name}.</p>
            ) : null}
          </form>
        </>
      ) : (
        <div className="flex flex-col items-start gap-5">
          <h1 className="t-display text-[clamp(44px,13vw,88px)] leading-[0.95] text-fg">That link is incomplete</h1>
          <p className="t-body max-w-lg text-[16px] text-fg-dim">
            Start again from After Credits, and it&rsquo;ll bring you back here.
          </p>
          <a href={`${AFTER_CREDITS_ORIGIN}/connect-venn`} className={buttonClass("marquee")}>
            Open After Credits
          </a>
        </div>
      )}
    </Screen>
  );
}
