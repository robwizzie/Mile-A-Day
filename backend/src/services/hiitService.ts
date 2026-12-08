import { PostgresService } from "./DbService.js";

// HIIT backup. The phone plans, coaches and learns (`HIITCoach` on iOS); this
// keeps what it recorded so a new phone has the same session count and the
// same next speeds. Nothing is computed here: values are bounds-checked and
// stored. A bad entry is dropped, never a 400, so one odd session can't block
// the rest of a phone's history from being saved.

const db = PostgresService.getInstance();

/** Sessions one sync may carry (the phone keeps its last 40). */
export const HIIT_SYNC_LIMIT = 60;
/** Sessions served back: what the phone keeps. */
export const HIIT_KEPT = 40;

export interface HiitRep {
  mph: number;
  belt_measured: boolean;
  peak_hr: number | null;
  recover_seconds: number | null;
  slow_recovery: boolean;
}

export interface HiitSession {
  id: string;
  started_at: string;
  local_date: string;
  planned_reps: number;
  run_mph: number;
  walk_mph: number;
  max_hr: number | null;
  stopped_early: boolean;
  feel: number | null;
  reps: HiitRep[];
}

export interface HiitProfile {
  run_mph: number | null;
  walk_mph: number | null;
  reps: number | null;
  observed_peak_hr: number | null;
  last_adjustment: string | null;
}

