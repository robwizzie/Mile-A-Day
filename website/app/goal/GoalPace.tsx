"use client";

import { useEffect, useState } from "react";
import type { PublicGoal } from "./goalData";

const DAY_MS = 86_400_000;

/** A goal day ("2026-12-01") as the start of that day on the visitor's clock. */
function localDay(day: string): Date | null {
  const [y, m, d] = day.split("-").map(Number);
  return y && m && d ? new Date(y, m - 1, d) : null;
}

const mi = (n: number) => `${Math.floor(n).toLocaleString("en-US")} mi`;
/** Distance still to cover rounds UP, so "14 more" is never a mile short. */
const miUp = (n: number) => `${Math.ceil(n).toLocaleString("en-US")} mi`;
const shortDay = (d: Date) => d.toLocaleDateString("en-US", { month: "short", day: "numeric" });

/**
 * Mirrors the app (`CommunityGoal.onPaceMiles` / `estimatedFinish`): where a
 * steady pace puts the total right now, and when the rate since the start
 * reaches the target. Both read the clock, so they're worked out in the
 * browser (after mount, never on the server) and tick every minute.
 */
export function paceNumbers(goal: PublicGoal, now: Date) {
  const start = goal.starts_on ? localDay(goal.starts_on) : null;
  const lastDay = goal.ends_on ? localDay(goal.ends_on) : null;
  if (goal.state !== "active" || goal.percent >= 100 || !start || !lastDay) return null;
  const end = new Date(lastDay.getFullYear(), lastDay.getMonth(), lastDay.getDate() + 1);
  const span = end.getTime() - start.getTime();
  if (span <= 0) return null;
  const elapsed = now.getTime() - start.getTime();
  const mark = goal.target_miles * Math.min(1, Math.max(0, elapsed / span));

  let finish: Date | null = null;
  const elapsedDays = elapsed / DAY_MS;
  if (elapsedDays >= 1 && goal.total_miles > 0) {
    const daysToGo = (goal.target_miles - goal.total_miles) / (goal.total_miles / elapsedDays);
    if (Number.isFinite(daysToGo) && daysToGo < 3650) finish = new Date(now.getTime() + daysToGo * DAY_MS);
  }
  // What it takes to be on pace by the visitor's midnight (or the end).
  const midnight = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
  const byMidnight = Math.min(midnight.getTime(), end.getTime()) - start.getTime();
  const midnightMark = goal.target_miles * Math.min(1, Math.max(0, byMidnight / span));
  const todayNeeded = midnightMark - goal.total_miles;

  // More people (each adding what the average walker does) to close the gap
  // to the target, from the same live rate as the finish estimate. Mirrors
  // the app's `walkersNeeded(now:)`.
  let walkersNeeded: number | null = null;
  const daysLeft = (end.getTime() - now.getTime()) / DAY_MS;
  if (finish && finish >= end && elapsedDays >= 1 && daysLeft > 0 && goal.walkers > 0) {
    const perDay = goal.total_miles / elapsedDays;
    const short = (goal.target_miles - goal.total_miles) / daysLeft - perDay;
    if (perDay > 0 && short > 0) walkersNeeded = Math.max(1, Math.ceil(short / (perDay / goal.walkers)));
  }
  return { mark, finish, end, lastDay, midnightMark, todayNeeded, walkersNeeded };
}

export function GoalPace({ goal }: { goal: PublicGoal }) {
  const [now, setNow] = useState<Date | null>(null);
  useEffect(() => {
    setNow(new Date());
    const id = setInterval(() => setNow(new Date()), 60_000);
    return () => clearInterval(id);
  }, []);

  const nums = now ? paceNumbers(goal, now) : null;
  if (!nums) return null;
  const gap = goal.total_miles - nums.mark;
  // Two moments, each named: where pace puts us RIGHT NOW, and where it
  // puts us at MIDNIGHT (what today needs). Unlabelled, "5 behind" next to
  // "13 more today" read as a contradiction.
  const markLine =
    Math.abs(gap) < 1
      ? `On pace right now: ${mi(nums.mark)} (we're right on it)`
      : gap < 0
        ? `On pace right now: ${mi(nums.mark)} (we're ${miUp(-gap)} behind)`
        : `On pace right now: ${mi(nums.mark)} (we're ${mi(gap)} ahead)`;
  const midnightLine =
    nums.todayNeeded > 0
      ? `On pace by midnight: ${mi(nums.midnightMark)} (${miUp(nums.todayNeeded)} more today)`
      : `On pace by midnight: ${mi(nums.midnightMark)} (already there)`;
  const onTime = nums.finish ? nums.finish < nums.end : null;
  const needed = nums.walkersNeeded ?? goal.pace?.walkers_needed;

  return (
    <>
      <p className="text-sm font-semibold text-white/80">{markLine}</p>
      <p className="text-sm font-semibold text-white/80">{midnightLine}</p>
      {nums.finish && (
        <p className={`text-base font-bold ${onTime ? "text-[#4ade80]" : "text-[#ffb547]"}`}>
          Estimated finish: {shortDay(nums.finish)}
          {onTime ? "" : ` (goal ends ${shortDay(nums.lastDay)})`}
        </p>
      )}
      {onTime === false && needed ? (
        <p className="text-sm text-white/70">
          {needed.toLocaleString("en-US")} more {needed === 1 ? "person gets" : "people get"} us there.
        </p>
      ) : null}
    </>
  );
}
