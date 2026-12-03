"use client";

import { useEffect, useState } from "react";
import type { PublicGoal } from "./goalData";

const mi = (n: number) => `${Math.floor(n).toLocaleString("en-US")} mi`;
const label = (day: string) =>
  new Date(`${day}T12:00:00Z`).toLocaleDateString("en-US", { month: "short", day: "numeric", timeZone: "UTC" });

/** The visitor's date as a goal day ("2026-12-03"). */
function localToday(now: Date): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${now.getFullYear()}-${p(now.getMonth() + 1)}-${p(now.getDate())}`;
}

/**
 * Each goal day so far, newest first: what it added, the total at its end,
 * and how far that stood from a steady pace (the API's `daily`, mirrored by
 * the app's "Day by day" card). Which day is "today" is the visitor's, so it
 * renders after mount. Three rows, then "See all".
 */
export function GoalDays({ goal }: { goal: PublicGoal }) {
  const [today, setToday] = useState<string | null>(null);
  const [all, setAll] = useState(false);
  useEffect(() => setToday(localToday(new Date())), []);

  if (!today || !goal.daily?.length) return null;
  const days = goal.daily.filter((d) => d.day <= today).reverse();
  if (!days.length) return null;
  const shown = all ? days : days.slice(0, 3);

  return (
    <section className="flex flex-col gap-3 rounded-3xl bg-white/[0.045] p-6 sm:p-7">
      <h2 className="font-heading text-[26px]">Day by day.</h2>
      <ul className="flex flex-col divide-y divide-white/[0.06]">
        {shown.map((d) => {
          const isToday = goal.state === "active" && d.day === today;
          const gap = d.total - d.on_pace;
          // Today's mark is where midnight should land: in progress, not behind.
          const text =
            Math.abs(gap) < 1
              ? "on pace"
              : gap < 0
                ? `${mi(-gap)} ${isToday ? "to go" : "behind"}`
                : `${mi(gap)} ahead`;
          const tone = gap <= -1 ? (isToday ? "text-white/80" : "text-[#ffb547]") : "text-[#4ade80]";
          return (
            <li key={d.day} className="flex items-baseline justify-between gap-3 py-2.5">
              <div className="min-w-0">
                <p className="font-semibold">{isToday ? "Today so far" : label(d.day)}</p>
                <p className="text-sm text-white/60">
                  +{mi(d.miles)} · {mi(d.total)} total
                </p>
              </div>
              <p className={`shrink-0 text-sm font-bold ${tone}`}>{text}</p>
            </li>
          );
        })}
      </ul>
      {days.length > 3 && (
        <button
          type="button"
          onClick={() => setAll((v) => !v)}
          className="self-start text-sm font-bold text-[#ff5a6e] hover:underline"
        >
          {all ? "Show less" : `See all ${days.length} days`}
        </button>
      )}
    </section>
  );
}
