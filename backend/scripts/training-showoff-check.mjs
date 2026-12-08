/**
 * HIIT backup, training medals and the plan-run tally.
 *
 * The phone is the only thing that records a HIIT session; if the backup
 * drops, duplicates or miscounts one, the damage is a wrong "#12" on a
 * sticker and a medal that never arrives, with no error anywhere. So:
 *
 *   1. bad entries are dropped by the sanitizers, good ones kept
 *   2. a sync stores sessions once (re-sending is a no-op) and returns the
 *      total, oldest first, with the profile it was sent
 *   3. a later "how did it feel" fills in; it never overwrites an answer
 *   4. another account sees none of it
 *   5. session-count medals follow the total (hiit_1 at 1, hiit_5 at 5),
 *      once each
 *   6. the plan tally counts runs, not walk days, and a run is done at 80%
 *      of its distance; the perfect-week run of weeks ends with last week
 *      while this week is unfinished
 *   7. the weekly recap carries both numbers, and nulls without them
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/training-showoff-check.mjs
 */
import { randomUUID } from "node:crypto";
import { PostgresService } from "../dist/services/DbService.js";
import {
  getHiitState,
  sanitizeHiitProfile,
  sanitizeHiitSessions,
  syncHiit,
} from "../dist/services/hiitService.js";
import { grantHiitMedals, hiitMedalIds } from "../dist/services/trainingMedals.js";
import { seedExtraBadges } from "../dist/services/badgeService.js";
import { planRunTally, planShowOff } from "../dist/services/runPlans/planWeeks.js";
import { addDays, weekStart } from "../dist/services/runPlans/engine.js";
import { getWeeklyRecap } from "../dist/services/weeklyRecapService.js";
import { uploadWorkouts } from "../dist/services/workoutService.js";

const db = PostgresService.getInstance();

const RUNNER = "tsoc-runner";
const OTHER = "tsoc-other";
const ALL = [RUNNER, OTHER];

let failures = 0;
function check(label, actual, expected) {
  const a = JSON.stringify(actual);
  const e = JSON.stringify(expected);
  const ok = a === e;
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"}  ${label} → ${a}${ok ? "" : ` (expected ${e})`}`);
}

async function cleanup() {
  await db.query(`DELETE FROM in_app_notifications WHERE user_id = ANY($1::text[])`, [ALL]).catch(() => {});
  await db.query(`DELETE FROM user_badges WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM workouts WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM notification_settings WHERE user_id = ANY($1::text[])`, [ALL]);
  // hiit_* and run_plans cascade from users.
  await db.query(`DELETE FROM users WHERE user_id = ANY($1::text[])`, [ALL]);
}

const today = new Date().toISOString().slice(0, 10);

function session(daysAgo, over = {}) {
  const at = new Date(Date.now() - daysAgo * 86_400_000);
  return {
    id: randomUUID(),
    started_at: at.toISOString(),
    local_date: at.toISOString().slice(0, 10),
    planned_reps: 6,
    run_mph: 7.2,
    walk_mph: 3,
    max_hr: 186,
    stopped_early: false,
    feel: null,
    reps: [
      { mph: 7.2, belt_measured: false, peak_hr: 168, recover_seconds: 80, slow_recovery: false },
      { mph: 7.2, belt_measured: false, peak_hr: 171, recover_seconds: null, slow_recovery: false },
    ],
    ...over,
  };
}

async function medals(userId) {
  const rows = await db.query(
    `SELECT badge_id FROM user_badges WHERE user_id = $1 AND (badge_id LIKE 'hiit_%' OR badge_id LIKE 'plan_%') ORDER BY badge_id`,
    [userId],
  );
  return rows.map((r) => r.badge_id);
}