export interface HiitState {
  /** Every session ever saved, not just the ones returned. */
  total_sessions: number;
  /** The latest `HIIT_KEPT`, oldest first. */
  sessions: HiitSession[];
  profile: HiitProfile | null;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const DAY = /^\d{4}-\d{2}-\d{2}$/;
const ADJUSTMENTS = ["first", "faster", "slower", "moreReps", "hold"];

function num(raw: unknown, min: number, max: number): number | null {
  return typeof raw === "number" && Number.isFinite(raw) && raw >= min && raw <= max
    ? raw
    : null;
}

function int(raw: unknown, min: number, max: number): number | null {
  const n = num(raw, min, max);
  return n === null ? null : Math.round(n);
}

function sanitizeRep(raw: any): HiitRep | null {
  const mph = num(raw?.mph, 1, 20);
  if (mph === null) return null;
  return {
    mph,
    belt_measured: raw?.belt_measured === true,
    peak_hr: int(raw?.peak_hr, 40, 230),
    recover_seconds: int(raw?.recover_seconds, 0, 1200),
    slow_recovery: raw?.slow_recovery === true,
  };
}

/** The sessions of a sync body that are worth storing; the rest are dropped. */
export function sanitizeHiitSessions(raw: unknown): HiitSession[] {
  if (!Array.isArray(raw)) return [];
  const out: HiitSession[] = [];
  const seen = new Set<string>();
  const latest = Date.now() + 36 * 3600 * 1000;
  for (const s of raw.slice(0, HIIT_SYNC_LIMIT)) {
    const id = typeof s?.id === "string" && UUID.test(s.id) ? s.id.toLowerCase() : null;
    const started = typeof s?.started_at === "string" ? Date.parse(s.started_at) : NaN;
    const localDate = typeof s?.local_date === "string" && DAY.test(s.local_date) ? s.local_date : null;
    const plannedReps = int(s?.planned_reps, 1, 30);
    const runMph = num(s?.run_mph, 1, 20);
    const walkMph = num(s?.walk_mph, 0.5, 8);
    const reps = Array.isArray(s?.reps)
      ? s.reps.slice(0, 30).map(sanitizeRep).filter((r: HiitRep | null): r is HiitRep => r !== null)
      : [];
    if (
      !id || seen.has(id) || !localDate || plannedReps === null || runMph === null ||
      walkMph === null || reps.length === 0 || !Number.isFinite(started) ||
      started > latest || started < Date.parse("2025-01-01T00:00:00Z")
    ) {
      continue;
    }
    seen.add(id);
    out.push({
      id,
      started_at: new Date(started).toISOString(),
      local_date: localDate,
      planned_reps: plannedReps,
      run_mph: runMph,
      walk_mph: walkMph,
      max_hr: int(s?.max_hr, 80, 230),
      stopped_early: s?.stopped_early === true,
      feel: s?.feel === -1 || s?.feel === 0 || s?.feel === 1 ? s.feel : null,
      reps,
    });
  }
  return out;
}

/** A sync body's profile, or null when it carries nothing usable. */
export function sanitizeHiitProfile(raw: any): HiitProfile | null {
  if (!raw || typeof raw !== "object") return null;
  const profile: HiitProfile = {
    run_mph: num(raw.run_mph, 1, 20),
    walk_mph: num(raw.walk_mph, 0.5, 8),
    reps: int(raw.reps, 1, 30),
    observed_peak_hr: int(raw.observed_peak_hr, 40, 230),
    last_adjustment:
      typeof raw.last_adjustment === "string" && ADJUSTMENTS.includes(raw.last_adjustment)
        ? raw.last_adjustment
        : null,
  };
  return profile.run_mph === null && profile.walk_mph === null && profile.reps === null
    ? null
    : profile;
}

export async function getHiitState(userId: string): Promise<HiitState> {
  const [sessions, totals, profiles] = await Promise.all([
    db.query<HiitSession>(
      `SELECT session_id AS id, started_at, local_date::text AS local_date,
              planned_reps, run_mph, walk_mph, max_hr, stopped_early, feel, reps
         FROM hiit_sessions
        WHERE user_id = $1
        ORDER BY started_at DESC
        LIMIT $2`,
      [userId, HIIT_KEPT],
    ),
    db.query<{ total: number }>(
      `SELECT COUNT(*)::int AS total FROM hiit_sessions WHERE user_id = $1`,
      [userId],
    ),
    db.query<{ profile: HiitProfile }>(
      `SELECT profile FROM hiit_profiles WHERE user_id = $1`,
      [userId],
    ),
  ]);
  return {
    total_sessions: totals[0]?.total ?? 0,
    sessions: sessions.reverse(),
    profile: profiles[0]?.profile ?? null,
  };
}

/**
 * Save what the phone sent and return the account's state. A session already
 * stored is left as it was, except that a "how did it feel" answer given
 * later is filled in. The profile is the phone's latest and replaces the
 * stored one.
 */
export async function syncHiit(
  userId: string,
  sessions: HiitSession[],
  profile: HiitProfile | null,
): Promise<HiitState> {
  if (sessions.length > 0) {
    await db.query(
      `INSERT INTO hiit_sessions
         (user_id, session_id, started_at, local_date, planned_reps, run_mph,
          walk_mph, max_hr, stopped_early, feel, reps)
       SELECT $1, x.id, x.started_at, x.local_date, x.planned_reps, x.run_mph,
              x.walk_mph, x.max_hr, x.stopped_early, x.feel, x.reps
         FROM jsonb_to_recordset($2::jsonb) AS x(
           id uuid, started_at timestamptz, local_date date, planned_reps int,
           run_mph double precision, walk_mph double precision, max_hr int,
           stopped_early boolean, feel smallint, reps jsonb)
       ON CONFLICT (user_id, session_id) DO UPDATE
         SET feel = EXCLUDED.feel, updated_at = NOW()
       WHERE hiit_sessions.feel IS NULL AND EXCLUDED.feel IS NOT NULL`,
      [userId, JSON.stringify(sessions)],
    );
  }
  if (profile) {
    await db.query(
      `INSERT INTO hiit_profiles (user_id, profile) VALUES ($1, $2::jsonb)
       ON CONFLICT (user_id) DO UPDATE
         SET profile = EXCLUDED.profile, updated_at = NOW()`,
      [userId, JSON.stringify(profile)],
    );
  }
  return getHiitState(userId);
}
