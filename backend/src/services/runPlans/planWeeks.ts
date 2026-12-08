import { PostgresService } from "../DbService.js";
import { countedWorkoutSql } from "../mileTime.js";
import { userOffsetMinutesSql } from "../dailyResetTime.js";
import { addDays, weekStart, DONE_FRACTION } from "./engine.js";

// Planned vs finished plan runs, counted in SQL for surfaces that only need
// the tally (the weekly recap, the show-off summary, medals). "Finished" is
// the engine's own rule (`dayStatus`): counted running miles on the day reach
// `DONE_FRACTION` of the day's distance. Walk days are not runs.

const db = PostgresService.getInstance();

export interface PlanRunTally {
  planned: number;
  done: number;
}

/** The active plan's runs dated in [from, to]; null with no plan or no runs planned. */
export async function planRunTally(userId: string, from: string, to: string): Promise<PlanRunTally | null> {
  const days = await tallyByDay(userId, from, to);
  if (days.length === 0) return null;
  return { planned: days.length, done: days.filter((d) => d.done).length };
}

async function tallyByDay(userId: string, from: string, to: string): Promise<{ local_date: string; done: boolean }[]> {
  return db.query<{ local_date: string; done: boolean }>(
    `SELECT d.local_date::text AS local_date,
            COALESCE((
              SELECT SUM(w.distance) FROM workouts w
               WHERE w.user_id = rp.user_id AND w.local_date = d.local_date
                 AND w.workout_type = 'running' AND ${countedWorkoutSql("w")}
            ), 0) >= GREATEST(COALESCE((d.day->>'distance_mi')::float, 0), 0.1) * ${DONE_FRACTION} AS done
       FROM run_plan_days d
       JOIN run_plans rp ON rp.plan_id = d.plan_id
      WHERE rp.user_id = $1 AND rp.status = 'active' AND d.kind <> 'walk'
        AND d.local_date BETWEEN $2::date AND $3::date
      ORDER BY d.local_date`,
    [userId, from, to],
  );
}

export interface PlanShowOff {
  /** This Monday-to-Sunday plan week. */
  week: PlanRunTally | null;
  /** Weeks in a row with every planned run done (two or more planned), ending with this week when it is already complete, else with last week. */
  perfect_week_streak: number;
  /** Such weeks in the last 26. */
  perfect_weeks: number;
}

const LOOKBACK_WEEKS = 26;

export async function userLocalToday(userId: string): Promise<string> {
  const rows = await db.query<{ today: string }>(
    `SELECT ((now() AT TIME ZONE 'UTC') + ${userOffsetMinutesSql("$1")} * INTERVAL '1 minute')::date::text AS today`,
    [userId],
  );
  return rows[0].today;
}

export async function planShowOff(userId: string, today: string): Promise<PlanShowOff> {
  const thisWeek = weekStart(today);
  const days = await tallyByDay(userId, addDays(thisWeek, -7 * LOOKBACK_WEEKS), addDays(thisWeek, 6));
  const byWeek = new Map<string, PlanRunTally>();
  for (const d of days) {
    const key = weekStart(d.local_date);
    const t = byWeek.get(key) ?? { planned: 0, done: 0 };
    t.planned += 1;
    if (d.done) t.done += 1;
    byWeek.set(key, t);
  }
  const perfect = (key: string) => {
    const t = byWeek.get(key);
    return Boolean(t && t.planned >= 2 && t.done >= t.planned);
  };
  let streak = 0;
  // A week still in progress doesn't break the run of perfect weeks before it.
  let cursor = perfect(thisWeek) ? thisWeek : addDays(thisWeek, -7);
  while (perfect(cursor)) {
    streak += 1;
    cursor = addDays(cursor, -7);
  }
  return {
    week: byWeek.get(thisWeek) ?? null,
    perfect_week_streak: streak,
    perfect_weeks: [...byWeek.keys()].filter(perfect).length,
  };
}