async function main() {
  await cleanup();
  await seedExtraBadges();
  for (const id of ALL) {
    await db.query(
      `INSERT INTO users (user_id, apple_sub, email, username, first_name)
       VALUES ($1, $2, $3, $4, $5) ON CONFLICT (user_id) DO NOTHING`,
      [id, `sub-${id}`, `${id}@example.com`, id, id],
    );
    await db.query(`INSERT INTO notification_settings (user_id) VALUES ($1) ON CONFLICT DO NOTHING`, [id]);
  }

  // ── 1. Sanitizers ─────────────────────────────────────────────────────
  const good = session(1);
  const cleaned = sanitizeHiitSessions([
    good,
    { ...session(1), id: "not-a-uuid" },
    { ...session(1), run_mph: 400 },
    { ...session(1), reps: [] },
    { ...session(1), started_at: "2099-01-01T00:00:00Z" },
    { ...good },
  ]);
  check("only the valid session survives, once", cleaned.map((s) => s.id), [good.id]);
  check("a wild heart rate is dropped, not the rep", sanitizeHiitSessions([session(1, { reps: [{ mph: 7, peak_hr: 900 }] })])[0]?.reps[0]?.peak_hr, null);
  check("an empty profile is nothing", sanitizeHiitProfile({ last_adjustment: "faster" }), null);
  check("an unknown adjustment is dropped", sanitizeHiitProfile({ run_mph: 7.4, last_adjustment: "warp" })?.last_adjustment, null);

  // ── 2. Sync stores once ───────────────────────────────────────────────
  const older = session(3);
  const profile = sanitizeHiitProfile({ run_mph: 7.4, walk_mph: 3, reps: 7, observed_peak_hr: 174, last_adjustment: "faster" });
  let state = await syncHiit(RUNNER, sanitizeHiitSessions([good, older]), profile);
  check("total after the first sync", state.total_sessions, 2);
  check("oldest first", state.sessions.map((s) => s.id), [older.id, good.id]);
  check("the profile comes back", state.profile?.run_mph, 7.4);
  check("reps come back as sent", state.sessions[1].reps[0].peak_hr, 168);
  state = await syncHiit(RUNNER, sanitizeHiitSessions([good, older]), null);
  check("re-sending adds nothing", state.total_sessions, 2);
  check("a sync without a profile keeps the saved one", state.profile?.reps, 7);

  // ── 3. Feel fills in, never overwrites ────────────────────────────────
  state = await syncHiit(RUNNER, sanitizeHiitSessions([{ ...good, feel: 1 }]), null);
  check("a later answer fills in", state.sessions.find((s) => s.id === good.id)?.feel, 1);
  state = await syncHiit(RUNNER, sanitizeHiitSessions([{ ...good, feel: -1 }]), null);
  check("...and is not overwritten", state.sessions.find((s) => s.id === good.id)?.feel, 1);

  // ── 4. Another account sees none of it ────────────────────────────────
  check("another account has nothing", (await getHiitState(OTHER)).total_sessions, 0);

  // ── 5. Medals follow the total ────────────────────────────────────────
  check("medal ids by count", [hiitMedalIds(0), hiitMedalIds(4), hiitMedalIds(10)], [[], ["hiit_1"], ["hiit_1", "hiit_5", "hiit_10"]]);
  await grantHiitMedals(RUNNER, state.total_sessions);
  check("two sessions earn the first medal", await medals(RUNNER), ["hiit_1"]);
  state = await syncHiit(RUNNER, sanitizeHiitSessions([session(8), session(10), session(12)]), null);
  await grantHiitMedals(RUNNER, state.total_sessions);
  await grantHiitMedals(RUNNER, state.total_sessions);
  check("five earn the second, once", await medals(RUNNER), ["hiit_1", "hiit_5"]);
  check("no medal for the other account", await medals(OTHER), []);

  // ── 6. Plan tally ─────────────────────────────────────────────────────
  check("no plan, no tally", await planRunTally(RUNNER, addDays(today, -6), today), null);
  const thisWeek = weekStart(today);
  const lastWeek = addDays(thisWeek, -7);
  const twoBack = addDays(thisWeek, -14);
  const plan = await db.query(
    `INSERT INTO run_plans (user_id, goals, runs_per_week, difficulty, walk_mode, start_date, baseline)
     VALUES ($1, '[]'::jsonb, 3, 2, 'built_in', $2::date, '{}'::jsonb) RETURNING plan_id`,
    [RUNNER, twoBack],
  );
  const planId = plan[0].plan_id;
  const day = (date, kind, miles) =>
    db.query(
      `INSERT INTO run_plan_days (plan_id, local_date, kind, day) VALUES ($1, $2::date, $3, $4::jsonb)`,
      [planId, date, kind, JSON.stringify({ kind, title: kind, distance_mi: miles, segments: [] })],
    );
  // Two weeks back: two runs, both done. Last week: two runs + a walk day,
  // both runs done (one at exactly 80%). This week: a run dated its last day,
  // not done.
  await day(twoBack, "easy", 2);
  await day(addDays(twoBack, 2), "long", 4);
  await day(lastWeek, "easy", 2);
  await day(addDays(lastWeek, 1), "walk", 1);
  await day(addDays(lastWeek, 3), "tempo", 5);
  await day(addDays(thisWeek, 6), "easy", 3);
  const run = (id, date, miles) => ({
    workoutId: id, distance: miles, localDate: date, date: `${date}T12:00:00.000Z`, timezoneOffset: 0,
    workoutType: "running", deviceEndDate: `${date}T12:30:00.000Z`, calories: 200, totalDuration: 1800,
    source: "healthkit", splits: [],
  });
  await uploadWorkouts(RUNNER, [
    run("tsoc-r1", twoBack, 2.1),
    run("tsoc-r2", addDays(twoBack, 2), 4.0),
    run("tsoc-r3", lastWeek, 2.0),
    run("tsoc-r4", addDays(lastWeek, 3), 4.0),
  ]);
  check("last week: two runs planned (the walk is not one), both done", await planRunTally(RUNNER, lastWeek, addDays(lastWeek, 6)), { planned: 2, done: 2 });
  const show = await planShowOff(RUNNER, today);
  check("this week's tally", show.week, { planned: 1, done: 0 });
  check("two perfect weeks in a row, this one still open", show.perfect_week_streak, 2);
  check("perfect weeks counted", show.perfect_weeks, 2);

  // ── 7. Weekly recap ───────────────────────────────────────────────────
  const sunday = addDays(lastWeek, -1); // the recap's week starts a day before the plan's
  const recap = await getWeeklyRecap(RUNNER, sunday);
  const inWeek = state.sessions.filter((s) => s.local_date >= recap.week_start && s.local_date <= recap.week_end).length;
  check("recap counts that week's HIIT sessions", recap.hiit_sessions ?? 0, inWeek);
  check("recap carries the plan runs dated in its week", recap.plan_runs?.planned >= 1, true);
  const bare = await getWeeklyRecap(OTHER, sunday);
  check("no HIIT, no plan: both null", [bare.hiit_sessions ?? null, bare.plan_runs ?? null], [null, null]);

  await cleanup();
  if (failures > 0) {
    console.error(`\ntraining-showoff-check: ${failures} assertion(s) FAILED`);
    process.exit(1);
  }
  console.log("\ntraining-showoff-check: all assertions passed");
  process.exit(0);
}

main().catch(async (err) => {
  console.error(err);
  try { await cleanup(); } catch {}
  process.exit(1);
});
