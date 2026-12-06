import type { PoolClient } from "pg";
import { randomBytes } from "node:crypto";
import { PostgresService } from "../DbService.js";
import { countedWorkoutSql } from "../mileTime.js";
import { userOffsetMinutesSql } from "../dailyResetTime.js";
import { listShoes } from "../shoeService.js";
import { displayMovingSecondsSql } from "../posts/postSql.js";
import {
  ActualRun,
  AdaptContext,
  BuildContext,
  COACH_RULES_TEXT,
  Day,
  DaySpec,
  Difficulty,
  EngineError,
  FitnessProfile,
  Goal,
  GradeInputs,
  GradeRecord,
  DISTANCE_SOURCES,
  easyPaceProposal,
  withEasyFloor,
  normalizeDerived,
  seriesDecoupling,
  longRunHoldProposal,
  strideProposal,
  targetRpe,
  TARGET_RPE,
  zone2Paces,
  distanceConfidence,
  type DistanceConfidence,
  type DistanceSource,
  OptionIntent,
  PROPOSAL_KINDS,
  PlanSettings,
  ProposalDraft,
  ProposalKind,
  ProposalSource,
  ProposedChange,
  RunHistoryItem,
  SHOE_RUN_TYPES,
  ShoeRunType,
  WALK_MODES,
  WalkMode,
  addDays,
  buildContextFor,
  buildDay,
  checkinProposal,
  checkpointsFor,
  dateRange,
  dayStatus,
  estimateFor,
  formatDuration,
  fatigueSignals,
  focusOf,
  generateDays,
  goalDistanceMi,
  gradeSession,
  gradeSummaryTemplate,
  hardSessionsFor,
  hrBandsFor,
  isIsoDate,
  missedRunProposals,
  normalizeProfile,
  optionsFor,
  paceUpdateProposal,
  pacesFor,
  planWeeks,
  rebuild,
  resolveVdot,
  returnFromBreakProposal,
  shoeRunTypeFor,
  spikeLimit,
  validateChanges,
  validateGoals,
  walkDayProposals,
  weekStart,
  weekdayIndex,
  withRoles,
  primaryGoal,
  secondaryGoal,
  goalEstimate,
  goalAchievement,
  GoalEstimate,
  volumeInfo,
  VolumeInfo,
  EFFORT_TYPES,
  EffortType,
  EffortFeatures,
  Calibration,
  RatedEffort,
  calibrationFrom,
  effortTypeFor,
  effortReason,
  effortFatigueProposal,
  effortProgressionProposal,
  normalizeEffortFeatures,
  progressionSignal,
  rpeLabel,
  servedGuess,
  DAY_KINDS,
  noteSignal,
  noteLighterProposal,
  noteReply,
  weekdayName,
} from "./engine.js";
// Plan-build audit fixes (Nov 29 2026): kept in their own import so the
// learning-loop work can touch the list above without conflicts.
import { experienceFor, nextExperience, speedVdots, chronicLoad, startWeekly, qualityMiles, dayDiff, PLAN_RULE_IDS, type Experience } from "./engine.js";
import { AiStatus, getAiStatus } from "./coachSettings.js";
// Flexible plans (Dec 2 2026, /p/mad-run-plans-flex-contract).
import {
  normalizeSchedule,
  restBank,
  zone2Balance,
  weekBudget,
  dayLimits,
  planHistory,
  flexOptions,
  checkSegmentsOverride,
  SCHEDULE_MODES,
  PATTERN_KINDS,
  AUDIBLE_KINDS,
  MAX_PATTERNS,
  MAX_DAY_NOTES,
  MAX_NOTE_CHARS,
  MAX_BUSY_DAYS,
  type Schedule,
  type ScheduleMode,
  type SchedulePattern,
  type DayNote,
  type PatternKind,
  type RestBank,
  type Zone2Balance,
  type WeekBudget,
  type DayLimits,
  type FlexOption,
  type FlexReadiness,
  type Segment,
} from "./engine.js";

/**
 * Run Plans v2 service — the DB side of `engine.ts`.
 *
 * THE RULE: plan days change only through (a) applying a proposal the user
 * decided (`applyProposal` / `applyAfterRun` → `applyScheduledFor`), (b) undo,
 * (c) the user's own settings edit (`updatePlan`), (d) `applyOverseerChange`
 * (admin, own plan, `confirmed_in_chat`), or (e) materializing NEW future days.
 * Every adaptation — formula, Apple, Anthropic, overseer, the user's Claude —
 * is a `run_plan_proposals` row. Entitlement (Plus) is the caller's job.
 */

const db = PostgresService.getInstance();

export class RunPlanError extends Error {
  constructor(
    public code: string,
    public status: number,
    public extra: Record<string, unknown> = {},
  ) {
    super(code);
  }
}

export const DAYS_AHEAD = 28;
export const UNDO_HOURS = 24;
const MAX_RANGE_DAYS = 120;
const RUN_TYPES_SQL = `('running')`;
const ON_FOOT_SQL = `('running', 'walking', 'hiking')`;

// ─── Rows ─────────────────────────────────────────────────────────────────

export interface PlanRow {
  plan_id: string;
  user_id: string;
  status: string;
  goals: Goal[];
  target_date: string | null;
  runs_per_week: number;
  difficulty: Difficulty;
  walk_mode: WalkMode;
  fixed_walk_days: number[];
  coach_notes: string;
  shoe_assignments: Partial<Record<ShoeRunType, string | null>>;
  start_date: string;
  baseline: Baseline;
  source: string;
  last_open_date: string | null;
  last_nightly_date: string | null;
  created_at: string;
  updated_at: string;
  /** Flexible plans (migration 0116): `{}` on old rows = fixed. Read through `normalizeSchedule`. */
  schedule?: unknown;
}
interface Baseline {
  vdot: number;
  vdot_source: string;
  pace_factor: number;
  experience: FitnessProfile["experience"];
  profile_at: string | null;
  /** Phases restart here after a goal promotion (null/absent = start_date). */
  phase_start?: string | null;
  /** Speed VDOTs from short all-out efforts (interval / rep pace, audit #25). */
  vdot_i?: number | null;
  vdot_r?: number | null;
  /** Week-1 volume and the chronic load it came from, fixed at creation (audit #19). */
  start_weekly_mi?: number | null;
  chronic_weekly_mi?: number | null;
  experience_reason?: string | null;
  /** Hysteresis for the weekly level re-check (audit #2). */
  experience_pending?: { level: Experience; count: number } | null;
  experience_checked_week?: string | null;
  /** Plan-level levers set by an applied proposal (audit W-24). */
  levers?: PlanLevers | null;
}
/** Plan-level levers a proposal can set (`plan_patch.levers`). */
export interface PlanLevers {
  start_weekly_mi?: number | null;
  growth_mi?: number | null;
  hard_sessions?: number | null;
  long_target_mi?: number | null;
}
const PLAN_COLS = `plan_id, user_id, status, goals, target_date::text AS target_date, runs_per_week, difficulty, walk_mode,
  fixed_walk_days, coach_notes, shoe_assignments, start_date::text AS start_date, baseline, source,
  last_open_date::text AS last_open_date, last_nightly_date::text AS last_nightly_date, created_at, updated_at, schedule`;

export async function activePlan(userId: string, client?: PoolClient): Promise<PlanRow | null> {
  const q = `SELECT ${PLAN_COLS} FROM run_plans WHERE user_id = $1 AND status = 'active'`;
  const rows = client ? (await client.query<PlanRow>(q, [userId])).rows : await db.query<PlanRow>(q, [userId]);
  return rows[0] ?? null;
}
async function requirePlan(userId: string): Promise<PlanRow> {
  const p = await activePlan(userId);
  if (!p) throw new RunPlanError("no_plan", 404);
  return p;
}

interface DayRow {
  local_date: string;
  kind: string;
  day: Day;
  note: string | null;
  note_source: string;
  version: number;
  source: string;
}
async function loadDays(planId: string, from: string, to: string, client?: PoolClient): Promise<Map<string, DayRow>> {
  const q = `SELECT local_date::text AS local_date, kind, day, note, note_source, version, source
       FROM run_plan_days WHERE plan_id = $1 AND local_date BETWEEN $2::date AND $3::date ORDER BY local_date`;
  const rows = client ? (await client.query<DayRow>(q, [planId, from, to])).rows : await db.query<DayRow>(q, [planId, from, to]);
  return new Map(rows.map((r) => [r.local_date, { ...r, day: { ...r.day, note: r.note } }]));
}

export async function getProfile(userId: string): Promise<{ profile: FitnessProfile | null; updated_at: string | null }> {
  const rows = await db.query<{ profile: FitnessProfile; updated_at: string }>(
    `SELECT profile, updated_at FROM run_fitness_profiles WHERE user_id = $1`,
    [userId],
  );
  if (!rows[0]) return { profile: null, updated_at: null };
  const asOf = new Date().toISOString().slice(0, 10);
  const evidence = await thresholdEvidencePace(userId, asOf).catch((e) => (console.error("[runPlans] threshold evidence:", e), null));
  return { profile: { ...rows[0].profile, as_of: asOf, threshold_evidence_pace_s: evidence }, updated_at: rows[0].updated_at };
}

/**
 * The fastest pace the runner actually held, in the last 42 days on ANY of
 * their plans, on a zone-4 block (tempo/threshold work, `hr_low` ≥ 160) with
 * an average heart rate within 3 bpm of that block's floor or above it: what
 * a threshold pace really costs them now. Null without such a block.
 */
async function thresholdEvidencePace(userId: string, asOf: string): Promise<number | null> {
  const rows = await db.query<{ inputs: any; day: any }>(
    `SELECT g.inputs, d.day
       FROM run_plan_grades g
       JOIN run_plan_days d ON d.plan_id = g.plan_id AND d.local_date = g.local_date
      WHERE g.user_id = $1 AND g.local_date >= ($2::date - 42) AND g.local_date <= $2::date
        AND d.day->>'kind' IN ('tempo', 'intervals', 'race')`,
    [userId, asOf],
  );
  let best: number | null = null;
  for (const r of rows) {
    const segs = Array.isArray(r.day?.segments) ? r.day.segments : [];
    for (const st of Array.isArray(r.inputs?.segments) ? r.inputs.segments : []) {
      const seg = segs[st?.index];
      const pace = Number(st?.avg_pace_s), hr = Number(st?.avg_hr), floor = Number(seg?.hr_low);
      if (!seg || seg.kind !== "work" || !(floor >= 160) || !(pace > 240 && pace < 1500) || !(hr >= floor - 3)) continue;
      // Long enough to mean something: 5+ minutes of the block.
      if (!(Number(st?.scored_s ?? 0) >= 300 || Number(seg?.distance_mi ?? 0) * pace >= 300)) continue;
      if (best == null || pace < best) best = pace;
    }
  }
  return best;
}

export async function putProfile(userId: string, raw: unknown, today: string): Promise<{ profile: FitnessProfile; updated_at: string; proposals: ServedProposal[] }> {
  const size = JSON.stringify(raw ?? null).length;
  if (size > 32 * 1024) throw new RunPlanError("profile_too_large", 413);
  let profile: FitnessProfile;
  try {
    const { today: _t, ...rest } = (raw ?? {}) as Record<string, unknown>;
    profile = normalizeProfile(rest);
  } catch (e) {
    if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
    throw e;
  }
  const computedAt = typeof profile.computed_at === "string" && !Number.isNaN(Date.parse(profile.computed_at)) ? profile.computed_at : null;
  const rows = await db.query<{ updated_at: string }>(
    `INSERT INTO run_fitness_profiles (user_id, profile, computed_at, updated_at) VALUES ($1, $2::jsonb, $3::timestamptz, now())
     ON CONFLICT (user_id) DO UPDATE SET profile = EXCLUDED.profile, computed_at = EXCLUDED.computed_at, updated_at = now()
     RETURNING updated_at`,
    [userId, JSON.stringify(profile), computedAt],
  );
  // A new fitness estimate (race/test) may move paces: that's a proposal (rule 20).
  let proposals: ServedProposal[] = [];
  const plan = await activePlan(userId);
  if (plan) await recheckExperience(plan, profile, today).catch((e) => console.error("[runPlans] experience recheck:", e));
  if (plan) proposals = await profilePaceProposal(userId, today).catch((e) => (console.error("[runPlans] profile pace proposal:", e), []));
  return { profile, updated_at: rows[0].updated_at, proposals };
}

/** Counted runs (and optionally walks/hikes) in [from, to], with start hour and splits. */
async function loadRuns(userId: string, from: string, to: string, onFoot = false): Promise<ActualRun[]> {
  const rows = await db.query<{
    workout_id: string; local_date: string; workout_type: string; distance: number; total_duration: number; moving_s: number | null; start_hour: number | null;
  }>(
    `SELECT w.workout_id, w.local_date::text AS local_date, w.workout_type, w.distance, w.total_duration,
            ${displayMovingSecondsSql("w")} AS moving_s,
            EXTRACT(HOUR FROM ((w.device_end_date AT TIME ZONE 'UTC') - w.total_duration * INTERVAL '1 second' + w.timezone_offset * INTERVAL '1 minute'))::int AS start_hour
       FROM workouts w
      WHERE w.user_id = $1 AND w.local_date BETWEEN $2::date AND $3::date AND ${countedWorkoutSql("w")}
        AND w.workout_type IN ${onFoot ? ON_FOOT_SQL : RUN_TYPES_SQL}
      ORDER BY w.local_date, w.device_end_date LIMIT 1000`,
    [userId, from, to],
  );
  if (!rows.length) return [];
  const splits = await db.query<{ workout_id: string; split_distance: number | null; split_duration: number; split_pace: number | null }>(
    `SELECT workout_id, split_distance, split_duration, split_pace FROM workout_splits WHERE workout_id = ANY($1) ORDER BY workout_id, split_number`,
    [rows.map((r) => r.workout_id)],
  );
  const by = new Map<string, NonNullable<ActualRun["splits"]>>();
  for (const s of splits) {
    const l = by.get(s.workout_id) ?? [];
    l.push({ distance_mi: s.split_distance != null ? Number(s.split_distance) : null, duration_s: Number(s.split_duration), pace_s: s.split_pace != null ? Number(s.split_pace) : null });
    by.set(s.workout_id, l);
  }
  return rows.map((r) => ({
    workout_id: r.workout_id,
    local_date: r.local_date,
    workout_type: r.workout_type,
    distance_mi: Number(r.distance),
    duration_s: Number(r.total_duration),
    moving_s: r.moving_s != null ? Number(r.moving_s) : null,
    start_hour: r.start_hour,
    splits: by.get(r.workout_id) ?? [],
  }));
}

// ─── Plan context (settings, paces, days) ─────────────────────────────────

export function settingsOf(p: PlanRow): PlanSettings {
  const goals = withRoles(p.goals ?? []);
  return {
    goals,
    target_date: primaryGoal(goals).target_date ?? p.target_date,
    runs_per_week: p.runs_per_week,
    difficulty: p.difficulty,
    walk_mode: p.walk_mode,
    fixed_walk_days: p.fixed_walk_days ?? [],
    start_date: p.baseline.phase_start && p.baseline.phase_start > p.start_date ? p.baseline.phase_start : p.start_date,
    pace_factor: p.baseline.pace_factor ?? 1,
    start_weekly_mi: p.baseline.levers?.start_weekly_mi ?? p.baseline.start_weekly_mi ?? null,
    growth_mi: p.baseline.levers?.growth_mi ?? null,
    hard_sessions: p.baseline.levers?.hard_sessions ?? null,
    long_target_mi: p.baseline.levers?.long_target_mi ?? null,
    schedule: normalizeSchedule(p.schedule),
  };
}

interface PlanContext {
  plan: PlanRow;
  settings: PlanSettings;
  profile: FitnessProfile | null;
  bctx: BuildContext;
  gen: { settings: PlanSettings; profile: FitnessProfile | null; paces: ReturnType<typeof pacesFor>; hr: ReturnType<typeof hrBandsFor> };
}
function contextFor(plan: PlanRow, profile: FitnessProfile | null): PlanContext {
  // Paces are fixed at the plan's VDOT; pace updates move `pace_factor` (applied per day via DaySpec).
  // Easy/long centred on the runner's measured zone 2 pace when it's slower
  // than VDOT's (`zone2Paces`); VDOT and hard paces unchanged.
  const hr = hrBandsFor(profile);
  const paces = zone2Paces(pacesFor(plan.baseline.vdot, plan.baseline.vdot_source as any, 1, { i: plan.baseline.vdot_i, r: plan.baseline.vdot_r }), profile, hr);
  const settings = settingsOf(plan);
  // The plan's level (server-derived, re-checked weekly) wins over the phone's label.
  const gen = { settings, profile: profile ? { ...profile, experience: plan.baseline.experience ?? profile.experience } : profile, paces, hr };
  return { plan, settings, profile, bctx: buildContextFor(gen), gen };
}

/** Insert any missing days through `through` (new days only, never overwrites). */
async function materialize(ctx: PlanContext, today: string, through: string, actual: RunHistoryItem[]): Promise<void> {
  const from = ctx.plan.start_date > today ? ctx.plan.start_date : today;
  const end = ctx.plan.target_date && ctx.plan.target_date < through ? addDays(weekStart(ctx.plan.target_date), 6) : through;
  if (end < from) return;
  const existing = await loadDays(ctx.plan.plan_id, ctx.plan.start_date, end);
  const missingFrom = dateRange(from, end).find((d) => !existing.has(d));
  if (!missingFrom) return;
  const hist: RunHistoryItem[] = [
    ...actual.filter((r) => r.local_date < today),
    ...[...existing.values()].filter((d) => d.local_date >= today && d.day.kind !== "walk").map((d) => ({ local_date: d.local_date, distance_mi: d.day.distance_mi })),
  ];
  const gen = generateDays(ctx.gen, missingFrom, end, hist).filter((d) => !existing.has(d.local_date));
  if (!gen.length) return;
  await insertDays(db, ctx.plan.plan_id, gen, "formula");
}

async function insertDays(c: { query: (q: string, p: unknown[]) => Promise<unknown> }, planId: string, days: { local_date: string; day: Day }[], source: string) {
  for (let i = 0; i < days.length; i += 200) {
    const chunk = days.slice(i, i + 200);
    const vals: unknown[] = [];
    const tuples = chunk.map((d, j) => {
      vals.push(planId, d.local_date, d.day.kind, JSON.stringify(d.day), d.day.note, source);
      const b = j * 6;
      return `($${b + 1}::uuid, $${b + 2}::date, $${b + 3}, $${b + 4}::jsonb, $${b + 5}, $${b + 6})`;
    });
    await c.query(
      `INSERT INTO run_plan_days (plan_id, local_date, kind, day, note, source) VALUES ${tuples.join(", ")}
       ON CONFLICT (plan_id, local_date) DO NOTHING`,
      vals,
    );
  }
}

interface PlanState extends PlanContext {
  today: string;
  dayRows: Map<string, DayRow>;
  days: Map<string, Day>;
  runs: ActualRun[];
  onFoot: ActualRun[];
  steps: Map<string, number>;
  grades: Map<string, GradeRow>;
  pending: ProposalRow[];
  profileRun: RunHistoryItem[];
  /** Post-run RPE by local date (latest rating that day), for the learning rules. */
  efforts: Map<string, { rating: number; run_type: string }>;
  /** Flexible plans only: run miles per local date since the plan's start (the rest bank). */
  runMiles?: Map<string, number>;
}

async function loadState(userId: string, today: string, opts: { plan?: PlanRow; back?: number; ahead?: number } = {}): Promise<PlanState> {
  let plan = opts.plan ?? (await requirePlan(userId));
  const { profile, updated_at: profileAt } = await getProfile(userId);
  // Plans made before Nov 29 2026 re-anchored every future week to the live
  // 4-week mean (audit #19): fix their week-1 volume once, from today's data.
  if (plan.baseline.start_weekly_mi == null) plan = await fillBaseline(plan, profile, today);
  const ctx = contextFor(plan, profile);
  const back = opts.back ?? 35;
  const ahead = opts.ahead ?? DAYS_AHEAD;
  // At least 60 days (spike guard / fatigue history), and the whole served window.
  const runs = await loadRuns(userId, addDays(today, -Math.max(60, back)), addDays(today, ahead));
  const profileRun = profileHistory(profile, profileAt, today);
  await materialize(ctx, today, addDays(today, ahead), [...runs, ...profileRun]);
  const [dayRows, onFoot, stepRows, grades, pending, effortRows] = await Promise.all([
    loadDays(plan.plan_id, addDays(today, -back), addDays(today, ahead + 7)),
    loadRuns(userId, addDays(today, -back), today, true),
    db.query<{ local_date: string; steps: number }>(`SELECT local_date::text AS local_date, steps FROM daily_steps WHERE user_id = $1 AND local_date BETWEEN $2::date AND $3::date`, [userId, addDays(today, -back), today]),
    loadGrades(plan.plan_id, addDays(today, -back), today),
    listProposalRows(plan.plan_id, ["pending", "scheduled"]),
    db.query<{ local_date: string; user_rating: number; run_type: string }>(
      `SELECT local_date::text AS local_date, user_rating, run_type FROM run_effort_ratings
        WHERE user_id = $1 AND user_rating IS NOT NULL AND local_date BETWEEN $2::date AND $3::date ORDER BY rated_at ASC`,
      [userId, addDays(today, -back), today],
    ),
  ]);
  const days = new Map([...dayRows].map(([k, v]) => [k, v.day]));
  const efforts = new Map(effortRows.map((r) => [r.local_date, { rating: r.user_rating, run_type: r.run_type }]));
  const runMiles = ctx.settings.schedule?.mode === "flexible" ? await runMilesSince(userId, plan.start_date, today) : undefined;
  return { ...ctx, today, dayRows, days, runs, onFoot, steps: new Map(stepRows.map((r) => [r.local_date, r.steps])), grades, pending, profileRun, efforts, runMiles };
}

/** Counted running miles per local date in [from, to] (the rest bank walks every day since the plan's start). */
async function runMilesSince(userId: string, from: string, to: string): Promise<Map<string, number>> {
  if (from > to) return new Map();
  const rows = await db.query<{ local_date: string; mi: number }>(
    `SELECT w.local_date::text AS local_date, SUM(w.distance)::float AS mi FROM workouts w
      WHERE w.user_id = $1 AND w.local_date BETWEEN $2::date AND $3::date AND ${countedWorkoutSql("w")} AND w.workout_type IN ${RUN_TYPES_SQL}
      GROUP BY w.local_date`,
    [userId, from, to],
  );
  return new Map(rows.map((r) => [r.local_date, Number(r.mi)]));
}

async function fillBaseline(plan: PlanRow, profile: FitnessProfile | null, today: string): Promise<PlanRow> {
  const exp = experienceFor(profile, today);
  const level = plan.baseline.experience && plan.baseline.experience !== "novice" ? plan.baseline.experience : exp.level;
  const s = { ...settingsOf(plan), start_weekly_mi: null };
  const patch: Partial<Baseline> = {
    start_weekly_mi: startWeekly(s, profile),
    chronic_weekly_mi: chronicLoad(profile),
    experience: level,
    experience_reason: level === exp.level ? exp.reason : `${level}: set when the plan was made`,
    experience_checked_week: weekStart(today),
  };
  await db.query(`UPDATE run_plans SET baseline = baseline || $2::jsonb WHERE plan_id = $1`, [plan.plan_id, JSON.stringify(patch)]);
  return { ...plan, baseline: { ...plan.baseline, ...patch } };
}

/**
 * Weekly level re-check (audit #2): after a profile upload, once per plan
 * week. An upgrade needs 2 qualifying checks in a row (hysteresis); it never
 * downgrades here. Changes are logged in the plan history.
 */
async function recheckExperience(plan: PlanRow, profile: FitnessProfile, today: string): Promise<void> {
  const week = weekStart(today);
  if (plan.baseline.experience_checked_week === week) return;
  const derived = experienceFor(profile, today);
  const next = nextExperience(plan.baseline.experience ?? null, derived.level, plan.baseline.experience_pending ?? null);
  const patch: Partial<Baseline> = { experience_checked_week: week, experience_pending: next.pending, ...(next.changed ? { experience: next.level, experience_reason: derived.reason } : {}) };
  await inTransaction(async (client) => {
    await client.query(`UPDATE run_plans SET baseline = baseline || $2::jsonb WHERE plan_id = $1`, [plan.plan_id, JSON.stringify(patch)]);
    if (next.changed && plan.baseline.experience !== next.level)
      await history(client, plan.plan_id, plan.user_id, "experience_changed", "formula", null, `Training level: ${plan.baseline.experience ?? "unset"} → ${next.level} (${derived.reason})`, [], { from: plan.baseline.experience ?? null, to: next.level, reason: derived.reason });
  });
}

/**
 * The phone's "longest run in the last 30 days" (HealthKit) as one history
 * point the day before the upload, so the spike guard has a reference even
 * when the server lacks those workouts. Ignored once it's 30+ days old.
 */
function profileHistory(profile: FitnessProfile | null, updatedAt: string | Date | null, today: string): RunHistoryItem[] {
  const mi = profile?.longest_run_30d_mi;
  if (!mi || !updatedAt) return [];
  const d = addDays(new Date(updatedAt).toISOString().slice(0, 10), -1);
  return d >= addDays(today, -30) && d < today ? [{ local_date: d, distance_mi: mi }] : [];
}

function adaptContext(st: PlanState): AdaptContext {
  const pendingDates = new Set<string>();
  for (const p of st.pending) for (const c of p.changes) pendingDates.add(c.local_date);
  // Dates only PACE proposals hold: a safety draft may take them and supersede the pace proposal (#22).
  const hardHeld = new Set<string>();
  for (const p of st.pending) if (!PACE_KINDS.has(p.kind)) for (const c of p.changes) hardHeld.add(c.local_date);
  const pacePendingDates = new Set([...pendingDates].filter((d) => !hardHeld.has(d)));
  return {
    today: st.today,
    days: st.days,
    actual: [...st.runs.filter((r) => r.local_date < st.today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...st.profileRun],
    settings: st.settings,
    bctx: st.bctx,
    // The profile with the PLAN's level (validator hard-count check).
    profile: st.gen.profile,
    runs: st.runs,
    grades: [...st.grades.values()].map((g) => gradeRecord(g, st)),
    pendingDates,
    pacePendingDates,
  };
}

/** Proposals a safety draft (fatigue, overdoing it) supersedes on the days it needs. */
const PACE_KINDS = new Set(["pace_update", "effort_progression"]);
const SAFETY_KINDS = new Set(["walk_day_needed", "effort_fatigue", "return_from_break"]);

// ─── Served shapes ────────────────────────────────────────────────────────

export type ServedGoal = Goal & { current_s: number | null; role: Goal["role"]; target_date: string | null; estimate: GoalEstimate };
export interface ServedPlan {
  plan_id: string;
  status: string;
  goals: ServedGoal[];
  target_date: string | null;
  runs_per_week: number;
  difficulty: number;
  walk_mode: WalkMode;
  fixed_walk_days: number[];
  coach_notes: string;
  shoe_assignments: Record<ShoeRunType | "walk", string | null>;
  hard_sessions_per_week: number;
  /** Additive (Nov 29 2026): the plan's training level and why. */
  experience: string | null;
  experience_reason: string | null;
  volume: VolumeInfo;
  start_date: string;
  week_index: number;
  phase: string;
  weekly_target_mi: number;
  checkpoints: ReturnType<typeof checkpointsFor>;
  created_at: string;
  updated_at: string;
  /** Additive (Dec 2 2026, flexible plans). Old plans: "fixed", no busy days, no patterns. */
  schedule_mode: ScheduleMode;
  busy_days: number[];
  patterns: SchedulePattern[];
  /** One-off notes, today onward. */
  day_notes: DayNote[];
  /** Flexible plans only (null on fixed). */
  rest_bank: RestBank | null;
  zone2: Zone2Balance;
  /** Flexible plans only (null on fixed). */
  week_budget: WeekBudget | null;
}
/** Goals with roles, dates and estimates (achievement checked against `runs` since the phase start). */
function serveGoals(ctx: PlanContext, today: string, runs: ActualRun[] | null): ServedGoal[] {
  const vdot = ctx.gen.paces.vdot / (ctx.plan.baseline.pace_factor ?? 1);
  const easy = Math.round((ctx.gen.paces.easy_s[0] + ctx.gen.paces.easy_s[1]) / 2);
  return ctx.settings.goals.map((g, i) => {
    const achieved = runs && g.role ? goalAchievement(g, runs, ctx.profile, ctx.settings.start_date) : null;
    return {
      ...g,
      role: g.role ?? null,
      target_date: g.target_date ?? null,
      current_s: g.type === "distance_time" ? estimateFor(vdot, goalDistanceMi(g) ?? 3.10686) : null,
      estimate: goalEstimate(g, i, { vdot, profile: ctx.profile, today, easy_pace_s: easy, achieved, gen: ctx.gen }),
    };
  });
}

/** Zone 2 seconds per date from the grades' derived `time_in_zone_s[1]` (null when not measured). */
function zone2Seconds(grades: Map<string, GradeRow>): Map<string, number | null> {
  const out = new Map<string, number | null>();
  for (const [d, g] of grades) {
    const z = g.inputs?.derived?.time_in_zone_s;
    out.set(d, Array.isArray(z) && Number.isFinite(Number(z[1])) ? Number(z[1]) : null);
  }
  return out;
}
const easyPaceOf = (ctx: PlanContext) => Math.round((ctx.gen.paces.easy_s[0] + ctx.gen.paces.easy_s[1]) / 2);
/** The flexible-plan read fields: rest bank, zone 2 balance and week budget, all derived at read. */
function scheduleFields(ctx: PlanContext & { runs?: ActualRun[]; days?: Map<string, Day>; grades?: Map<string, GradeRow>; runMiles?: Map<string, number> }, today: string) {
  const sch = ctx.settings.schedule ?? normalizeSchedule(null);
  const flexible = sch.mode === "flexible";
  const days = ctx.days ?? new Map<string, Day>();
  const runs = ctx.runs ?? [];
  return {
    schedule_mode: sch.mode,
    busy_days: sch.busy_days,
    patterns: sch.patterns,
    day_notes: sch.day_notes.filter((n) => n.local_date >= today),
    rest_bank: flexible ? restBank(ctx.settings.runs_per_week, ctx.plan.start_date, today, ctx.runMiles ?? new Map()) : null,
    zone2: zone2Balance(today, days, runs, zone2Seconds(ctx.grades ?? new Map()), easyPaceOf(ctx)),
    week_budget: flexible ? weekBudget(today, days, runs) : null,
  };
}

function servePlan(ctx: PlanContext & { runs?: ActualRun[]; days?: Map<string, Day>; grades?: Map<string, GradeRow>; runMiles?: Map<string, number> }, today: string): ServedPlan {
  const p = ctx.plan;
  const w = Math.max(0, Math.floor((Date.parse(weekStart(today)) - Date.parse(weekStart(ctx.settings.start_date))) / (7 * 86_400_000)));
  const weeks = planWeeks(ctx.settings, ctx.gen.profile, ctx.gen.paces, w + 1);
  const wk = weeks[Math.min(w, weeks.length - 1)];
  const goals = serveGoals(ctx, today, ctx.runs ?? null);
  return {
    plan_id: p.plan_id,
    status: p.status,
    goals,
    target_date: ctx.settings.target_date,
    runs_per_week: p.runs_per_week,
    difficulty: p.difficulty,
    walk_mode: p.walk_mode,
    fixed_walk_days: p.fixed_walk_days ?? [],
    coach_notes: p.coach_notes,
    // Walk days never get a shoe: `walk` is always served null (old decoders keep the key).
    shoe_assignments: { ...(Object.fromEntries(SHOE_RUN_TYPES.map((t) => [t, p.shoe_assignments?.[t] ?? null])) as Record<ShoeRunType, string | null>), walk: null },
    hard_sessions_per_week: wk?.hard ?? hardSessionsFor(p.runs_per_week, ctx.gen.profile?.experience ?? null, ctx.settings.goals),
    experience: p.baseline.experience ?? ctx.gen.profile?.experience ?? null,
    experience_reason: p.baseline.experience_reason ?? null,
    volume: volumeInfo(ctx.gen, w),
    start_date: p.start_date,
    week_index: w,
    phase: wk?.phase ?? "rolling",
    weekly_target_mi: wk?.volume_mi ?? 0,
    checkpoints: checkpointsFor(goals.map((g) => g.estimate)),
    created_at: p.created_at,
    updated_at: p.updated_at,
    ...scheduleFields(ctx, today),
  };
}

interface ShoeInfo { shoe_id: string; name: string; brand: string | null }
/** Shoes are owner-only and read only through shoeService. */
async function shoesFor(userId: string, ids: string[]): Promise<Map<string, ShoeInfo>> {
  if (!ids.length) return new Map();
  const want = new Set(ids);
  const rows = (await listShoes(userId)).filter((s) => want.has(s.shoe_id) && !s.retired_at);
  return new Map(rows.map((r) => [r.shoe_id, { shoe_id: r.shoe_id, name: r.name, brand: r.brand }]));
}

export interface ServedGrade {
  /** `on_target` / `consistency` are null when there was nothing to judge them by (Nov 29 2026). */
  score: number; completion: number; on_target: number | null; consistency: number | null; source: string;
  summary: string | null; summary_source: string; workout_id: string | null; graded_at: string;
  /** Additive (Nov 28 2026): how sure the run's distance is ("low" = phone-only indoors; its pace isn't learned from). */
  distance_confidence: DistanceConfidence;
  /** Additive (Nov 29 2026): stride pace vs target − 1, and speed/HR decoupling %, when measured. */
  stride_delta: number | null;
  decoupling_pct: number | null;
}

function serveGrade(r: GradeRow): ServedGrade {
  return {
    score: r.score, completion: r.completion, on_target: r.on_target, consistency: r.consistency, source: r.source,
    summary: r.summary, summary_source: r.summary_source, workout_id: r.workout_id, graded_at: r.graded_at,
    distance_confidence: distanceConfidence(r.inputs?.distance_source),
    stride_delta: r.inputs?.stride_delta ?? null,
    decoupling_pct: r.inputs?.decoupling_pct ?? null,
  };
}
export interface ServedDay extends Omit<Day, "spec"> {
  local_date: string;
  weekday: number;
  note_source: string;
  shoe: ShoeInfo | null;
  status: string;
  completed: { workout_ids: string[]; distance_mi: number; duration_s: number; avg_pace_s: number | null } | null;
  grade: ServedGrade | null;
  pending_proposal_ids: string[];
  version: number;
  spec: DaySpec;
  /** Additive (Dec 2 2026): mid-run change limits, on days dated today or later. */
  limits?: DayLimits;
}
async function serveDays(st: PlanState, from: string, to: string): Promise<ServedDay[]> {
  const shoeIds = Object.values(st.plan.shoe_assignments ?? {}).filter((x): x is string => typeof x === "string");
  const shoes = await shoesFor(st.plan.user_id, shoeIds);
  const out: ServedDay[] = [];
  const hist = to >= st.today ? planHistory(adaptContext(st)) : [];
  for (const d of dateRange(from, to)) {
    const row = st.dayRows.get(d);
    if (!row) continue;
    const runs = st.runs.filter((r) => r.local_date === d);
    const foot = st.onFoot.filter((r) => r.local_date === d).reduce((a, r) => a + r.distance_mi, 0);
    let status = dayStatus(row.day, d, st.today, runs, foot);
    if (row.day.kind === "walk" && status !== "walk_done" && (st.steps.get(d) ?? 0) >= 10000) status = "walk_done";
    const miles = runs.reduce((a, r) => a + r.distance_mi, 0);
    const secs = runs.reduce((a, r) => a + (r.moving_s ?? r.duration_s), 0);
    const g = st.grades.get(d);
    const shoeType = shoeRunTypeFor(row.day.kind);
    const shoeId = shoeType ? st.plan.shoe_assignments?.[shoeType] ?? null : null;
    out.push({
      // Days stored before zone 2 had a floor get it here (read-only).
      ...withEasyFloor(row.day, st.bctx.hr, { recovery: Boolean(st.days.get(addDays(d, -1))?.is_hard) }),
      local_date: d,
      weekday: weekdayIndex(d),
      note: row.note,
      note_source: row.note_source,
      shoe: shoeId ? shoes.get(shoeId) ?? null : null,
      status,
      completed: runs.length ? { workout_ids: runs.map((r) => r.workout_id), distance_mi: Math.round(miles * 100) / 100, duration_s: Math.round(secs), avg_pace_s: miles > 0 ? Math.round(secs / miles) : null } : null,
      grade: g ? serveGrade(g) : null,
      pending_proposal_ids: st.pending.filter((p) => p.changes.some((c) => c.local_date === d)).map((p) => p.id),
      version: row.version,
      ...(d >= st.today ? { limits: dayLimits(d, st.days, hist) } : {}),
    });
  }
  return out;
}

// ─── Proposals ────────────────────────────────────────────────────────────

/** Plan-level part of a proposal; `prev` restores it on undo. */
interface PlanPatch {
  pace_factor?: number;
  vdot?: number;
  vdot_i?: number | null;
  vdot_r?: number | null;
  goals?: Goal[];
  target_date?: string | null;
  phase_start?: string | null;
  /** Plan-level levers (audit W-24): persist past the proposal window, undo restores `prev.levers`. */
  levers?: PlanLevers | null;
  /** Rebuild upcoming days with the runner's CURRENT zones and paces. */
  zone_refresh?: boolean | null;
  prev?: { pace_factor?: number; vdot?: number; vdot_i?: number | null; vdot_r?: number | null; goals?: Goal[]; target_date?: string | null; phase_start?: string | null; levers?: PlanLevers | null };
}
/** A proposal's cited evidence, checked against the plan's own numbers (audit W-25). */
export interface Evidence {
  metric: string;
  value: number;
  from: string;
  /** true = matches the context within 1%; false = it doesn't; null = metric unknown here. */
  verified?: boolean | null;
  actual?: number | null;
}
/** Default rule ids by kind, for proposals that cite none. */
const RULE_IDS_BY_KIND: Partial<Record<ProposalKind, string[]>> = {
  pace_update: ["20"],
  return_from_break: ["13"],
  missed_run: ["10", "11", "12"],
  walk_day_earned: ["3", "21"],
  walk_day_needed: ["21"],
  checkin: ["20"],
  goal_promotion: ["goals"],
  effort_fatigue: ["rpe", "21"],
  effort_progression: ["rpe", "20"],
  flex_pick: ["b2b", "spike", "11"],
};
interface StoredChange {
  local_date: string;
  before: Day | null;
  after: Day;
  before_version: number | null;
}
interface ProposalRow {
  id: string;
  plan_id: string;
  user_id: string;
  source: ProposalSource;
  kind: ProposalKind;
  status: string;
  title: string;
  reason: string;
  goal_impact: ProposalDraft["goal_impact"];
  changes: StoredChange[];
  checks: Record<string, unknown> & { plan_patch?: PlanPatch | null };
  first_date: string;
  apply_after_date: string | null;
  created_at: string;
  decided_at: string | null;
  applied_at: string | null;
  undo_until: string | null;
  ai_call_id: string | null;
}
const PROPOSAL_COLS = `id, plan_id, user_id, source, kind, status, title, reason, goal_impact, changes, checks,
  first_date::text AS first_date, apply_after_date::text AS apply_after_date, created_at, decided_at, applied_at, undo_until, ai_call_id`;

async function listProposalRows(planId: string, statuses: string[] | null, limit = 200): Promise<ProposalRow[]> {
  return db.query<ProposalRow>(
    `SELECT ${PROPOSAL_COLS} FROM run_plan_proposals WHERE plan_id = $1 AND ($2::text[] IS NULL OR status = ANY($2)) ORDER BY created_at DESC LIMIT $3`,
    [planId, statuses, limit],
  );
}

export interface ServedProposal {
  id: string;
  plan_id: string;
  source: string;
  kind: string;
  status: string;
  title: string;
  reason: string;
  goal_impact: ProposalDraft["goal_impact"];
  changes: { local_date: string; before: Omit<Day, "spec"> & { spec: DaySpec } | null; after: Omit<Day, "spec"> & { spec: DaySpec }; before_version: number | null }[];
  checks: Record<string, unknown>;
  plan_patch: { pace_factor?: number; vdot?: number; goals?: Goal[]; target_date?: string | null; levers?: PlanLevers | null; zone_refresh?: boolean | null } | null;
  /** Additive (Nov 29 2026): the rules this proposal applies and the numbers it cites (each checked). */
  rule_ids: string[];
  evidence: Evidence[];
  affects_next_run: boolean;
  first_date: string;
  created_at: string;
  decided_at: string | null;
  applied_at: string | null;
  undo_until: string | null;
  apply_after_date: string | null;
}
function serveProposal(p: ProposalRow, nextRunDate: string | null = null): ServedProposal {
  const { plan_patch, dropped_days: _dropped, ...checks } = p.checks ?? {};
  return {
    id: p.id,
    plan_id: p.plan_id,
    source: p.source,
    kind: p.kind,
    status: p.status,
    title: p.title,
    reason: p.reason,
    goal_impact: p.goal_impact ?? null,
    changes: p.changes,
    checks,
    plan_patch: plan_patch
      ? {
          pace_factor: plan_patch.pace_factor,
          vdot: plan_patch.vdot,
          ...(plan_patch.goals ? { goals: plan_patch.goals, target_date: plan_patch.target_date ?? null } : {}),
          ...(plan_patch.levers ? { levers: plan_patch.levers } : {}),
          ...(plan_patch.zone_refresh ? { zone_refresh: true } : {}),
        }
      : null,
    rule_ids: Array.isArray((checks as any).rule_ids) ? (checks as any).rule_ids : RULE_IDS_BY_KIND[p.kind] ?? [],
    evidence: Array.isArray((checks as any).evidence) ? (checks as any).evidence : [],
    affects_next_run: nextRunDate != null && p.changes.some((c) => c.local_date === nextRunDate),
    first_date: p.first_date,
    created_at: p.created_at,
    decided_at: p.decided_at,
    applied_at: p.applied_at,
    undo_until: p.undo_until,
    apply_after_date: p.apply_after_date,
  };
}

/** The next planned run on or after today that isn't done yet. */
function nextRunDate(st: PlanState): string | null {
  for (const d of dateRange(st.today, addDays(st.today, DAYS_AHEAD))) {
    const day = st.days.get(d);
    if (!day || day.kind === "walk") continue;
    const runs = st.runs.filter((r) => r.local_date === d);
    if (dayStatus(day, d, st.today, runs, 0) === "done") continue;
    return d;
  }
  return null;
}

async function history(c: { query: (q: string, p: unknown[]) => Promise<unknown> }, planId: string, userId: string, event: string, source: string | null, proposalId: string | null, summary: string, dates: string[], detail: unknown = null) {
  await c.query(
    `INSERT INTO run_plan_history (plan_id, user_id, event, source, proposal_id, summary, dates, detail) VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb, $8::jsonb)`,
    [planId, userId, event, source, proposalId, summary.slice(0, 500), JSON.stringify(dates), detail == null ? null : JSON.stringify(detail)],
  );
}

async function inTransaction<T>(fn: (client: PoolClient) => Promise<T>): Promise<T> {
  const client = await db.getClient();
  const onError = (e: unknown) => console.error("[runPlans] client error:", e);
  client.on("error", onError);
  try {
    await client.query("BEGIN");
    const out = await fn(client);
    await client.query("COMMIT");
    return out;
  } catch (e) {
    await client.query("ROLLBACK").catch(() => {});
    throw e;
  } finally {
    client.off("error", onError);
    client.release();
  }
}

export interface ProposalInput {
  source: ProposalSource;
  kind: ProposalKind;
  title: string;
  reason: string;
  goal_impact?: ProposalDraft["goal_impact"];
  /** Either full Days (engine-built) or DaySpecs (model/user intent; rebuilt here). */
  changes: { local_date: string; after?: Day; spec?: DaySpec }[];
  deviation_reason?: string | null;
  dedupe_key?: string | null;
  plan_patch?: PlanPatch | null;
  ai_call_id?: string | null;
  created_by?: string | null;
  /** goal_promotion only: changes may add days the plan doesn't have yet (after a dated primary's race week). */
  allow_new_days?: boolean;
  /** Rule ids from PLAN_RULES this proposal applies (unknown ids are dropped and reported). */
  rule_ids?: unknown;
  /** Numbers it cites: [{metric, value, from}], checked against the plan's context. */
  evidence?: unknown;
  /** Server-built proposals only: extra keys stored in `checks` (e.g. `flex` for a flex_pick). */
  extra_checks?: Record<string, unknown> | null;
}

/** Lever ranges (plan_patch.levers). */
function cleanLevers(raw: unknown): PlanLevers | null {
  if (raw == null) return null;
  if (typeof raw !== "object" || Array.isArray(raw)) throw new RunPlanError("invalid_plan_patch", 400, { field: "levers" });
  const r = raw as Record<string, unknown>;
  const n = (k: string, lo: number, hi: number) => {
    const v = r[k];
    if (v === undefined || v === null) return undefined;
    const x = Number(v);
    if (!Number.isFinite(x) || x < lo || x > hi) throw new RunPlanError("invalid_plan_patch", 400, { field: k, range: [lo, hi] });
    return Math.round(x * 100) / 100;
  };
  const out: PlanLevers = {};
  const sw = n("start_weekly_mi", 1, 100), g = n("growth_mi", 0, 3), h = n("hard_sessions", 0, 3), l = n("long_target_mi", 1, 25);
  if (sw !== undefined) out.start_weekly_mi = sw;
  if (g !== undefined) out.growth_mi = g;
  if (h !== undefined) out.hard_sessions = Math.round(h);
  if (l !== undefined) out.long_target_mi = l;
  if (!Object.keys(out).length) throw new RunPlanError("invalid_plan_patch", 400, { field: "levers", reason: "no lever set" });
  return out;
}

/** The plan's own numbers a proposal may cite as evidence. */
function evidenceMetrics(st: PlanState): Record<string, number | null> {
  const p = st.profile;
  const w = Math.max(0, Math.floor(dayDiff(weekStart(st.settings.start_date), weekStart(st.today)) / 7));
  const wk = planWeeks(st.settings, st.gen.profile, st.gen.paces, w + 1)[w];
  return {
    weekly_miles_4w: p?.weekly_miles_4w ?? null,
    chronic_weekly_mi: chronicLoad(p),
    longest_run_30d_mi: p?.longest_run_30d_mi ?? null,
    longest_run_mi: p?.longest_run_mi ?? null,
    lifetime_miles: p?.lifetime_miles ?? null,
    resting_hr: p?.resting_hr ?? null,
    max_hr: p?.max_hr ?? null,
    zone2_pace_s: p?.zone2_pace_s ?? null,
    zone2_hr: p?.zone2_hr ?? null,
    easy_ceiling: st.gen.hr.easy_ceiling,
    easy_floor: st.gen.hr.easy_floor ?? null,
    vdot: st.gen.paces.vdot,
    easy_pace_s: Math.round((st.gen.paces.easy_s[0] + st.gen.paces.easy_s[1]) / 2),
    threshold_pace_s: st.gen.paces.threshold_s,
    interval_pace_s: st.gen.paces.interval_s,
    weekly_target_mi: wk?.volume_mi ?? null,
    hard_sessions_per_week: wk?.hard ?? null,
  };
}
function checkEvidence(st: PlanState, raw: unknown): { evidence: Evidence[]; flags: string[] } {
  if (raw == null) return { evidence: [], flags: [] };
  if (!Array.isArray(raw) || raw.length > 12) throw new RunPlanError("invalid_evidence", 400);
  const m = evidenceMetrics(st);
  const flags: string[] = [];
  const evidence = raw.map((e: any) => {
    const metric = typeof e?.metric === "string" ? e.metric.slice(0, 40) : "";
    const value = Number(e?.value);
    if (!metric || !Number.isFinite(value)) throw new RunPlanError("invalid_evidence", 400);
    const actual = metric in m ? m[metric] : undefined;
    const verified = actual == null ? null : Math.abs(value - actual) <= Math.max(0.01 * Math.abs(actual), 0.05);
    if (verified === false) flags.push(`${metric}: cited ${value}, the plan has ${actual}`);
    return { metric, value, from: typeof e?.from === "string" ? e.from.slice(0, 60) : "", verified, actual: actual ?? null } as Evidence;
  });
  return { evidence, flags };
}
function cleanRuleIds(raw: unknown, kind: ProposalKind): { ids: string[]; unknown: string[] } {
  if (raw == null) return { ids: RULE_IDS_BY_KIND[kind] ?? [], unknown: [] };
  if (!Array.isArray(raw) || raw.length > 12) throw new RunPlanError("invalid_rule_ids", 400);
  const ids = raw.map((x) => String(x).slice(0, 12));
  return { ids: ids.filter((x) => PLAN_RULE_IDS.has(x)), unknown: ids.filter((x) => !PLAN_RULE_IDS.has(x)) };
}
/**
 * The days a lever or zone-refresh patch changes (audit W-24): the next 4
 * weeks regenerated with the new settings (levers), or rebuilt from their
 * own specs with the current zones and paces (zone refresh); only days that
 * actually differ, never past days.
 */
function patchChanges(st: PlanState, patch: PlanPatch): { local_date: string; after: Day }[] {
  const to = addDays(st.today, 27);
  const out: { local_date: string; after: Day }[] = [];
  if (patch.levers) {
    const settings: PlanSettings = { ...st.settings, ...Object.fromEntries(Object.entries(patch.levers).filter(([, v]) => v != null)) } as PlanSettings;
    const gen = { ...st.gen, settings };
    const hist = [...st.runs.filter((r) => r.local_date < st.today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...st.profileRun];
    for (const g of generateDays(gen, st.today, to, hist)) {
      const cur = st.days.get(g.local_date);
      if (!cur || g.local_date < st.today) continue;
      if (cur.kind !== g.day.kind || Math.abs(cur.distance_mi - g.day.distance_mi) > 0.01) out.push({ local_date: g.local_date, after: g.day });
    }
  }
  if (patch.zone_refresh) {
    for (const d of dateRange(st.today, to)) {
      const cur = st.days.get(d);
      if (!cur || cur.kind === "walk" || out.some((o) => o.local_date === d)) continue;
      const after = rebuild(cur, {}, st.bctx);
      if (JSON.stringify(after.segments) !== JSON.stringify(cur.segments)) out.push({ local_date: d, after });
    }
  }
  return out.slice(0, 31);
}

/** Validate + store a PENDING proposal. Never touches plan days. */
async function createProposalInState(st: PlanState, input: ProposalInput): Promise<ServedProposal | null> {
  // A lever / zone-refresh patch with no days: the server works out the days.
  if (input.plan_patch && (input.plan_patch.levers || input.plan_patch.zone_refresh)) {
    const levers = input.plan_patch.levers ? cleanLevers(input.plan_patch.levers) : null;
    input = { ...input, plan_patch: { ...input.plan_patch, levers, prev: { ...(input.plan_patch.prev ?? {}), levers: st.plan.baseline.levers ?? null } } };
    if (!input.changes.length) {
      const auto = patchChanges(st, input.plan_patch!);
      if (!auto.length) throw new RunPlanError("no_change", 400, { reason: "the patch changes no upcoming day" });
      input = { ...input, changes: auto };
    }
  }
  if (!input.changes.length || input.changes.length > 31) throw new RunPlanError("invalid_day_spec", 400, { reason: "changes must have 1–31 entries" });
  const rules = cleanRuleIds(input.rule_ids, input.kind);
  const ev = checkEvidence(st, input.evidence);
  const seen = new Set<string>();
  const changes: ProposedChange[] = input.changes.map((c) => {
    if (!isIsoDate(c.local_date)) throw new RunPlanError("invalid_day_spec", 400, { field: "local_date" });
    if (seen.has(c.local_date)) throw new RunPlanError("invalid_day_spec", 400, { reason: "duplicate date" });
    seen.add(c.local_date);
    if (c.local_date < st.today) throw new RunPlanError("past_date", 400, { local_date: c.local_date });
    const cur = st.days.get(c.local_date);
    if (!cur && !(input.allow_new_days && c.after)) throw new RunPlanError("date_outside_plan", 400, { local_date: c.local_date });
    if (c.after) return { local_date: c.local_date, after: c.after };
    if (!cur) throw new RunPlanError("date_outside_plan", 400, { local_date: c.local_date });
    try {
      return { local_date: c.local_date, after: buildDay(c.spec!, st.bctx, { phase: cur.phase, week_index: cur.week_index, flex: cur.flex && c.spec!.kind !== "walk" ? cur.flex : cur.flex }) };
    } catch (e) {
      if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
      throw e;
    }
  });
  const v = validateChanges(adaptContext(st), changes);
  if (!v.ok) throw new RunPlanError("hard_rule_violation", 422, { violations: v.violations });
  const reason = input.deviation_reason?.trim() || null;
  if (v.deviations.length && !reason) throw new RunPlanError("deviation_reason_required", 422, { deviations: v.deviations });
  const stored: StoredChange[] = changes
    .sort((a, b) => a.local_date.localeCompare(b.local_date))
    .map((c) => ({ local_date: c.local_date, before: st.days.get(c.local_date) ?? null, after: c.after, before_version: st.dayRows.get(c.local_date)?.version ?? null }));
  const checks = {
    ...v.checks,
    deviation_reason: v.deviations.length ? reason : null,
    plan_patch: input.plan_patch ?? null,
    rule_ids: rules.ids,
    ...(rules.unknown.length ? { unknown_rule_ids: rules.unknown } : {}),
    evidence: ev.evidence,
    ...(ev.flags.length ? { evidence_flags: ev.flags } : {}),
    ...(input.extra_checks ?? {}),
  };
  const dates = stored.map((c) => c.local_date);
  return inTransaction(async (client) => {
    const ins = await client.query<ProposalRow>(
      `INSERT INTO run_plan_proposals (plan_id, user_id, source, kind, title, reason, goal_impact, changes, checks, first_date, dedupe_key, ai_call_id, created_by)
       VALUES ($1, $2, $3, $4, $5, $6, $7::jsonb, $8::jsonb, $9::jsonb, $10::date, $11, $12, $13)
       ON CONFLICT (plan_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING
       RETURNING ${PROPOSAL_COLS}`,
      [st.plan.plan_id, st.plan.user_id, input.source, input.kind, input.title.slice(0, 200), input.reason.slice(0, 600), input.goal_impact ? JSON.stringify(input.goal_impact) : null, JSON.stringify(stored), JSON.stringify(checks), dates[0], input.dedupe_key ?? null, input.ai_call_id ?? null, input.created_by ?? null],
    );
    const row = ins.rows[0];
    if (!row) return null; // formula dedupe: already proposed
    // The newest proposal for a date replaces an unanswered older one.
    const sup = await client.query<{ id: string }>(
      `UPDATE run_plan_proposals SET status = 'superseded', decided_at = now()
        WHERE plan_id = $1 AND id <> $2 AND status IN ('pending', 'scheduled')
          AND EXISTS (SELECT 1 FROM jsonb_array_elements(changes) c WHERE c->>'local_date' = ANY($3::text[]))
        RETURNING id`,
      [st.plan.plan_id, row.id, dates],
    );
    for (const s of sup.rows) await history(client, st.plan.plan_id, st.plan.user_id, "proposal_superseded", null, s.id, `Replaced by a newer suggestion`, dates);
    await history(client, st.plan.plan_id, st.plan.user_id, "proposal_created", input.source, row.id, input.title, dates);
    st.pending = [row, ...st.pending.filter((p) => !sup.rows.some((s) => s.id === p.id))];
    return serveProposal(row, nextRunDate(st));
  });
}

export async function createProposal(userId: string, input: ProposalInput, today: string): Promise<ServedProposal> {
  if (!PROPOSAL_KINDS.includes(input.kind)) throw new RunPlanError("invalid_source", 400, { field: "kind" });
  if (!input.title?.trim() || !input.reason?.trim()) throw new RunPlanError("invalid_day_spec", 400, { reason: "title and reason are required" });
  const st = await loadState(userId, today);
  const p = await createProposalInState(st, { ...input, dedupe_key: null });
  return p!;
}

async function lockProposal(client: PoolClient, userId: string, id: string): Promise<ProposalRow> {
  if (!/^[0-9a-f-]{36}$/i.test(id)) throw new RunPlanError("proposal_not_found", 404);
  const r = await client.query<ProposalRow>(`SELECT ${PROPOSAL_COLS} FROM run_plan_proposals WHERE id = $1 AND user_id = $2 FOR UPDATE`, [id, userId]);
  if (!r.rows[0]) throw new RunPlanError("proposal_not_found", 404);
  return r.rows[0];
}

/** Write a proposal's `after` days, version-checked. Throws stale_proposal if any day moved on. */
async function writeAfter(client: PoolClient, p: ProposalRow): Promise<void> {
  for (const c of p.changes) {
    if (c.before == null && c.before_version == null && p.kind === "goal_promotion") {
      // A day the plan didn't have yet (after the old primary's race week).
      const ins = await client.query(
        `INSERT INTO run_plan_days (plan_id, local_date, kind, day, note, source) VALUES ($1, $2::date, $3, $4::jsonb, $5, $6) ON CONFLICT (plan_id, local_date) DO NOTHING`,
        [p.plan_id, c.local_date, c.after.kind, JSON.stringify(c.after), c.after.note, p.source],
      );
      if (ins.rowCount === 0) throw new RunPlanError("stale_proposal", 409, { local_date: c.local_date });
      continue;
    }
    const r = await client.query(
      `UPDATE run_plan_days SET kind = $3, day = $4::jsonb, note = $5, note_source = $6, version = version + 1, source = $7, updated_at = now()
        WHERE plan_id = $1 AND local_date = $2::date AND ($8::int IS NULL OR version = $8::int)`,
      [p.plan_id, c.local_date, c.after.kind, JSON.stringify(c.after), c.after.note, noteSourceFor(p.source, c), p.source, c.before_version],
    );
    if (r.rowCount === 0) {
      throw new RunPlanError("stale_proposal", 409, { local_date: c.local_date });
    }
  }
  const patch = p.checks?.plan_patch;
  if (patch && (patch.pace_factor != null || patch.vdot != null || patch.levers)) {
    const cur = patch.levers ? (await client.query<{ levers: PlanLevers | null }>(`SELECT baseline->'levers' AS levers FROM run_plans WHERE plan_id = $1`, [p.plan_id])).rows[0]?.levers ?? null : null;
    await client.query(
      `UPDATE run_plans SET baseline = baseline || $2::jsonb, updated_at = now() WHERE plan_id = $1`,
      [
        p.plan_id,
        JSON.stringify({
          ...(patch.pace_factor != null ? { pace_factor: patch.pace_factor } : {}),
          ...(patch.vdot != null ? { vdot: patch.vdot } : {}),
          ...("vdot_i" in patch ? { vdot_i: patch.vdot_i ?? null } : {}),
          ...("vdot_r" in patch ? { vdot_r: patch.vdot_r ?? null } : {}),
          ...(patch.levers ? { levers: { ...(cur ?? {}), ...patch.levers } } : {}),
        }),
      ],
    );
  }
  if (patch?.goals) await applyGoalPatch(client, p, { goals: patch.goals, target_date: patch.target_date ?? null, phase_start: patch.phase_start ?? null });
}

/** A future day the promotion dropped, exactly as it was (Undo puts it back, version-checked). */
interface DroppedDay {
  local_date: string;
  kind: string;
  day: Day;
  note: string | null;
  note_source: string;
  version: number;
  source: string;
}
const lastChangeDate = (p: ProposalRow) => p.changes.map((c) => c.local_date).sort().pop()!;

async function setPlanGoals(client: PoolClient, planId: string, g: { goals: Goal[]; target_date: string | null; phase_start: string | null }) {
  await client.query(
    `UPDATE run_plans SET goals = $2::jsonb, target_date = $3::date, baseline = baseline || $4::jsonb, updated_at = now() WHERE plan_id = $1`,
    [planId, JSON.stringify(g.goals), g.target_date, JSON.stringify({ phase_start: g.phase_start })],
  );
}

/**
 * Goal promotion apply: new goals + phase start. Every day after the
 * proposal's last change is SNAPSHOTTED (contents + version) into the
 * proposal's `checks.dropped_days`, then dropped so `materialize`
 * regenerates it for the new primary. Undo restores the snapshot.
 */
async function applyGoalPatch(client: PoolClient, p: ProposalRow, g: { goals: Goal[]; target_date: string | null; phase_start: string | null }) {
  await setPlanGoals(client, p.plan_id, g);
  const last = lastChangeDate(p);
  const dropped = await client.query<DroppedDay>(
    `DELETE FROM run_plan_days WHERE plan_id = $1 AND local_date > $2::date
     RETURNING local_date::text AS local_date, kind, day, note, note_source, version, source`,
    [p.plan_id, last],
  );
  await client.query(`UPDATE run_plan_proposals SET checks = checks || jsonb_build_object('dropped_days', $2::jsonb) WHERE id = $1`, [
    p.id,
    JSON.stringify(dropped.rows.sort((a, b) => a.local_date.localeCompare(b.local_date))),
  ]);
  await supersedeAfter(client, p, last, "Your goals changed");
}

/**
 * Goal promotion undo (under the plan lock): the days after the window must
 * still be the untouched regenerated ones (version 1) — any accepted change
 * since → `undo_conflict`, nothing written. Snapshot days (from `today` on)
 * come back with a bumped version; regenerated days the old plan didn't have
 * are removed. Then the old goals.
 */
async function undoGoalPatch(client: PoolClient, p: ProposalRow, today: string, g: { goals: Goal[]; target_date: string | null; phase_start: string | null }) {
  const last = lastChangeDate(p);
  const floor = today > last ? today : addDays(last, 1);
  const snap = ((p.checks as any)?.dropped_days ?? []) as DroppedDay[];
  const cur = await client.query<{ local_date: string; version: number }>(
    `SELECT local_date::text AS local_date, version FROM run_plan_days WHERE plan_id = $1 AND local_date >= $2::date FOR UPDATE`,
    [p.plan_id, floor],
  );
  const changed = cur.rows.find((r) => r.version !== 1);
  if (changed) throw new RunPlanError("undo_conflict", 409, { local_date: changed.local_date });
  const have = new Set(cur.rows.map((r) => r.local_date));
  const back = snap.filter((d) => d.local_date >= floor);
  for (const d of back) {
    const vals = [p.plan_id, d.local_date, d.kind, JSON.stringify(d.day), d.note, d.note_source, d.source, d.version + 1];
    const r = have.has(d.local_date)
      ? await client.query(
          `UPDATE run_plan_days SET kind = $3, day = $4::jsonb, note = $5, note_source = $6, source = $7, version = GREATEST(version, $8::int) + 1, updated_at = now()
            WHERE plan_id = $1 AND local_date = $2::date AND version = 1`,
          vals,
        )
      : await client.query(
          `INSERT INTO run_plan_days (plan_id, local_date, kind, day, note, note_source, source, version) VALUES ($1, $2::date, $3, $4::jsonb, $5, $6, $7, $8) ON CONFLICT (plan_id, local_date) DO NOTHING`,
          vals,
        );
    if (r.rowCount === 0) throw new RunPlanError("undo_conflict", 409, { local_date: d.local_date });
  }
  const snapDates = new Set(back.map((d) => d.local_date));
  const extra = cur.rows.filter((r) => !snapDates.has(r.local_date)).map((r) => r.local_date);
  if (extra.length) await client.query(`DELETE FROM run_plan_days WHERE plan_id = $1 AND local_date = ANY($2::date[]) AND version = 1`, [p.plan_id, extra]);
  await setPlanGoals(client, p.plan_id, g);
  await supersedeAfter(client, p, last, "Goal change undone");
}

async function supersedeAfter(client: PoolClient, p: ProposalRow, last: string, why: string) {
  const sup = await client.query<{ id: string }>(
    `UPDATE run_plan_proposals q SET status = 'superseded', decided_at = now()
      WHERE plan_id = $1 AND id <> $2 AND status IN ('pending', 'scheduled')
        AND EXISTS (SELECT 1 FROM jsonb_array_elements(q.changes) c WHERE (c->>'local_date')::date > $3::date)
      RETURNING id`,
    [p.plan_id, p.id, last],
  );
  for (const r of sup.rows) await history(client, p.plan_id, p.user_id, "proposal_superseded", null, r.id, why, []);
}
const noteSourceFor = (src: string, c: StoredChange) =>
  c.after.note && c.after.note !== c.before?.note && ["apple", "anthropic", "overseer", "user_claude"].includes(src) ? src : "template";

async function supersedeOverlapping(client: PoolClient, p: ProposalRow) {
  const dates = p.changes.map((c) => c.local_date);
  const sup = await client.query<{ id: string }>(
    `UPDATE run_plan_proposals SET status = 'superseded', decided_at = now()
      WHERE plan_id = $1 AND id <> $2 AND status IN ('pending', 'scheduled')
        AND EXISTS (SELECT 1 FROM jsonb_array_elements(changes) c WHERE c->>'local_date' = ANY($3::text[]))
      RETURNING id`,
    [p.plan_id, p.id, dates],
  );
  for (const s of sup.rows) await history(client, p.plan_id, p.user_id, "proposal_superseded", null, s.id, "The plan changed on these days", dates);
}

/** Serializes every change to one plan's days: apply / undo take this before the proposal lock. */
async function lockPlan(client: PoolClient, planId: string): Promise<void> {
  await client.query(`SELECT 1 FROM run_plans WHERE plan_id = $1 FOR UPDATE`, [planId]);
}

/** Plan row lock first, then the proposal row (same order as updatePlan: plan, then proposals). */
async function lockPlanAndProposal(client: PoolClient, userId: string, id: string): Promise<ProposalRow> {
  if (!/^[0-9a-f-]{36}$/i.test(id)) throw new RunPlanError("proposal_not_found", 404);
  const r = await client.query<{ plan_id: string }>(`SELECT plan_id FROM run_plan_proposals WHERE id = $1 AND user_id = $2`, [id, userId]);
  if (!r.rows[0]) throw new RunPlanError("proposal_not_found", 404);
  await lockPlan(client, r.rows[0].plan_id);
  return lockProposal(client, userId, id);
}

/** The plan as it is NOW (read under the plan lock), for re-running the HARD rules at apply time. */
async function currentValidationContext(client: PoolClient, p: ProposalRow, today: string, dates: string[]) {
  const rows = await loadDays(p.plan_id, addDays(today, -1), addDays(dates[dates.length - 1], 40), client);
  const [runs, prof] = await Promise.all([loadRuns(p.user_id, addDays(today, -35), addDays(today, -1)), getProfile(p.user_id)]);
  return {
    today,
    days: new Map([...rows].map(([k, v]) => [k, v.day])),
    actual: [...runs.map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...profileHistory(prof.profile, prof.updated_at, today)],
  };
}

type ApplyOutcome = { ok: true } | { ok: false; error: RunPlanError };

/**
 * The one apply path (apply now, scheduled apply-after-run). Must run under
 * `lockPlan`. Drops days already past (`today`, and for after-run the run day
 * itself), re-checks the HARD rules against the CURRENT plan, then writes.
 * A refusal is recorded on the proposal (expired / superseded) in this same
 * transaction and returned, so the caller commits it before surfacing it.
 * The proposal's `changes` become exactly what was written, so Undo reverts
 * only those days.
 */
async function applyChecked(client: PoolClient, p: ProposalRow, today: string, via: "now" | "after_run"): Promise<ApplyOutcome> {
  const afterRun = via === "after_run" && p.apply_after_date ? addDays(p.apply_after_date, 1) : today;
  const floor = afterRun > today ? afterRun : today;
  const remaining = p.changes.filter((c) => c.local_date >= floor);
  const skipped = p.changes.filter((c) => c.local_date < floor).map((c) => c.local_date);
  if (!remaining.length) {
    await client.query(`UPDATE run_plan_proposals SET status = 'expired', decided_at = COALESCE(decided_at, now()) WHERE id = $1`, [p.id]);
    await history(client, p.plan_id, p.user_id, "proposal_expired", p.source, p.id, `${p.title} (its days passed)`, [], { skipped_dates: skipped });
    return { ok: false, error: new RunPlanError("proposal_not_pending", 409, { status: "expired" }) };
  }
  const dates = remaining.map((c) => c.local_date);
  const v = validateChanges(await currentValidationContext(client, p, today, dates), remaining.map((c) => ({ local_date: c.local_date, after: c.after })));
  if (!v.ok) {
    await client.query(`UPDATE run_plan_proposals SET status = 'superseded', decided_at = now() WHERE id = $1`, [p.id]);
    await history(client, p.plan_id, p.user_id, "proposal_superseded", null, p.id, "The plan changed since this was suggested", dates, { violations: v.violations });
    return { ok: false, error: new RunPlanError("stale_proposal", 409, { local_date: v.violations[0].local_date, violations: v.violations }) };
  }
  const row: ProposalRow = { ...p, changes: remaining, first_date: dates[0] };
  try {
    await client.query("SAVEPOINT apply_p");
    await writeAfter(client, row);
    await client.query("RELEASE SAVEPOINT apply_p");
  } catch (e) {
    await client.query("ROLLBACK TO SAVEPOINT apply_p");
    if (e instanceof RunPlanError && e.code === "stale_proposal") {
      await client.query(`UPDATE run_plan_proposals SET status = 'superseded', decided_at = now() WHERE id = $1`, [p.id]);
      await history(client, p.plan_id, p.user_id, "proposal_superseded", null, p.id, "The day changed since this was suggested", dates);
      return { ok: false, error: e };
    }
    throw e;
  }
  await client.query(
    `UPDATE run_plan_proposals SET status = 'applied', changes = $3::jsonb, first_date = $4::date, decided_at = COALESCE(decided_at, now()), applied_at = now(), undo_until = now() + make_interval(hours => $2) WHERE id = $1`,
    [p.id, UNDO_HOURS, JSON.stringify(remaining), dates[0]],
  );
  await supersedeOverlapping(client, row);
  await history(client, p.plan_id, p.user_id, "proposal_applied", p.source, p.id, via === "after_run" ? `${p.title} (after the run)` : p.title, dates, skipped.length ? { skipped_dates: skipped } : null);
  return { ok: true };
}

async function proposalResponse(userId: string, id: string, today: string) {
  const st = await loadState(userId, today);
  const row = (await db.query<ProposalRow>(`SELECT ${PROPOSAL_COLS} FROM run_plan_proposals WHERE id = $1`, [id]))[0];
  const days = await serveDays(st, st.today, addDays(st.today, DAYS_AHEAD));
  const dates = new Set(row.changes.map((c) => c.local_date));
  return { proposal: serveProposal(row, nextRunDate(st)), days: days.filter((d) => dates.has(d.local_date)) };
}

export async function applyProposal(userId: string, id: string, today: string) {
  // A refused proposal is marked expired / superseded (committed) before the 409 is returned.
  const out = await inTransaction(async (client) => {
    const p = await lockPlanAndProposal(client, userId, id);
    if (p.status !== "pending" && p.status !== "scheduled") throw new RunPlanError("proposal_not_pending", 409, { status: p.status });
    return applyChecked(client, p, today, "now");
  });
  if (!out.ok) throw out.error;
  return proposalResponse(userId, id, today);
}

export async function applyAfterRun(userId: string, id: string, today: string) {
  await inTransaction(async (client) => {
    const p = await lockProposal(client, userId, id);
    if (p.status !== "pending") throw new RunPlanError("proposal_not_pending", 409, { status: p.status });
    if (!p.changes.some((c) => c.local_date === today)) throw new RunPlanError("not_for_today", 400);
    await client.query(`UPDATE run_plan_proposals SET status = 'scheduled', apply_after_date = $2::date, decided_at = now() WHERE id = $1`, [id, today]);
    await history(client, p.plan_id, p.user_id, "proposal_scheduled", p.source, p.id, `${p.title} (after today's run)`, p.changes.map((c) => c.local_date));
  });
  return proposalResponse(userId, id, today);
}

export async function declineProposal(userId: string, id: string, today: string) {
  await inTransaction(async (client) => {
    const p = await lockProposal(client, userId, id);
    if (p.status !== "pending" && p.status !== "scheduled") throw new RunPlanError("proposal_not_pending", 409, { status: p.status });
    await client.query(`UPDATE run_plan_proposals SET status = 'declined', decided_at = now() WHERE id = $1`, [id]);
    await history(client, p.plan_id, p.user_id, "proposal_declined", p.source, p.id, `Kept the plan: ${p.title}`, p.changes.map((c) => c.local_date));
  });
  return proposalResponse(userId, id, today);
}

export async function undoProposal(userId: string, id: string, today: string) {
  await inTransaction(async (client) => {
    const p = await lockPlanAndProposal(client, userId, id);
    if (p.status !== "applied") throw new RunPlanError("proposal_not_pending", 409, { status: p.status });
    if (!p.undo_until || Date.parse(p.undo_until) < Date.now()) throw new RunPlanError("undo_expired", 409);
    // Restoring the old days must still pass the HARD rules against the plan as it is now
    // (e.g. A eased Tue, B then made Wed hard: undoing A would put two hard days in a row).
    const restore = p.changes.filter((c) => c.before && c.local_date >= today).map((c) => ({ local_date: c.local_date, after: c.before! }));
    // A goal promotion also restores the future days it dropped (snapshot).
    if (p.kind === "goal_promotion") {
      const last = lastChangeDate(p);
      for (const d of ((p.checks as any)?.dropped_days ?? []) as DroppedDay[]) if (d.local_date > last && d.local_date >= today) restore.push({ local_date: d.local_date, after: d.day });
    }
    if (restore.length) {
      const v = validateChanges(await currentValidationContext(client, p, today, restore.map((c) => c.local_date)), restore);
      if (!v.ok) throw new RunPlanError("undo_conflicts_with_plan", 409, { local_date: v.violations[0].local_date, violations: v.violations });
    }
    // `changes` holds exactly the days the apply wrote (past days were dropped then).
    for (const c of p.changes) {
      if (!c.before) {
        // A day the promotion added: remove it again (unless something changed it since).
        if (p.kind === "goal_promotion") {
          const d = await client.query(`DELETE FROM run_plan_days WHERE plan_id = $1 AND local_date = $2::date AND version = 1`, [p.plan_id, c.local_date]);
          if (d.rowCount === 0) throw new RunPlanError("undo_conflict", 409, { local_date: c.local_date });
        }
        continue;
      }
      const r = await client.query(
        `UPDATE run_plan_days SET kind = $3, day = $4::jsonb, note = $5, note_source = 'template', version = version + 1, source = 'user', updated_at = now()
          WHERE plan_id = $1 AND local_date = $2::date AND version = $6::int`,
        [p.plan_id, c.local_date, c.before.kind, JSON.stringify(c.before), c.before.note, (c.before_version ?? 0) + 1],
      );
      if (r.rowCount === 0) throw new RunPlanError("undo_conflict", 409, { local_date: c.local_date });
    }
    const prev = p.checks?.plan_patch?.prev;
    if (prev) {
      const { goals: pg, target_date: pt, phase_start: ps, ...base } = prev;
      if (Object.keys(base).length) await client.query(`UPDATE run_plans SET baseline = baseline || $2::jsonb, updated_at = now() WHERE plan_id = $1`, [p.plan_id, JSON.stringify(base)]);
      if (pg) await undoGoalPatch(client, p, today, { goals: pg, target_date: pt ?? null, phase_start: ps ?? null });
    }
    await client.query(`UPDATE run_plan_proposals SET status = 'undone', undo_until = NULL WHERE id = $1`, [id]);
    await history(client, p.plan_id, p.user_id, "proposal_undone", p.source, p.id, `Undid: ${p.title}`, p.changes.map((c) => c.local_date));
  });
  return proposalResponse(userId, id, today);
}

/**
 * "Apply after today's run": apply scheduled proposals for `dates` (a run
 * synced, or the day passed). `today` is the user's local today: days before
 * it (and the run day itself) are never written.
 */
async function applyScheduledFor(planId: string, dates: string[], today: string): Promise<number> {
  if (!dates.length) return 0;
  const rows = await db.query<{ id: string; user_id: string }>(
    `SELECT id, user_id FROM run_plan_proposals WHERE plan_id = $1 AND status = 'scheduled' AND apply_after_date = ANY($2::date[])`,
    [planId, dates],
  );
  let n = 0;
  for (const r of rows) {
    try {
      const out = await inTransaction(async (client) => {
        await lockPlan(client, planId);
        const p = await lockProposal(client, r.user_id, r.id);
        if (p.status !== "scheduled") return null;
        return applyChecked(client, p, today, "after_run");
      });
      if (out?.ok) n++;
    } catch (e) {
      if (!(e instanceof RunPlanError)) throw e;
    }
  }
  return n;
}

/** Pending proposals whose every day has passed are expired (they can't apply any more). */
async function expirePast(planId: string, userId: string, today: string): Promise<void> {
  const rows = await db.query<{ id: string; title: string }>(
    `UPDATE run_plan_proposals p SET status = 'expired', decided_at = now()
      WHERE plan_id = $1 AND status = 'pending'
        AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(p.changes) c WHERE (c->>'local_date')::date >= $2::date)
      RETURNING id, title`,
    [planId, today],
  );
  for (const r of rows) await history(db, planId, userId, "proposal_expired", null, r.id, `${r.title} (its days passed)`, []);
}

export async function listProposals(userId: string, status: string, limit: number, today: string): Promise<ServedProposal[]> {
  const plan = await requirePlan(userId);
  const statuses = status === "all" ? null : status === "scheduled" ? ["scheduled"] : ["pending"];
  const st = await loadState(userId, today, { plan });
  return (await listProposalRows(plan.plan_id, statuses, Math.min(200, Math.max(1, limit)))).map((p) => serveProposal(p, nextRunDate(st)));
}
export async function getProposal(userId: string, id: string, today: string): Promise<ServedProposal> {
  if (!/^[0-9a-f-]{36}$/i.test(id)) throw new RunPlanError("proposal_not_found", 404);
  const rows = await db.query<ProposalRow>(`SELECT ${PROPOSAL_COLS} FROM run_plan_proposals WHERE id = $1 AND user_id = $2`, [id, userId]);
  if (!rows[0]) throw new RunPlanError("proposal_not_found", 404);
  const plan = await activePlan(userId);
  const st = plan ? await loadState(userId, today, { plan }) : null;
  return serveProposal(rows[0], st ? nextRunDate(st) : null);
}

// ─── Create / read / settings ────────────────────────────────────────────

export interface CreatePlanInput {
  goals: unknown;
  target_date?: unknown;
  runs_per_week: unknown;
  difficulty: unknown;
  walk_mode: unknown;
  fixed_walk_days?: unknown;
  coach_notes?: unknown;
  shoe_assignments?: unknown;
  start_date?: unknown;
  initial_days?: unknown;
  source?: unknown;
  /** Flexible plans (Dec 2 2026): "fixed" (default) | "flexible"; busy_days fixed only. */
  schedule_mode?: unknown;
  busy_days?: unknown;
}
interface CleanSettings {
  goals: Goal[];
  target_date: string | null;
  runs_per_week: number;
  difficulty: Difficulty;
  walk_mode: WalkMode;
  fixed_walk_days: number[];
  coach_notes: string;
  start_date: string;
  schedule_mode: ScheduleMode;
  busy_days: number[];
}

function cleanSettings(input: Partial<CreatePlanInput>, today: string, base?: CleanSettings): CleanSettings {
  let goals: Goal[];
  try {
    goals = input.goals !== undefined ? validateGoals(input.goals) : base!.goals;
  } catch (e) {
    if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
    throw e;
  }
  const start = input.start_date !== undefined && input.start_date !== null ? input.start_date : base?.start_date ?? today;
  if (!isIsoDate(start) || (!base && (start < today || start > addDays(today, 60)))) throw new RunPlanError("invalid_today", 400, { field: "start_date" });
  const rpw = input.runs_per_week !== undefined ? Number(input.runs_per_week) : base!.runs_per_week;
  if (!Number.isInteger(rpw) || rpw < 1 || rpw > 7) throw new RunPlanError("invalid_runs_per_week", 400);
  const diff = input.difficulty !== undefined ? Number(input.difficulty) : base!.difficulty;
  if (!Number.isInteger(diff) || diff < 1 || diff > 4) throw new RunPlanError("invalid_difficulty", 400);
  // Flexible plans: the rest bank replaces walk days, so walk_mode is built_in and no fixed walk days.
  const sMode = (input.schedule_mode !== undefined && input.schedule_mode !== null ? input.schedule_mode : base?.schedule_mode ?? "fixed") as ScheduleMode;
  if (!SCHEDULE_MODES.includes(sMode)) throw new RunPlanError("invalid_schedule_mode", 400);
  let busy: number[] = [];
  if (sMode === "fixed") {
    const raw = input.busy_days !== undefined && input.busy_days !== null ? input.busy_days : base?.busy_days ?? [];
    if (!Array.isArray(raw) || raw.some((d) => !Number.isInteger(d) || d < 0 || d > 6) || new Set(raw).size !== raw.length || raw.length > MAX_BUSY_DAYS) throw new RunPlanError("invalid_busy_days", 400);
    busy = [...(raw as number[])].sort((a, b) => a - b);
  } else if (input.busy_days != null && (!Array.isArray(input.busy_days) || input.busy_days.some((d) => !Number.isInteger(d) || d < 0 || d > 6) || new Set(input.busy_days).size !== input.busy_days.length || input.busy_days.length > MAX_BUSY_DAYS)) {
    throw new RunPlanError("invalid_busy_days", 400);
  }
  const mode = sMode === "flexible" ? "built_in" : ((input.walk_mode !== undefined ? input.walk_mode : base!.walk_mode) as WalkMode);
  if (!WALK_MODES.includes(mode)) throw new RunPlanError("invalid_walk_mode", 400);
  let fixed: number[] = [];
  if (mode === "fixed") {
    const raw = input.fixed_walk_days !== undefined ? input.fixed_walk_days : base?.fixed_walk_days;
    if (!Array.isArray(raw) || raw.some((d) => !Number.isInteger(d) || d < 0 || d > 6) || new Set(raw).size !== raw.length) throw new RunPlanError("fixed_walk_days_mismatch", 400);
    if (raw.length !== 7 - rpw) throw new RunPlanError("fixed_walk_days_mismatch", 400, { expected: 7 - rpw });
    fixed = [...raw].sort();
  }
  // Goal dates: each goal carries its own (null = ASAP); the plan's target_date is the primary's.
  // Legacy bodies send only the plan-level date: it becomes the primary's.
  const planTarget = input.target_date !== undefined ? (input.target_date as string | null) : undefined;
  const fromBase = input.goals === undefined;
  goals = withRoles(goals).map((g) => {
    if (g.role !== "primary") return { ...g, target_date: g.target_date ?? null };
    let t = g.target_date;
    if (planTarget !== undefined && (fromBase || t === undefined)) t = planTarget;
    else if (planTarget !== undefined && planTarget !== t) throw new RunPlanError("invalid_target_date", 400, { reason: "target_date must match the primary goal's target_date" });
    if (t === undefined) t = base?.target_date ?? null;
    return { ...g, target_date: t ?? null };
  });
  goals.forEach((g, i) => {
    const t = g.target_date;
    if (t != null && (!isIsoDate(t) || t < addDays(start, 14) || t > addDays(start, 364))) throw new RunPlanError("invalid_target_date", 400, { goal_index: i });
  });
  const target: string | null = primaryGoal(goals).target_date ?? null;
  const notes = input.coach_notes !== undefined ? input.coach_notes : base?.coach_notes ?? "";
  if (notes != null && typeof notes !== "string") throw new RunPlanError("invalid_goals", 400, { field: "coach_notes" });
  return { goals, target_date: target, runs_per_week: rpw, difficulty: diff as Difficulty, walk_mode: mode, fixed_walk_days: fixed, coach_notes: ((notes as string) ?? "").slice(0, 2000), start_date: start, schedule_mode: sMode, busy_days: busy };
}

/** The stored schedule after a settings change: mode + busy days from settings, patterns and day notes kept. */
function scheduleFor(s: CleanSettings, prev: unknown): Schedule {
  const p = normalizeSchedule(prev);
  return { mode: s.schedule_mode, busy_days: s.schedule_mode === "fixed" ? s.busy_days : [], patterns: p.patterns, day_notes: p.day_notes };
}

async function cleanShoes(userId: string, raw: unknown, fallback?: Partial<Record<ShoeRunType, string | null>>): Promise<Partial<Record<ShoeRunType, string | null>>> {
  if (raw === undefined || raw === null) {
    if (fallback) return fallback;
    // Default: the running default on every run type. Walk days never get a shoe.
    const shoes = (await listShoes(userId)).filter((x) => !x.retired_at);
    const run = shoes.find((x) => x.default_for.includes("running"))?.shoe_id ?? null;
    return { easy: run, long: run, tempo: run, intervals: run, race: run };
  }
  if (typeof raw !== "object" || Array.isArray(raw)) throw new RunPlanError("invalid_shoe", 400);
  const out: Partial<Record<ShoeRunType, string | null>> = {};
  for (const t of SHOE_RUN_TYPES) if (fallback && fallback[t] !== undefined) out[t] = fallback[t];
  const ids: string[] = [];
  for (const [k, v] of Object.entries(raw as Record<string, unknown>)) {
    if (k === "walk") continue; // walk days never get a shoe (old clients may still send the key)
    if (!SHOE_RUN_TYPES.includes(k as ShoeRunType)) throw new RunPlanError("invalid_shoe", 400, { field: k });
    if (v !== null && typeof v !== "string") throw new RunPlanError("invalid_shoe", 400, { field: k });
    out[k as ShoeRunType] = v as string | null;
    if (v) ids.push(v as string);
  }
  if (ids.length) {
    const ok = await shoesFor(userId, [...new Set(ids)]);
    if (ids.some((i) => !ok.has(i))) throw new RunPlanError("invalid_shoe", 400);
  }
  return out;
}

function baselineFor(profile: FitnessProfile | null, s?: CleanSettings, today?: string): Baseline {
  const v = resolveVdot(profile);
  const vdot = Math.round(v.vdot * 10) / 10;
  const sp = speedVdots(profile, vdot);
  const exp = experienceFor(profile, today ?? new Date().toISOString().slice(0, 10));
  const level: Experience = profile ? exp.level : (profile as FitnessProfile | null)?.experience ?? exp.level;
  const start = s ? startWeekly({ ...s, start_weekly_mi: null } as PlanSettings, profile) : null;
  return {
    vdot,
    vdot_source: v.source,
    pace_factor: 1,
    experience: level,
    profile_at: (profile?.computed_at as string) ?? null,
    vdot_i: sp.i > vdot ? sp.i : null,
    vdot_r: sp.r > vdot ? sp.r : null,
    start_weekly_mi: start,
    chronic_weekly_mi: chronicLoad(profile),
    experience_reason: exp.reason,
    experience_checked_week: today ? weekStart(today) : null,
  };
}

function draftPlanRow(userId: string, s: CleanSettings, shoes: Partial<Record<ShoeRunType, string | null>>, baseline: Baseline): PlanRow {
  const now = new Date().toISOString();
  return { plan_id: "00000000-0000-0000-0000-000000000000", user_id: userId, status: "draft", goals: s.goals, target_date: s.target_date, runs_per_week: s.runs_per_week, difficulty: s.difficulty, walk_mode: s.walk_mode, fixed_walk_days: s.fixed_walk_days, coach_notes: s.coach_notes, shoe_assignments: shoes, start_date: s.start_date, baseline, source: "formula", last_open_date: null, last_nightly_date: null, created_at: now, updated_at: now, schedule: scheduleFor(s, null) };
}

async function draftDays(ctx: PlanContext, userId: string, today: string): Promise<{ local_date: string; day: Day }[]> {
  const runs = await loadRuns(userId, addDays(today, -60), today);
  const hist = runs.filter((r) => r.local_date < today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi }));
  const from = ctx.plan.start_date;
  const to = ctx.plan.target_date && ctx.plan.target_date < addDays(from, DAYS_AHEAD - 1) ? addDays(weekStart(ctx.plan.target_date), 6) : addDays(from, DAYS_AHEAD - 1);
  // Profile-reported longest run counts as history (same point loadState uses).
  const { updated_at } = await getProfile(userId);
  hist.push(...profileHistory(ctx.profile, updated_at ?? new Date().toISOString(), today));
  return generateDays(ctx.gen, from, to, hist);
}

/**
 * Draft tools for the AI coach's plan build (contract v3 §3, audit #28):
 * build or validate days against the PREVIEW of a plan that doesn't exist
 * yet (or a rebuild's new settings), never the user's current plan.
 */
async function draftContext(userId: string, request: unknown, today: string) {
  if (!request || typeof request !== "object" || Array.isArray(request)) throw new RunPlanError("invalid_day_spec", 400, { field: "request" });
  const input = request as CreatePlanInput;
  const s = cleanSettings(input, today);
  const shoes = await cleanShoes(userId, input.shoe_assignments);
  const { profile, updated_at } = await getProfile(userId);
  const ctx = contextFor(draftPlanRow(userId, s, shoes, baselineFor(profile, s, today)), profile);
  const days = new Map((await draftDays(ctx, userId, today)).map((d) => [d.local_date, d.day]));
  const runs = await loadRuns(userId, addDays(today, -60), today);
  const actual = [...runs.filter((r) => r.local_date < today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...profileHistory(profile, updated_at ?? new Date().toISOString(), today)];
  return { ctx, days, vctx: { today, days, actual, settings: ctx.settings, profile: ctx.gen.profile } };
}

export async function draftBuildDay(userId: string, request: unknown, date: string, spec: DaySpec, today: string) {
  const { ctx, days, vctx } = await draftContext(userId, request, today);
  const cur = days.get(date);
  if (!cur) throw new RunPlanError("date_outside_plan", 400, { local_date: date });
  let day: Day;
  try {
    day = buildDay(spec, ctx.bctx, { phase: cur.phase, week_index: cur.week_index, flex: cur.flex });
  } catch (e) {
    if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
    throw e;
  }
  const v = validateChanges(vctx, [{ local_date: date, after: day }]);
  return { day: { ...day, local_date: date, weekday: weekdayIndex(date) }, violations: v.violations, deviations: v.deviations };
}

export async function draftValidate(userId: string, request: unknown, changes: { local_date: string; after: DaySpec }[], today: string) {
  if (!Array.isArray(changes) || !changes.length || changes.length > 120) throw new RunPlanError("invalid_day_spec", 400);
  const { ctx, days, vctx } = await draftContext(userId, request, today);
  const built: ProposedChange[] = changes.map((c) => {
    const cur = isIsoDate(c?.local_date) ? days.get(c.local_date) : undefined;
    if (!cur) throw new RunPlanError("date_outside_plan", 400, { local_date: c?.local_date });
    try {
      return { local_date: c.local_date, after: buildDay(c.after, ctx.bctx, { phase: cur.phase, week_index: cur.week_index, flex: cur.flex }) };
    } catch (e) {
      if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
      throw e;
    }
  });
  const v = validateChanges(vctx, built);
  return { ok: v.ok, violations: v.violations, deviations: v.deviations, checks: v.checks, days: built.map((b) => ({ local_date: b.local_date, ...b.after })) };
}


/**
 * The week's report (contract v3 §4, audit #38): what was run against the
 * plan, how easy the easy running was, the learning trends the grades carry
 * (decoupling, zone-2 speed: null until the phone sends them), effort vs
 * target, readiness, and the plan changes decided that week with their
 * rules. Computed on read from stored data: nothing new is stored.
 */
export async function weeklyReport(userId: string, week: string | null, today: string) {
  const monday = weekStart(week ?? addDays(today, -7));
  const st = await loadState(userId, today, { back: Math.max(35, dayDiff(monday, today) + 14) });
  const dates = dateRange(monday, addDays(monday, 6));
  const planned = dates.map((d) => st.days.get(d)).filter((d): d is Day => d != null);
  const plannedMi = Math.round(planned.reduce((a, d) => a + (d.kind === "walk" ? 0 : d.distance_mi), 0) * 100) / 100;
  const runs = st.runs.filter((r) => r.local_date >= monday && r.local_date <= dates[6]);
  const miles = Math.round(runs.reduce((a, r) => a + r.distance_mi, 0) * 100) / 100;
  const q = qualityMiles(planned);
  const easyShare = plannedMi > 0 ? Math.round((1 - (q.vo2 + q.threshold + q.race) / plannedMi) * 100) : null;
  const gradeRows = [...st.grades.values()];
  const derivedOf = (g: GradeRow) => ((g.inputs as any)?.derived ?? null) as Record<string, number> | null;
  const trend = (key: string) => {
    const pts = gradeRows.filter((g) => g.local_date <= dates[6] && derivedOf(g)?.[key] != null).sort((a, b) => a.local_date.localeCompare(b.local_date)).map((g) => ({ local_date: g.local_date, value: Number(derivedOf(g)![key]) }));
    return pts.length ? { last: pts[pts.length - 1].value, points: pts.slice(-6) } : null;
  };
  const efforts = await db.query<{ local_date: string; run_type: string | null; user_rating: number | null }>(
    `SELECT local_date::text AS local_date, run_type, user_rating FROM run_effort_ratings WHERE user_id = $1 AND local_date BETWEEN $2::date AND $3::date`,
    [userId, monday, dates[6]],
  ).catch(() => [] as { local_date: string; run_type: string | null; user_rating: number | null }[]);
  const rpe = efforts
    .filter((e) => e.user_rating != null)
    .map((e) => {
      const day = st.days.get(e.local_date);
      const type = day?.spec?.recovery ? "recovery" : day?.kind ?? e.run_type ?? "easy";
      return { local_date: e.local_date, type, rating: e.user_rating!, target: TARGET_RPE[type] ?? 3, delta: e.user_rating! - (TARGET_RPE[type] ?? 3) };
    });
  const sig = fatigueSignals(adaptContext(st));
  const decided = await db.query<{ kind: string; title: string; status: string; checks: any; decided_at: string | null }>(
    `SELECT kind, title, status, checks, decided_at FROM run_plan_proposals WHERE plan_id = $1 AND created_at >= $2::date AND created_at < ($2::date + 7)`,
    [st.plan.plan_id, monday],
  );
  const decisions = decided.map((p) => ({ rule_ids: Array.isArray(p.checks?.rule_ids) ? p.checks.rule_ids : RULE_IDS_BY_KIND[p.kind as ProposalKind] ?? [], text: `${p.title} (${p.status})` }));
  const parts = [`${miles} of ${plannedMi} planned mi`];
  if (easyShare != null) parts.push(`${easyShare}% easy by plan`);
  if (rpe.length) parts.push(`effort ${rpe.filter((r) => r.delta >= 2).length ? "harder than intended on " + rpe.filter((r) => r.delta >= 2).length + " run(s)" : "on target"}`);
  if (sig.fatigue_flag) parts.push("fatigue flag raised");
  return {
    week: monday,
    summary: parts.join(", ") + ".",
    metrics: {
      miles,
      planned_mi: plannedMi,
      runs: runs.length,
      easy_share_pct: easyShare,
      decoupling_trend: trend("decoupling_pct"),
      z2_speed_trend: trend("z2_speed_settled_mps"),
      rpe_vs_target: rpe,
      readiness: { fatigue_flag: sig.fatigue_flag, resting_hr_delta: sig.resting_hr_delta, hrv_below_baseline: sig.hrv_below_baseline, acwr: sig.acwr },
    },
    decisions,
  };
}

export async function previewPlan(userId: string, input: CreatePlanInput, today: string) {
  const s = cleanSettings(input, today);
  const shoes = await cleanShoes(userId, input.shoe_assignments);
  const { profile } = await getProfile(userId);
  const ctx = contextFor(draftPlanRow(userId, s, shoes, baselineFor(profile, s, today)), profile);
  const days = await draftDays(ctx, userId, today);
  const warnings: string[] = [];
  if (!profile) warnings.push("No fitness profile yet: paces use a conservative default until the phone uploads one.");
  if (profile?.calibration_needed) warnings.push("History is thin: the first run is a calibration run.");
  const shoeMap = await shoesFor(userId, Object.values(shoes).filter((x): x is string => !!x));
  return {
    plan: servePlan({ ...ctx, days: new Map(days.map((d) => [d.local_date, d.day])) }, today),
    days: days.map((d) => {
      const t = shoeRunTypeFor(d.day.kind);
      const id = t ? shoes[t] : null;
      return { ...d.day, local_date: d.local_date, weekday: weekdayIndex(d.local_date), note_source: "template", shoe: id ? shoeMap.get(id) ?? null : null, status: "planned", completed: null, grade: null, pending_proposal_ids: [], version: 1 };
    }),
    warnings,
  };
}

export async function createPlan(userId: string, input: CreatePlanInput, today: string) {
  const s = cleanSettings(input, today);
  const shoes = await cleanShoes(userId, input.shoe_assignments);
  const source = input.source == null ? "formula" : String(input.source);
  if (!["formula", "apple", "anthropic"].includes(source)) throw new RunPlanError("invalid_source", 400);
  const { profile } = await getProfile(userId);
  const baseline = baselineFor(profile, s, today);
  const ctx = contextFor(draftPlanRow(userId, s, shoes, baseline), profile);
  let days = await draftDays(ctx, userId, today);
  // AI Coach plan build: the model's days, validated against the HARD rules.
  if (input.initial_days != null) {
    if (!Array.isArray(input.initial_days) || input.initial_days.length > 120) throw new RunPlanError("invalid_day_spec", 400);
    const byDate = new Map(days.map((d) => [d.local_date, d.day]));
    const changes: ProposedChange[] = (input.initial_days as any[]).map((x) => {
      if (!isIsoDate(x?.local_date) || !byDate.has(x.local_date)) throw new RunPlanError("date_outside_plan", 400, { local_date: x?.local_date });
      const cur = byDate.get(x.local_date)!;
      try {
        return { local_date: x.local_date, after: buildDay(x.day, ctx.bctx, { phase: cur.phase, week_index: cur.week_index, flex: cur.flex }) };
      } catch (e) {
        if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
        throw e;
      }
    });
    const runs = await loadRuns(userId, addDays(today, -60), today);
    const prof = await getProfile(userId);
    const v = validateChanges({ today, days: byDate, actual: [...runs.map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...profileHistory(prof.profile, prof.updated_at ?? new Date().toISOString(), today)] }, changes);
    if (!v.ok) throw new RunPlanError("hard_rule_violation", 422, { violations: v.violations });
    for (const c of changes) byDate.set(c.local_date, c.after);
    days = [...byDate].map(([local_date, day]) => ({ local_date, day }));
  }
  const planId = await inTransaction(async (client) => {
    let r;
    try {
      r = await client.query<{ plan_id: string }>(
        `INSERT INTO run_plans (user_id, goals, target_date, runs_per_week, difficulty, walk_mode, fixed_walk_days, coach_notes, shoe_assignments, start_date, baseline, source, schedule)
         VALUES ($1, $2::jsonb, $3::date, $4, $5, $6, $7::jsonb, $8, $9::jsonb, $10::date, $11::jsonb, $12, $13::jsonb) RETURNING plan_id`,
        [userId, JSON.stringify(s.goals), s.target_date, s.runs_per_week, s.difficulty, s.walk_mode, JSON.stringify(s.fixed_walk_days), s.coach_notes, JSON.stringify(shoes), s.start_date, JSON.stringify(baseline), source, JSON.stringify(scheduleFor(s, null))],
      );
    } catch (e: any) {
      if (e?.code === "23505") throw new RunPlanError("plan_exists", 409);
      throw e;
    }
    const id = r.rows[0].plan_id;
    await insertDays(client, id, days, source);
    await history(client, id, userId, "plan_created", source, null, `Plan created: ${s.goals.map((g) => `${g.type === "distance_time" ? g.distance : g.type}${g.role === "secondary" ? " (secondary)" : ""}`).join(", ")}`, []);
    return id;
  });
  void planId;
  return getCurrent(userId, today);
}

export async function getCurrent(userId: string, today: string) {
  const plan = await requirePlan(userId);
  const st = await loadState(userId, today, { plan });
  const week = await serveDays(st, weekStart(today), addDays(weekStart(today), 6));
  const nr = nextRunDate(st);
  const ahead = nr ? await serveDays(st, nr, nr) : [];
  const pending = st.pending.filter((p) => p.status === "pending" || p.status === "scheduled").map((p) => serveProposal(p, nr));
  const [ai, profile] = await Promise.all([getAiStatus(userId, true), getProfile(userId)]);
  return {
    plan: servePlan(st, today),
    today: week.find((d) => d.local_date === today) ?? null,
    week,
    next_run: ahead[0] ?? null,
    pending_proposals: pending.filter((p) => p.kind !== "walk_day_earned" && p.kind !== "walk_day_needed"),
    suggestions: pending.filter((p) => p.kind === "walk_day_earned" || p.kind === "walk_day_needed"),
    fitness_profile_at: profile.updated_at,
    ai,
  };
}

export async function getDays(userId: string, from: string, to: string, today: string) {
  if (from > to) [from, to] = [to, from];
  if ((Date.parse(to) - Date.parse(from)) / 86_400_000 > MAX_RANGE_DAYS) throw new RunPlanError("range_too_large", 400, { max_days: MAX_RANGE_DAYS });
  const plan = await requirePlan(userId);
  const back = Math.max(0, Math.round((Date.parse(today) - Date.parse(from)) / 86_400_000));
  const ahead = Math.max(DAYS_AHEAD, Math.round((Date.parse(to) - Date.parse(today)) / 86_400_000));
  const st = await loadState(userId, today, { plan, back, ahead: Math.min(ahead, MAX_RANGE_DAYS) });
  return serveDays(st, from, to);
}

const STRUCTURAL = ["goals", "target_date", "runs_per_week", "difficulty", "walk_mode", "fixed_walk_days", "schedule_mode", "busy_days"] as const;

/** The user's own edit: applies directly (their decision), recorded as source 'user'. */
export async function updatePlan(userId: string, patch: Record<string, unknown>, today: string) {
  const plan = await requirePlan(userId);
  const sch = normalizeSchedule(plan.schedule);
  const base: CleanSettings = { goals: withRoles(plan.goals), target_date: plan.target_date, runs_per_week: plan.runs_per_week, difficulty: plan.difficulty, walk_mode: plan.walk_mode, fixed_walk_days: plan.fixed_walk_days, coach_notes: plan.coach_notes, start_date: plan.start_date, schedule_mode: sch.mode, busy_days: sch.busy_days };
  const s = cleanSettings({ ...patch, start_date: undefined } as Partial<CreatePlanInput>, today, base);
  const shoes = patch.shoe_assignments !== undefined ? await cleanShoes(userId, patch.shoe_assignments, plan.shoe_assignments) : plan.shoe_assignments;
  const structural = STRUCTURAL.some((k) => patch[k] !== undefined);
  await inTransaction(async (client) => {
    await client.query(
      `UPDATE run_plans SET goals = $2::jsonb, target_date = $3::date, runs_per_week = $4, difficulty = $5, walk_mode = $6, fixed_walk_days = $7::jsonb,
         coach_notes = $8, shoe_assignments = $9::jsonb, schedule = $10::jsonb, updated_at = now() WHERE plan_id = $1`,
      [plan.plan_id, JSON.stringify(s.goals), s.target_date, s.runs_per_week, s.difficulty, s.walk_mode, JSON.stringify(s.fixed_walk_days), s.coach_notes, JSON.stringify(shoes), JSON.stringify(scheduleFor(s, plan.schedule))],
    );
    if (structural) {
      const tomorrow = addDays(today, 1);
      await client.query(`DELETE FROM run_plan_days WHERE plan_id = $1 AND local_date >= $2::date`, [plan.plan_id, tomorrow]);
      const sup = await client.query<{ id: string }>(
        `UPDATE run_plan_proposals p SET status = 'superseded', decided_at = now()
          WHERE plan_id = $1 AND status IN ('pending', 'scheduled')
            AND EXISTS (SELECT 1 FROM jsonb_array_elements(p.changes) c WHERE (c->>'local_date')::date >= $2::date)
          RETURNING id`,
        [plan.plan_id, tomorrow],
      );
      for (const r of sup.rows) await history(client, plan.plan_id, userId, "proposal_superseded", null, r.id, "Plan settings changed", []);
    }
    await history(client, plan.plan_id, userId, "settings_changed", "user", null, `Settings changed: ${Object.keys(patch).filter((k) => k !== "today").join(", ")}`, [], structural ? { regenerated_from: addDays(today, 1) } : null);
  });
  return getCurrent(userId, today);
}

export async function archivePlan(userId: string) {
  const plan = await activePlan(userId);
  if (!plan) return { ok: true as const, archived: false };
  await inTransaction(async (client) => {
    await client.query(`UPDATE run_plans SET status = 'archived', archived_at = now(), updated_at = now() WHERE plan_id = $1`, [plan.plan_id]);
    await client.query(`UPDATE run_plan_proposals SET status = 'expired', decided_at = now() WHERE plan_id = $1 AND status IN ('pending', 'scheduled')`, [plan.plan_id]);
    await history(client, plan.plan_id, userId, "plan_archived", "user", null, "Plan archived", []);
  });
  return { ok: true as const, archived: true };
}

export async function getHistory(userId: string, limit: number, before: string | null) {
  const plan = await requirePlan(userId);
  const rows = await db.query(
    `SELECT id::text AS id, at, event, source, proposal_id, summary, dates FROM run_plan_history
      WHERE plan_id = $1 AND ($2::timestamptz IS NULL OR at < $2::timestamptz) ORDER BY at DESC, id DESC LIMIT $3`,
    [plan.plan_id, before, Math.min(200, Math.max(1, limit))],
  );
  return { entries: rows };
}

// ─── Grades ───────────────────────────────────────────────────────────────

type StoredGradeInputs = GradeInputs & {
  /** Flexible plans (Dec 2 2026): the run's mid-run changes, the final prescription it was graded on, or why that was refused. */
  audibles?: { kind: string; at_s: number; detail: string | null }[];
  audibles_rejected?: boolean;
  segments_override?: Segment[];
  override_rejected?: string;
  /** "position": the override's blocks carried no `index`; stats were matched by position. */
  override_index?: string;
  kind?: string; pace_delta?: number | null; hr_delta?: number | null;
  hr_low_delta?: number | null; stride_delta?: number | null; decoupling_pct?: number | null; planned_mi?: number | null;
};
interface GradeRow {
  local_date: string; score: number; completion: number; on_target: number | null; consistency: number | null; source: string;
  summary: string | null; summary_source: string; workout_id: string | null; graded_at: string; inputs: StoredGradeInputs | null; kind?: string;
}
async function loadGrades(planId: string, from: string, to: string): Promise<Map<string, GradeRow>> {
  const rows = await db.query<GradeRow>(
    `SELECT g.local_date::text AS local_date, g.score, g.completion, g.on_target, g.consistency, g.source, g.summary, g.summary_source, g.workout_id, g.graded_at, g.inputs, d.kind
       FROM run_plan_grades g LEFT JOIN run_plan_days d ON d.plan_id = g.plan_id AND d.local_date = g.local_date
      WHERE g.plan_id = $1 AND g.local_date BETWEEN $2::date AND $3::date`,
    [planId, from, to],
  );
  return new Map(rows.map((r) => [r.local_date, r]));
}
function gradeRecord(g: GradeRow, st?: Pick<PlanState, "efforts" | "days">): GradeRecord {
  const confidence = distanceConfidence(g.inputs?.distance_source);
  // A pace measured by a guessing pedometer would read as a much better or
  // worse run than it was: the plan doesn't learn paces from it.
  const low = confidence === "low";
  const paceDelta = low ? null : g.inputs?.pace_delta ?? null;
  const reps = g.inputs?.rep_paces_s ?? [];
  const fade = reps.length >= 2 && reps[0] > 0 ? Math.round(((reps[reps.length - 1] - reps[0]) / reps[0]) * 1000) / 10 : null;
  const kind = (g.kind ?? "easy") as GradeRecord["kind"];
  const e = st?.efforts.get(g.local_date) ?? null;
  // A recovery day (every steady block zone 1) is run under zone 2 on purpose: its speed is no zone-2
  // speed. Builds before Dec 3 2026 still measured one from it, which dragged the easy pace down.
  const steady = st?.days.get(g.local_date)?.segments.filter((x) => x.kind === "steady") ?? [];
  const recovery = steady.length > 0 && steady.every((x) => x.zone === 1);
  return {
    local_date: g.local_date, kind, score: g.score, on_target: g.on_target, pace_delta: paceDelta, hr_delta: g.inputs?.hr_delta ?? null, distance_confidence: confidence,
    hr_low_delta: g.inputs?.hr_low_delta ?? null,
    stride_delta: low ? null : g.inputs?.stride_delta ?? null,
    decoupling_pct: g.inputs?.decoupling_pct ?? g.inputs?.derived?.decoupling_pct ?? null,
    z2_speed_mps: low || recovery ? null : g.inputs?.derived?.z2_speed_settled_mps ?? null,
    avg_hr_settled: g.inputs?.derived?.avg_hr_settled ?? null,
    rep_fade_pct: fade,
    rpe: e?.rating ?? null,
    target_rpe: targetRpe(e?.run_type ?? kind),
    distance_mi: g.inputs?.planned_mi ?? st?.days.get(g.local_date)?.distance_mi ?? null,
  };
}

async function storeGrade(st: PlanState, date: string, workoutId: string | null, inputs: StoredGradeInputs, source: "phone" | "server", graded?: Day): Promise<ServedGrade> {
  // `graded`: the run's own final prescription (a valid `segments_override`); else the stored day.
  const day = graded ?? st.days.get(date)!;
  const g = gradeSession(day, inputs);
  const summary = gradeSummaryTemplate(day, g);
  const rows = await db.query<GradeRow>(
    `INSERT INTO run_plan_grades (plan_id, local_date, user_id, workout_id, score, completion, on_target, consistency, source, summary, summary_source, inputs, graded_at)
     VALUES ($1, $2::date, $3, $4, $5, $6, $7, $8, $9, $10, 'template', $11::jsonb, now())
     ON CONFLICT (plan_id, local_date) DO UPDATE SET workout_id = EXCLUDED.workout_id, score = EXCLUDED.score, completion = EXCLUDED.completion,
       on_target = EXCLUDED.on_target, consistency = EXCLUDED.consistency, source = EXCLUDED.source,
       summary = CASE WHEN run_plan_grades.summary_source = 'template' THEN EXCLUDED.summary ELSE run_plan_grades.summary END,
       inputs = EXCLUDED.inputs, graded_at = now()
     WHERE EXCLUDED.source = 'phone' OR run_plan_grades.source = 'server'
     RETURNING local_date::text AS local_date, score, completion, on_target, consistency, source, summary, summary_source, workout_id, graded_at, inputs`,
    [st.plan.plan_id, date, st.plan.user_id, workoutId, g.score, g.completion, g.on_target, g.consistency, source, summary,
      JSON.stringify({ ...inputs, pace_delta: g.pace_delta, hr_delta: g.hr_delta, hr_low_delta: g.hr_low_delta, stride_delta: g.stride_delta, decoupling_pct: g.decoupling_pct, planned_mi: day.distance_mi })],
  );
  const r = rows[0] ?? st.grades.get(date)!;
  if (rows[0]) st.grades.set(date, { ...rows[0], kind: day.kind });
  return serveGrade(r);
}

/** Contract v3 §2: the run's 15 s series (≤ 960 rows) — validated, stored server-side for re-analysis. */
const SERIES_COLS = ["t_s", "hr", "hr_age_s", "speed_mps", "speed_src", "incline_pct", "cadence_spm", "seg", "target_pace_s", "adjusted_pace_s", "cue"];
const SPEED_SRCS = ["ftms", "watch", "gps", "pedometer"];
const SERIES_CUES = ["none", "high", "rising", "low", "walk", "run_again", "unwind", "pace_fast", "pace_slow", "climb", "climb_down"];
export function normalizeSeries(raw: unknown): { v: number; step_s: number; cols: string[]; rows: unknown[][] } | null {
  if (raw == null) return null;
  const bad = (field: string) => new RunPlanError("invalid_series", 400, { field });
  if (typeof raw !== "object" || Array.isArray(raw)) throw bad("series");
  const r = raw as Record<string, any>;
  if (r.v !== 1) throw bad("v");
  const step = Number(r.step_s);
  if (!Number.isFinite(step) || step < 5 || step > 60) throw bad("step_s");
  if (!Array.isArray(r.cols) || r.cols.length !== SERIES_COLS.length || r.cols.some((c: unknown, i: number) => c !== SERIES_COLS[i])) throw bad("cols");
  if (!Array.isArray(r.rows) || r.rows.length > 960) throw bad("rows");
  const x = (v: unknown, lo: number, hi: number) => (v == null || !Number.isFinite(Number(v)) || Number(v) < lo || Number(v) > hi ? null : Math.round(Number(v) * 1000) / 1000);
  const rows = r.rows.map((row: unknown) => {
    if (!Array.isArray(row) || row.length !== SERIES_COLS.length) throw bad("row");
    const [t, hr, age, spd, src, inc, cad, seg, tgt, adj, cue] = row;
    const tt = x(t, 0, 86400);
    if (tt == null) throw bad("t_s");
    return [tt, x(hr, 30, 240), x(age, 0, 3600), x(spd, 0, 12), SPEED_SRCS.includes(src) ? src : null, x(inc, -10, 40), x(cad, 0, 300), x(seg, 0, 200), x(tgt, 120, 2400), x(adj, 120, 2400), SERIES_CUES.includes(cue) ? cue : null];
  });
  return { v: 1, step_s: step, cols: SERIES_COLS, rows };
}

export async function submitGrade(userId: string, body: any, today: string) {
  const date = body?.local_date;
  if (!isIsoDate(date) || date > today || date < addDays(today, -7)) throw new RunPlanError("invalid_today", 400, { field: "local_date" });
  const st = await loadState(userId, today);
  const day = st.days.get(date);
  if (!day || day.kind === "walk") throw new RunPlanError("day_not_found", 404);
  const n = (v: unknown, lo: number, hi: number) => (v == null ? null : Number.isFinite(Number(v)) && Number(v) >= lo && Number(v) <= hi ? Number(v) : (() => { throw new RunPlanError("invalid_checkin", 400); })());
  const segs = Array.isArray(body.segments) ? body.segments.slice(0, 100).map((s: any) => ({ index: n(s.index, 0, 200)!, scored_s: n(s.scored_s, 0, 36000)!, in_band_s: n(s.in_band_s, 0, 36000)!, too_fast_s: n(s.too_fast_s, 0, 36000) ?? 0, too_slow_s: n(s.too_slow_s, 0, 36000) ?? 0, avg_pace_s: n(s.avg_pace_s, 120, 2400), avg_hr: n(s.avg_hr, 40, 230) })) : undefined;
  const inputs: GradeInputs = {
    actual_distance_mi: n(body.actual_distance_mi, 0, 100) ?? st.runs.filter((r) => r.local_date === date).reduce((a, r) => a + r.distance_mi, 0),
    segments: segs,
    rep_paces_s: Array.isArray(body.rep_paces_s) ? body.rep_paces_s.slice(0, 40).map((x: unknown) => n(x, 60, 2400)!) : undefined,
    easy_hr_drift_pct: n(body.easy_hr_drift_pct, -50, 100),
    avg_hr: n(body.avg_hr, 40, 230),
    distance_source: (DISTANCE_SOURCES as readonly string[]).includes(body.distance_source) ? (body.distance_source as DistanceSource) : null,
    derived: normalizeDerived(body.derived),
    prescription_version: n(body.prescription_version, 0, 1_000_000),
  };
  // A bad series never costs the run its grade: drop it, keep the grade,
  // and note why (the averages and derived block still grade the run).
  let series: ReturnType<typeof normalizeSeries> = null;
  try {
    series = normalizeSeries(body.series);
  } catch (e) {
    if (!(e instanceof RunPlanError)) throw e;
    inputs.series_rejected = String((e as any).extra?.field ?? "series");
  }
  // A series without the phone's decoupling: derive it here (Friel Pa:HR), so the learning still sees it.
  const fromSeries = inputs.derived?.decoupling_pct == null ? seriesDecoupling(series) : null;
  if (fromSeries) inputs.derived = { ...(inputs.derived ?? {}), decoupling_pct: fromSeries.decoupling_pct, avg_hr_settled: inputs.derived?.avg_hr_settled ?? fromSeries.avg_hr_settled };
  if (inputs.easy_hr_drift_pct == null && inputs.derived?.decoupling_pct != null) inputs.easy_hr_drift_pct = inputs.derived.decoupling_pct;
  const workoutId = typeof body.workout_id === "string" ? body.workout_id.slice(0, 255) : null;
  // Mid-run changes (contract §6): a malformed list is dropped, never the grade.
  const stored: StoredGradeInputs = inputs;
  if (body.audibles != null) {
    const ok = Array.isArray(body.audibles) && body.audibles.length <= 10 && body.audibles.every((a: any) => a && (AUDIBLE_KINDS as readonly string[]).includes(a.kind) && Number.isFinite(Number(a.at_s)) && Number(a.at_s) >= 0 && Number(a.at_s) <= 86400 && (a.detail == null || typeof a.detail === "string"));
    if (ok) stored.audibles = body.audibles.map((a: any) => ({ kind: a.kind, at_s: Math.round(Number(a.at_s)), detail: typeof a.detail === "string" ? a.detail.slice(0, 200) : null }));
    else stored.audibles_rejected = true;
  }
  let gradedDay: Day | undefined;
  if (body.segments_override != null) {
    const limits = dayLimits(date, st.days, planHistory(adaptContext(st)));
    const chk = checkSegmentsOverride(day, body.segments_override, limits, st.bctx);
    if (chk.ok) {
      gradedDay = { ...day, segments: chk.segments, distance_mi: chk.distance_mi };
      stored.segments_override = chk.segments;
      // The phone's stats key on each block's `index` (original blocks keep
      // theirs, added ones come after the last original), while the override
      // is in run order: grade each stat against its block's POSITION here.
      const raw = body.segments_override as any[];
      const pos = new Map<number, number>();
      raw.forEach((x, i) => { if (Number.isInteger(x?.index) && !pos.has(x.index)) pos.set(x.index, i); });
      if (pos.size === raw.length && stored.segments) {
        stored.segments = stored.segments.filter((sg) => pos.has(sg.index)).map((sg) => ({ ...sg, index: pos.get(sg.index)! }));
      } else if (pos.size !== raw.length) {
        // No usable indexes: positions are all there is (an older phone).
        stored.override_index = "position";
      }
    } else stored.override_rejected = chk.field;
  }
  const grade = await storeGrade(st, date, workoutId, stored, "phone", gradedDay);
  if (series || inputs.derived) {
    await db.query(
      `INSERT INTO run_plan_run_series (plan_id, user_id, local_date, workout_id, prescription_version, series, derived)
       VALUES ($1, $2, $3::date, $4, $5, $6::jsonb, $7::jsonb)
       ON CONFLICT (plan_id, local_date) DO UPDATE SET workout_id = EXCLUDED.workout_id, prescription_version = EXCLUDED.prescription_version,
         series = COALESCE(EXCLUDED.series, run_plan_run_series.series), derived = COALESCE(EXCLUDED.derived, run_plan_run_series.derived), created_at = now()`,
      [st.plan.plan_id, st.plan.user_id, date, workoutId, inputs.prescription_version ?? null, series ? JSON.stringify(series) : null, inputs.derived ? JSON.stringify(inputs.derived) : null],
    );
  }
  // Optional effort guess riding along (same as POST /effort for this workout).
  let effort: ServedEffort | null = null;
  if (body.effort != null) {
    if (typeof body.effort !== "object" || Array.isArray(body.effort)) throw new RunPlanError("invalid_effort", 400, { field: "effort" });
    effort = (await storeEffort(st, { ...body.effort, local_date: date, workout_id: body.workout_id }, today)).effort;
  }
  const proposals = await runFormulaPassInState(st, "after_run");
  return { grade, proposals, effort };
}

/** Server fallback grade from distance, average pace and splits. */
async function serverGrade(st: PlanState, date: string): Promise<void> {
  const day = st.days.get(date);
  if (!day || day.kind === "walk") return;
  const existing = st.grades.get(date);
  if (existing?.source === "phone") return;
  const runs = st.runs.filter((r) => r.local_date === date);
  if (!runs.length) return;
  const mi = runs.reduce((a, r) => a + r.distance_mi, 0);
  const secs = runs.reduce((a, r) => a + (r.moving_s ?? r.duration_s), 0);
  const splits = runs.flatMap((r) => r.splits ?? []).filter((s) => (s.distance_mi ?? 0) >= 0.9 && s.pace_s).map((s) => s.pace_s!);
  await storeGrade(st, date, runs[runs.length - 1].workout_id, { actual_distance_mi: mi, avg_pace_s: mi > 0 ? secs / mi : null, split_paces_s: splits }, "server");
}

// ─── Check-ins ────────────────────────────────────────────────────────────

export async function recordCheckin(userId: string, body: any, today: string) {
  const date = body?.local_date ?? today;
  if (!isIsoDate(date) || date < addDays(today, -1) || date > addDays(today, 1)) throw new RunPlanError("invalid_checkin", 400, { field: "local_date" });
  const int = (v: unknown, lo: number, hi: number) => {
    if (v == null) return null;
    const x = Number(v);
    if (!Number.isFinite(x) || x < lo || x > hi) throw new RunPlanError("invalid_checkin", 400);
    return Math.round(x);
  };
  const energy = int(body.energy, 0, 10);
  const soreness = int(body.soreness, 0, 10);
  const time = int(body.time_available_min, 10, 240);
  const further = body.go_further_mi == null ? null : Number(body.go_further_mi);
  if (further != null && (!Number.isFinite(further) || further <= 0 || further > 60)) throw new RunPlanError("invalid_checkin", 400);
  if (body.text != null && (typeof body.text !== "string" || body.text.length > 1000)) throw new RunPlanError("invalid_checkin", 400);
  const st = await loadState(userId, today);
  const day = st.days.get(date);
  if (further != null && day && further > Math.max(2, day.distance_mi * 2)) throw new RunPlanError("invalid_checkin", 400, { field: "go_further_mi" });
  const ins = await db.query<{ id: string; created_at: string }>(
    `INSERT INTO run_plan_checkins (user_id, plan_id, local_date, time_available_min, energy, soreness, go_further_mi, text, coach_mode)
     VALUES ($1, $2, $3::date, $4, $5, $6, $7, $8, $9) RETURNING id, created_at`,
    [userId, st.plan.plan_id, date, time, energy, soreness, further, body.text ?? null, body.coach_mode == null ? null : Boolean(body.coach_mode)],
  );
  // Low energy several days running → a lighter few days.
  const recent = await db.query<{ local_date: string; low: boolean }>(
    `SELECT local_date::text AS local_date, bool_or(energy <= 3 OR soreness >= 7) AS low FROM run_plan_checkins
      WHERE user_id = $1 AND local_date BETWEEN $2::date - 6 AND $2::date GROUP BY local_date`,
    [userId, date],
  );
  const lowDays = new Map(recent.map((r) => [r.local_date, r.low]));
  let streak = 0;
  for (let d = date; lowDays.get(d); d = addDays(d, -1)) streak++;
  let proposal: ServedProposal | null = null;
  const draft = checkinProposal(adaptContext({ ...st, pending: [] }), { local_date: date, time_available_min: time, energy, soreness, go_further_mi: further }, streak);
  if (draft) {
    try {
      proposal = await createProposalInState(st, { source: "formula", ...draft, dedupe_key: null });
    } catch (e) {
      if (!(e instanceof RunPlanError)) throw e;
      console.warn("[runPlans] check-in proposal refused:", e.code, e.extra);
    }
  }
  if (proposal) await db.query(`UPDATE run_plan_checkins SET proposal_id = $2 WHERE id = $1`, [ins[0].id, proposal.id]);
  return {
    checkin: { id: ins[0].id, created_at: ins[0].created_at, local_date: date, time_available_min: time, energy, soreness, go_further_mi: further, text: body.text ?? null, coach_mode: body.coach_mode ?? null, proposal_id: proposal?.id ?? null },
    proposal,
  };
}

/** Counted runs (and optionally walks) in [from, to], ≤ 120 days, with splits. User-facing coach MCP `get_runs`. */
export async function getRuns(userId: string, from: string, to: string, includeWalks = false): Promise<ActualRun[]> {
  if (!isIsoDate(from) || !isIsoDate(to)) throw new RunPlanError("invalid_today", 400, { field: "from/to" });
  if (from > to) [from, to] = [to, from];
  if ((Date.parse(to) - Date.parse(from)) / 86_400_000 > MAX_RANGE_DAYS) throw new RunPlanError("range_too_large", 400, { max_days: MAX_RANGE_DAYS });
  return loadRuns(userId, from, to, includeWalks);
}

export async function listCheckins(userId: string, from: string, to: string) {
  return db.query(
    `SELECT id, local_date::text AS local_date, time_available_min, energy, soreness, go_further_mi, text, coach_mode, proposal_id, created_at
       FROM run_plan_checkins WHERE user_id = $1 AND local_date BETWEEN $2::date AND $3::date ORDER BY created_at DESC LIMIT 200`,
    [userId, from, to],
  );
}

// ─── Effort guess (RPE) and learning (spec §9) ───────────────────────────

interface EffortRow {
  workout_id: string;
  local_date: string;
  run_type: string;
  effort_type: EffortType;
  features: EffortFeatures;
  raw_guess: number;
  offset_applied: number;
  guess: number;
  user_rating: number | null;
  rated_at: string | null;
  note: string | null;
  noted_at: string | null;
  created_at: string;
  updated_at: string;
}
export interface ServedEffort extends Omit<EffortRow, "offset_applied"> {
  offset: number;
  guess_label: string;
  reason: string;
  delta: number | null;
}
const EFFORT_COLS = `workout_id, local_date::text AS local_date, run_type, effort_type, features, raw_guess, offset_applied, guess, user_rating, rated_at, note, noted_at, created_at, updated_at`;
function serveEffort(r: EffortRow): ServedEffort {
  const { offset_applied, ...rest } = r;
  return {
    ...rest,
    raw_guess: Number(r.raw_guess),
    offset: Number(offset_applied),
    guess_label: rpeLabel(r.guess),
    reason: effortReason(r.features ?? normalizeEffortFeatures({}), r.run_type),
    delta: r.user_rating != null ? r.user_rating - r.guess : null,
  };
}

/** Per-type calibration from the user's last 30 rated runs of each type (oldest first). */
/** `excludeWorkoutId`: leave that run's own rating out (the offset applied TO a run never includes it). */
export async function effortCalibration(userId: string, excludeWorkoutId: string | null = null): Promise<Calibration[]> {
  const rows = await db.query<{ effort_type: EffortType; raw_guess: number; user_rating: number }>(
    `SELECT effort_type, raw_guess, user_rating FROM (
        SELECT effort_type, raw_guess, user_rating, rated_at, workout_id,
               row_number() OVER (PARTITION BY effort_type ORDER BY rated_at DESC, workout_id DESC) AS rn
          FROM run_effort_ratings WHERE user_id = $1 AND user_rating IS NOT NULL AND ($2::text IS NULL OR workout_id <> $2)) x
      WHERE rn <= 30 ORDER BY rated_at, workout_id`,
    [userId, excludeWorkoutId],
  );
  return EFFORT_TYPES.map((t) => calibrationFrom(t, rows.filter((r) => r.effort_type === t).map((r) => ({ raw_guess: Number(r.raw_guess), user_rating: r.user_rating }))));
}

async function storeEffort(st: PlanState, body: any, today: string): Promise<{ effort: ServedEffort; calibration: Calibration[] }> {
  const date = body?.local_date;
  if (!isIsoDate(date) || date > today || date < addDays(today, -7)) throw new RunPlanError("invalid_effort", 400, { field: "local_date" });
  const wid = body?.workout_id;
  if (typeof wid !== "string" || !wid.trim() || wid.length > 255) throw new RunPlanError("invalid_effort", 400, { field: "workout_id" });
  const raw = Number(body?.raw_guess);
  if (body?.raw_guess == null || !Number.isFinite(raw) || raw < 1 || raw > 10) throw new RunPlanError("invalid_effort", 400, { field: "raw_guess" });
  let runType: string;
  if (body.run_type != null) {
    if (!DAY_KINDS.includes(body.run_type) || body.run_type === "walk") throw new RunPlanError("invalid_effort", 400, { field: "run_type" });
    runType = body.run_type;
  } else {
    const day = st.days.get(date) ?? (await loadDays(st.plan.plan_id, date, date)).get(date)?.day;
    if (!day) throw new RunPlanError("day_not_found", 404);
    if (day.kind === "walk") throw new RunPlanError("invalid_effort", 400, { field: "run_type" });
    runType = day.kind;
  }
  let features: EffortFeatures;
  try {
    features = normalizeEffortFeatures(body.features);
  } catch (e) {
    if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
    throw e;
  }
  const type = effortTypeFor(runType)!;
  // First submission wins: the guess the runner saw is what their rating is compared with,
  // so a re-send never rewrites raw_guess / offset / guess (or anything else).
  const existing = await db.query<EffortRow>(`SELECT ${EFFORT_COLS} FROM run_effort_ratings WHERE user_id = $1 AND workout_id = $2`, [st.plan.user_id, wid]);
  if (existing[0]) return { effort: serveEffort(existing[0]), calibration: await effortCalibration(st.plan.user_id) };
  const calibration = await effortCalibration(st.plan.user_id, wid);
  const g = servedGuess(raw, calibration.find((c) => c.effort_type === type) ?? null);
  const rows = await db.query<EffortRow>(
    `INSERT INTO run_effort_ratings (user_id, plan_id, workout_id, local_date, run_type, effort_type, features, raw_guess, offset_applied, guess)
     VALUES ($1, $2, $3, $4::date, $5, $6, $7::jsonb, $8, $9, $10)
     ON CONFLICT (user_id, workout_id) DO NOTHING
     RETURNING ${EFFORT_COLS}`,
    [st.plan.user_id, st.plan.plan_id, wid, date, runType, type, JSON.stringify(features), Math.round(raw * 10) / 10, g.offset, g.guess],
  );
  // Lost a race with a concurrent first submission: serve that one.
  const row = rows[0] ?? (await db.query<EffortRow>(`SELECT ${EFFORT_COLS} FROM run_effort_ratings WHERE user_id = $1 AND workout_id = $2`, [st.plan.user_id, wid]))[0];
  return { effort: serveEffort(row), calibration };
}

/** POST /run-plans/effort — the phone's raw guess + features; served guess = raw + calibration. */
export async function submitEffort(userId: string, body: any, today: string) {
  const st = await loadState(userId, today, { ahead: 1 });
  return storeEffort(st, body ?? {}, today);
}

async function effortRow(userId: string, workoutId: string): Promise<EffortRow> {
  if (typeof workoutId !== "string" || !workoutId || workoutId.length > 255) throw new RunPlanError("effort_not_found", 404);
  const r = await db.query<EffortRow>(`SELECT ${EFFORT_COLS} FROM run_effort_ratings WHERE user_id = $1 AND workout_id = $2`, [userId, workoutId]);
  if (!r[0]) throw new RunPlanError("effort_not_found", 404);
  return r[0];
}
export async function getEffort(userId: string, workoutId: string) {
  const [row, calibration] = await Promise.all([effortRow(userId, workoutId), effortCalibration(userId)]);
  return { effort: serveEffort(row), calibration };
}
export async function listEfforts(userId: string, from: string, to: string) {
  if (!isIsoDate(from) || !isIsoDate(to)) throw new RunPlanError("invalid_today", 400, { field: "from/to" });
  if (from > to) [from, to] = [to, from];
  if ((Date.parse(to) - Date.parse(from)) / 86_400_000 > MAX_RANGE_DAYS) throw new RunPlanError("range_too_large", 400, { max_days: MAX_RANGE_DAYS });
  const [rows, calibration] = await Promise.all([
    db.query<EffortRow>(`SELECT ${EFFORT_COLS} FROM run_effort_ratings WHERE user_id = $1 AND local_date BETWEEN $2::date AND $3::date ORDER BY local_date DESC, created_at DESC LIMIT 500`, [userId, from, to]),
    effortCalibration(userId),
  ]);
  return { efforts: rows.map(serveEffort), calibration };
}

/** Recent efforts + calibration + signals, for the coach model's context and the overseer. */
export async function effortSummary(userId: string, limit = 10) {
  const [rows, calibration] = await Promise.all([
    db.query<EffortRow>(`SELECT ${EFFORT_COLS} FROM run_effort_ratings WHERE user_id = $1 ORDER BY local_date DESC, created_at DESC LIMIT $2`, [userId, limit]),
    effortCalibration(userId),
  ]);
  const rated = rows.filter((r) => r.user_rating != null).map((r) => ({ workout_id: r.workout_id, local_date: r.local_date, effort_type: r.effort_type, guess: r.guess, user_rating: r.user_rating! }));
  return {
    recent: rows.map(serveEffort),
    calibration,
    signals: {
      fatigue: rated.length > 0 && rated[0].user_rating >= rated[0].guess + 2,
      progression: EFFORT_TYPES.find((t) => progressionSignal(rated, t)) ?? null,
    },
  };
}

/**
 * POST /run-plans/effort/:workoutId/rating — the user's correction (1–10, null clears).
 * Rated ≥ 2 above the guess → `effort_fatigue` proposal; 3 of the last 4 of a
 * type ≥ 2 below → `effort_progression` proposal. Proposals only.
 */
export async function rateEffort(userId: string, workoutId: string, body: any, today: string) {
  const r = body?.rating;
  if (r !== null && (!Number.isInteger(r) || r < 1 || r > 10)) throw new RunPlanError("invalid_effort", 400, { field: "rating" });
  await effortRow(userId, workoutId);
  const rows = await db.query<EffortRow>(
    `UPDATE run_effort_ratings SET user_rating = $3, rated_at = CASE WHEN $3::smallint IS NULL THEN NULL ELSE now() END, updated_at = now()
      WHERE user_id = $1 AND workout_id = $2 RETURNING ${EFFORT_COLS}`,
    [userId, workoutId, r],
  );
  const row = rows[0];
  const calibration = await effortCalibration(userId);
  let proposals: ServedProposal[] = [];
  if (r != null) {
    const plan = await activePlan(userId);
    if (plan) {
      const st = await loadState(userId, today, { plan });
      const ctx = adaptContext(st);
      const rated: RatedEffort = { workout_id: row.workout_id, local_date: row.local_date, effort_type: row.effort_type, guess: row.guess, user_rating: r, run_type: row.run_type };
      const drafts: ProposalDraft[] = [];
      const fat = effortFatigueProposal(ctx, rated);
      if (fat) drafts.push(fat);
      const recent = await db.query<{ workout_id: string; local_date: string; effort_type: EffortType; guess: number; user_rating: number; run_type: string }>(
        `SELECT workout_id, local_date::text AS local_date, effort_type, guess, user_rating, run_type FROM run_effort_ratings
          WHERE user_id = $1 AND effort_type = $2 AND user_rating IS NOT NULL ORDER BY local_date DESC, rated_at DESC LIMIT 4`,
        [userId, row.effort_type],
      );
      const paceBusy = st.pending.some((p) => p.kind === "pace_update" || p.kind === "effort_progression");
      if (!fat && !paceBusy && progressionSignal(recent, row.effort_type)) {
        const prog = effortProgressionProposal(ctx, row.effort_type, row.workout_id);
        if (prog) drafts.push(prog);
      }
      proposals = await createDrafts(st, drafts);
    }
  }
  return { effort: serveEffort(row), calibration, proposals };
}

/**
 * POST /effort/:workoutId/note: the runner's own words about the run (Dec 6 2026). Saved on the
 * effort row (the coach context and the AI coach read it with the rating), answered with a short
 * reply, and when it names a body part or tiredness, a lighter next hard session is PROPOSED (the
 * runner decides; nothing changes on its own). An empty note clears it.
 */
export async function noteEffort(userId: string, workoutId: string, body: any, today: string) {
  const raw = body?.note;
  if (raw != null && typeof raw !== "string") throw new RunPlanError("invalid_effort", 400, { field: "note" });
  const note = typeof raw === "string" ? raw.trim().slice(0, 1000) : "";
  await effortRow(userId, workoutId);
  const rows = await db.query<EffortRow>(
    `UPDATE run_effort_ratings SET note = $3, noted_at = CASE WHEN $3::text IS NULL THEN NULL ELSE now() END, updated_at = now()
      WHERE user_id = $1 AND workout_id = $2 RETURNING ${EFFORT_COLS}`,
    [userId, workoutId, note || null],
  );
  const row = rows[0];
  const signal = note ? noteSignal(note) : null;
  let proposals: ServedProposal[] = [];
  let afterLong = false;
  let lighter: string | null = null;
  if (signal && (signal.parts.length || signal.tired)) {
    const plan = await activePlan(userId);
    if (plan) {
      const st = await loadState(userId, today, { plan });
      const ctx = adaptContext(st);
      afterLong = st.days.get(addDays(row.local_date, -1))?.kind === "long";
      const draft = noteLighterProposal(ctx, row.workout_id, row.local_date, signal);
      if (draft) {
        proposals = await createDrafts(st, [draft]);
        if (proposals.length) lighter = weekdayName(draft.changes[0].local_date);
      }
    }
  }
  return { effort: serveEffort(row), reply: note ? noteReply(signal, afterLong, lighter) : null, proposals };
}

// ─── Formula pass (after upload, first open, nightly) ────────────────────

export type Trigger = "after_run" | "first_open" | "nightly" | "checkin" | "profile";

async function runFormulaPassInState(st: PlanState, _trigger: Trigger): Promise<ServedProposal[]> {
  await expirePast(st.plan.plan_id, st.plan.user_id, st.today);
  const ctx = adaptContext(st);
  const drafts: ProposalDraft[] = [];
  const ret = returnFromBreakProposal(ctx);
  if (ret) drafts.push(ret);
  else {
    // Safety first (#22): fatigue and overdoing-it drafts claim their days before any pace draft.
    drafts.push(...walkDayProposals(ctx));
    drafts.push(...missedRunProposals(ctx));
    const hold = longRunHoldProposal(ctx);
    if (hold) drafts.push(hold);
    const pace = paceUpdateProposal(ctx);
    if (pace) drafts.push(pace);
    const easyPace = easyPaceProposal(ctx);
    if (easyPace) drafts.push(easyPace);
    const strides = strideProposal(ctx);
    if (strides) drafts.push(strides);
  }
  const out = await createDrafts(st, drafts);
  const promo = await promotionProposal(st);
  if (promo) out.push(promo);
  return out;
}

/** Store formula drafts as pending proposals (each built on the plan as it stands). */
async function createDrafts(st: PlanState, drafts: ProposalDraft[]): Promise<ServedProposal[]> {
  const out: ServedProposal[] = [];
  for (const d of drafts) {
    // A safety draft supersedes unanswered pace proposals on its days (#22).
    if (SAFETY_KINDS.has(d.kind) || (d.kind === "adjust" && d.dedupe_key?.startsWith("fatigue:"))) {
      const dates = d.changes.map((c) => c.local_date);
      const sup = st.pending.filter((p) => PACE_KINDS.has(p.kind) && p.changes.some((c) => dates.includes(c.local_date)));
      if (sup.length) {
        await db.query(`UPDATE run_plan_proposals SET status = 'superseded', decided_at = now() WHERE id = ANY($1::uuid[]) AND status IN ('pending', 'scheduled')`, [sup.map((p) => p.id)]);
        for (const p of sup) await history(db, st.plan.plan_id, st.plan.user_id, "proposal_superseded", null, p.id, "A safety change took these days", dates);
        st.pending = st.pending.filter((p) => !sup.includes(p));
      }
    }
    // Skip any that now overlap a newer pending one.
    const busy = new Set(st.pending.flatMap((p) => p.changes.map((c) => c.local_date)));
    if (d.changes.some((c) => busy.has(c.local_date))) continue;
    try {
      const patch = d.plan_patch ? { ...d.plan_patch, prev: { pace_factor: st.plan.baseline.pace_factor ?? 1 } } : null;
      const dflt = d.kind === "pace_update" || d.kind === "effort_progression" ? "Pace update (research rule 20)." : "Formula adjustment.";
      const p = await createProposalInState(st, { source: "formula", kind: d.kind, title: d.title, reason: d.reason, goal_impact: d.goal_impact, changes: d.changes, deviation_reason: d.deviation_reason ?? dflt, dedupe_key: d.dedupe_key, plan_patch: patch });
      if (p) out.push(p);
    } catch (e) {
      if (!(e instanceof RunPlanError)) throw e;
      console.warn("[runPlans] formula proposal refused:", e.code, JSON.stringify(e.extra));
    }
  }
  return out;
}

const goalName = (g: Goal) =>
  g.type === "distance_time" ? `${g.distance === "custom" ? `${g.distance_mi} mi` : g.distance === "half" ? "half marathon" : g.distance === "5k" ? "5K" : g.distance === "10k" ? "10K" : g.distance}${g.target_s ? ` in ${formatDuration(g.target_s)}` : ""}` : g.type === "just_improve" ? "just improve" : "burn more calories";

/**
 * Primary achieved (a qualifying run or best effort since the phase start)
 * and a secondary exists → a `goal_promotion` PROPOSAL: the secondary becomes
 * the primary with its own phases from tomorrow. Once per primary goal.
 */
async function promotionProposal(st: PlanState): Promise<ServedProposal | null> {
  const prim = primaryGoal(st.settings.goals);
  const sec = secondaryGoal(st.settings.goals);
  if (!sec) return null;
  const a = goalAchievement(prim, st.runs.filter((r) => r.local_date <= st.today), st.profile, st.settings.start_date);
  if (!a) return null;
  const key = `promote:${prim.type}:${prim.distance ?? ""}:${prim.target_s ?? ""}:${prim.target_date ?? ""}`;
  const tomorrow = addDays(st.today, 1);
  const newPrimary: Goal = { ...sec, role: "primary", target_date: sec.target_date && sec.target_date >= addDays(tomorrow, 14) ? sec.target_date : null };
  const hist: RunHistoryItem[] = [...st.runs.filter((r) => r.local_date < st.today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...st.profileRun];
  const td = st.days.get(st.today);
  if (td && td.kind !== "walk") hist.push({ local_date: st.today, distance_mi: td.distance_mi });
  for (const first of [tomorrow, addDays(tomorrow, 1)]) {
    const settings: PlanSettings = { ...st.settings, goals: [newPrimary], target_date: newPrimary.target_date ?? null, start_date: first };
    const days = generateDays({ ...st.gen, settings }, first, addDays(tomorrow, 13), hist);
    if (!days.length) return null;
    try {
      return await createProposalInState(st, {
        source: "formula",
        kind: "goal_promotion",
        title: `Goal reached: make the ${goalName(sec)} your main goal?`,
        reason: `You did the ${goalName(prim)} (${formatDuration(a.seconds)} on ${a.local_date}). The plan rebuilds around the ${goalName(sec)} with its own phases.`,
        goal_impact: null,
        changes: days.map((d) => ({ local_date: d.local_date, after: d.day })),
        deviation_reason: "New primary goal: the plan restarts its phases.",
        dedupe_key: key,
        allow_new_days: true,
        plan_patch: {
          goals: [newPrimary],
          target_date: newPrimary.target_date ?? null,
          phase_start: first,
          prev: { goals: st.plan.goals, target_date: st.plan.target_date, phase_start: st.plan.baseline.phase_start ?? null },
        },
      });
    } catch (e) {
      if (!(e instanceof RunPlanError)) throw e;
      if (e.code !== "hard_rule_violation") {
        console.warn("[runPlans] goal promotion refused:", e.code, JSON.stringify(e.extra));
        return null;
      }
    }
  }
  return null;
}

/** A new fitness profile VDOT differing ≥ 2% from the plan's → pace_update proposal. */
async function profilePaceProposal(userId: string, today: string): Promise<ServedProposal[]> {
  const st = await loadState(userId, today);
  // The ENDURANCE VDOT (5K+ efforts first): a fast all-out mile must not move easy/long paces (audit #25).
  const v = st.profile ? resolveVdot(st.profile).vdot : null;
  if (!v) return [];
  const eff = st.plan.baseline.vdot / (st.plan.baseline.pace_factor ?? 1);
  if (Math.abs(v / eff - 1) < 0.02) return [];
  const sp = speedVdots(st.profile, v);
  const paces = zone2Paces(pacesFor(v, "vdot", 1, sp), st.profile, st.bctx.hr);
  const bctx = { ...st.bctx, paces };
  const changes: ProposedChange[] = [];
  for (const d of dateRange(today, addDays(today, 14))) {
    const day = st.days.get(d);
    if (!day || day.kind === "walk" || day.kind === "race") continue;
    changes.push({ local_date: d, after: rebuild(day, { pace_factor: null }, bctx) });
  }
  if (!changes.length) return [];
  const faster = v > eff;
  const p = await createProposalInState(st, {
    source: "formula",
    kind: "pace_update",
    title: faster ? "Your fitness went up: faster paces" : "Gentler paces for now",
    reason: faster ? "Your latest runs show a higher fitness estimate." : "Your latest runs show a lower fitness estimate.",
    goal_impact: { label: "5K estimate", before_s: estimateFor(eff, 3.10686), after_s: estimateFor(v, 3.10686) },
    changes,
    deviation_reason: "New fitness estimate (research rule 20).",
    dedupe_key: `vdot:${Math.round(v * 10)}:${st.profile?.computed_at ?? today}`,
    plan_patch: { vdot: v, pace_factor: 1, vdot_i: sp.i > v ? sp.i : null, vdot_r: sp.r > v ? sp.r : null, prev: { vdot: st.plan.baseline.vdot, pace_factor: st.plan.baseline.pace_factor ?? 1, vdot_i: st.plan.baseline.vdot_i ?? null, vdot_r: st.plan.baseline.vdot_r ?? null } } as any,
  });
  return p ? [p] : [];
}

export async function runFormulaPass(userId: string, today: string, trigger: Trigger): Promise<ServedProposal[]> {
  const plan = await activePlan(userId);
  if (!plan) return [];
  await applyScheduledFor(plan.plan_id, dateRange(addDays(today, -7), addDays(today, -1)), today);
  const st = await loadState(userId, today, { plan });
  return runFormulaPassInState(st, trigger);
}

/** First app open of the day: once per local day. */
export async function openPlan(userId: string, today: string) {
  const plan = await requirePlan(userId);
  const claimed = await db.query(`UPDATE run_plans SET last_open_date = $2::date WHERE plan_id = $1 AND (last_open_date IS NULL OR last_open_date < $2::date) RETURNING 1`, [plan.plan_id, today]);
  const fresh = claimed.length ? await runFormulaPass(userId, today, "first_open") : [];
  const st = await loadState(userId, today);
  const nr = nextRunDate(st);
  return { ran: claimed.length > 0, new_proposals: fresh, pending_proposals: st.pending.map((p) => serveProposal(p, nr)), ai: await getAiStatus(userId, true) };
}

/** Hook from the workout upload (fire-and-forget): apply after-run proposals, grade, formula pass. */
export async function onWorkoutsUploaded(userId: string, workoutIds: string[]): Promise<void> {
  if (!workoutIds.length) return;
  const plan = await activePlan(userId);
  if (!plan) return;
  const rows = await db.query<{ local_date: string }>(
    `SELECT DISTINCT local_date::text AS local_date FROM workouts WHERE user_id = $1 AND workout_id = ANY($2) AND workout_type = 'running' AND ${countedWorkoutSql("workouts")}
       AND local_date >= CURRENT_DATE - 7`,
    [userId, workoutIds],
  );
  if (!rows.length) return;
  const dates = rows.map((r) => r.local_date).sort();
  const lt = await db.query<{ today: string }>(`SELECT ((now() AT TIME ZONE 'UTC') + ${userOffsetMinutesSql("$1")} * INTERVAL '1 minute')::date::text AS today`, [userId]);
  const today = lt[0].today > dates[dates.length - 1] ? lt[0].today : dates[dates.length - 1];
  await applyScheduledFor(plan.plan_id, dates, today);
  const st = await loadState(userId, today, { plan });
  for (const d of dates) await serverGrade(st, d);
  await runFormulaPassInState(st, "after_run");
}

/** Nightly pass for one plan (cron decides who is due). */
export async function nightlyPass(userId: string, localToday: string): Promise<boolean> {
  const plan = await activePlan(userId);
  if (!plan) return false;
  const claimed = await db.query(`UPDATE run_plans SET last_nightly_date = $2::date WHERE plan_id = $1 AND (last_nightly_date IS NULL OR last_nightly_date < $2::date) RETURNING 1`, [plan.plan_id, localToday]);
  if (!claimed.length) return false;
  await runFormulaPass(userId, localToday, "nightly");
  return true;
}

// ─── Coach tools (phone's Apple model; server Anthropic loop) ────────────

export async function getCoachContext(userId: string, today: string, back = 14, ahead = 14) {
  back = Math.min(28, Math.max(0, back));
  ahead = Math.min(28, Math.max(1, ahead));
  const st = await loadState(userId, today, { back: Math.max(back, 35) });
  const actx = adaptContext(st);
  const hist = [...st.runs.filter((r) => r.local_date < today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), ...st.profileRun];
  for (const [d, day] of st.days) if (d >= today && day.kind !== "walk") hist.push({ local_date: d, distance_mi: day.distance_mi });
  const limits: Record<string, number> = {};
  for (const d of dateRange(today, addDays(today, ahead))) limits[d] = spikeLimit(d, hist);
  const sig = fatigueSignals(actx);
  const past = await serveDays(st, addDays(today, -back), addDays(today, -1));
  const aheadDays = await serveDays(st, today, addDays(today, ahead));
  const missed = past.filter((d) => d.is_key && d.status === "missed").map((d) => d.local_date);
  const last = st.runs.filter((r) => r.local_date < today).map((r) => r.local_date).sort().pop();
  const [checkins, decisions] = await Promise.all([
    listCheckins(userId, addDays(today, -back), today),
    db.query(`SELECT id AS proposal_id, kind, status, source, decided_at FROM run_plan_proposals WHERE plan_id = $1 AND status IN ('applied','declined','undone') ORDER BY decided_at DESC NULLS LAST LIMIT 10`, [st.plan.plan_id]),
  ]);
  const slim = (d: ServedDay) => ({ ...d, segments: d.segments.map(({ feel: _f, ...s }) => s) });
  const lowStreak = (() => {
    let n = 0;
    const byDate = new Map((checkins as any[]).map((c) => [c.local_date, (c.energy ?? 10) <= 3 || (c.soreness ?? 0) >= 7]));
    for (let d = today; byDate.get(d); d = addDays(d, -1)) n++;
    return n;
  })();
  const weekDone = dateRange(weekStart(today), addDays(today, -1)).filter((d) => past.find((x) => x.local_date === d)?.status === "done").length;
  const plan = servePlan(st, today);
  const effort = await effortSummary(userId, 10);
  // Contract v3 §4: who the runner is and what each recent run SHOWED, so the model can reason from
  // evidence (decoupling, zone-2 speed, RPE vs target), not just averages.
  const exp = (plan as any).experience ?? (st.plan.baseline as any)?.experience ?? st.profile?.experience ?? null;
  const hardCount = hardSessionsFor(st.plan.runs_per_week, st.gen.profile?.experience ?? null, st.settings.goals);
  const recentRuns = [...st.grades.values()]
    .filter((g) => g.local_date >= addDays(today, -back) && g.local_date < today)
    .sort((a, b) => a.local_date.localeCompare(b.local_date))
    .map((g) => {
      const rec = gradeRecord(g, st);
      return {
        date: g.local_date, kind: rec.kind, score: g.score, on_target: g.on_target,
        decoupling_pct: rec.decoupling_pct ?? null, z2_speed_settled_mps: rec.z2_speed_mps ?? null, avg_hr_settled: rec.avg_hr_settled ?? null,
        stride_delta: rec.stride_delta ?? null, hr_low_delta: rec.hr_low_delta ?? null, rep_fade_pct: rec.rep_fade_pct ?? null,
        rpe: rec.rpe ?? null, target_rpe: rec.target_rpe ?? null, distance_confidence: rec.distance_confidence,
      };
    });
  return {
    today,
    plan,
    experience: exp,
    experience_reason: (plan as any).experience_reason ?? null,
    zones: st.bctx.hr.zones,
    best_efforts: st.profile?.best_efforts ?? [],
    resting_hr: st.profile?.resting_hr ?? null,
    max_hr: st.profile?.max_hr ?? null,
    hard_cap_reason: `${hardCount} hard session${hardCount === 1 ? "" : "s"}/week from ${st.plan.runs_per_week} runs/week and experience "${st.gen.profile?.experience ?? "unknown"}"`,
    recent_runs: recentRuns,
    target_rpe: TARGET_RPE,
    fitness_profile: st.profile,
    paces: st.bctx.paces,
    hr: { easy_ceiling: st.bctx.hr.easy_ceiling, tempo: st.bctx.hr.tempo, zones: st.bctx.hr.zones },
    limits: { spike_limit_mi_by_date: limits, longest_run_30d_mi: Math.max(0, ...hist.filter((h) => h.local_date >= addDays(today, -30) && h.local_date < today).map((h) => h.distance_mi)), hard_sessions_per_week: athleteOf(st).hard_sessions_per_week },
    athlete: athleteOf(st),
    past: past.map(slim),
    ahead: aheadDays.map(slim),
    checkins,
    pending_proposals: st.pending.map((p) => serveProposal(p, nextRunDate(st))),
    recent_decisions: decisions,
    signals: { days_since_last_run: last ? Math.round((Date.parse(today) - Date.parse(last)) / 86_400_000) : null, missed_key_sessions: missed, fatigue_flag: sig.fatigue_flag, resting_hr_delta: sig.resting_hr_delta, hrv_below_baseline: sig.hrv_below_baseline, acwr: sig.acwr, hard_efforts_last_6d: sig.hard_efforts_last_6d, low_energy_streak: lowStreak, runs_done_this_week: weekDone, walk_day_earned: st.pending.some((p) => p.kind === "walk_day_earned"), overdoing_it: sig.hard_efforts_last_6d >= 4 || sig.fatigue_flag },
    coach_notes: st.plan.coach_notes,
    focus: focusOf(st.settings.goals),
    rules: COACH_RULES_TEXT,
    formula_proposals: st.pending.filter((p) => p.source === "formula").map((p) => serveProposal(p)),
    goals: plan.goals,
    effort,
  };
}

/**
 * Who the coach is planning for (contract v3 §4, audit #8): level and why,
 * zones, best efforts, resting / max HR, chronic load, and where the
 * hard-session count comes from, so a model can see (and argue with) it.
 */
function athleteOf(st: PlanState) {
  const p = st.gen.profile;
  const w = Math.max(0, Math.floor(dayDiff(weekStart(st.settings.start_date), weekStart(st.today)) / 7));
  const wk = planWeeks(st.settings, p, st.gen.paces, w + 1)[w];
  const level = p?.experience ?? null;
  const hard = wk?.hard ?? hardSessionsFor(st.plan.runs_per_week, level, st.settings.goals);
  const byRuns = st.plan.runs_per_week <= 3 ? 1 : st.plan.runs_per_week <= 5 ? 2 : level === "experienced" ? 3 : 2;
  return {
    experience: level,
    experience_reason: st.plan.baseline.experience_reason ?? null,
    chronic_weekly_mi: chronicLoad(st.profile),
    zones: st.gen.hr.zones,
    easy_floor: st.gen.hr.easy_floor ?? null,
    easy_ceiling: st.gen.hr.easy_ceiling,
    best_efforts: (st.profile?.best_efforts ?? []).map((e) => ({ distance: e.distance, seconds: e.seconds, date: e.date ?? null, all_out: e.all_out ?? null })),
    resting_hr: st.profile?.resting_hr ?? null,
    max_hr: st.profile?.max_hr ?? null,
    vdot: { endurance: st.plan.baseline.vdot, interval: st.plan.baseline.vdot_i ?? st.plan.baseline.vdot, rep: st.plan.baseline.vdot_r ?? st.plan.baseline.vdot },
    hard_sessions_per_week: hard,
    hard_cap_reason: `${hard}/week: the smallest of runs/week (${st.plan.runs_per_week} → ${byRuns}), level (${level ?? "unknown"}) and this week's volume (${wk ? wk.volume_mi : "?"} mi)${st.settings.hard_sessions != null ? `; plan lever ${st.settings.hard_sessions}` : ""}.`,
    levers: st.plan.baseline.levers ?? null,
  };
}

export async function coachBuildDay(userId: string, today: string, date: string, spec: DaySpec) {
  const st = await loadState(userId, today);
  const cur = st.days.get(date);
  if (!cur) throw new RunPlanError("date_outside_plan", 400);
  let day: Day;
  try {
    day = buildDay(spec, st.bctx, { phase: cur.phase, week_index: cur.week_index, flex: cur.flex });
  } catch (e) {
    if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
    throw e;
  }
  const v = date >= today ? validateChanges(adaptContext(st), [{ local_date: date, after: day }]) : { violations: [], deviations: [] };
  return { day, violations: v.violations, deviations: v.deviations };
}

export async function coachValidate(userId: string, today: string, changes: { local_date: string; after: DaySpec }[]) {
  if (!Array.isArray(changes) || !changes.length || changes.length > 31) throw new RunPlanError("invalid_day_spec", 400);
  const st = await loadState(userId, today);
  const built: ProposedChange[] = changes.map((c) => {
    const cur = st.days.get(c.local_date);
    if (!cur) throw new RunPlanError("date_outside_plan", 400, { local_date: c.local_date });
    if (c.local_date < today) throw new RunPlanError("past_date", 400);
    try {
      return { local_date: c.local_date, after: buildDay(c.after, st.bctx, { phase: cur.phase, week_index: cur.week_index, flex: cur.flex }) };
    } catch (e) {
      if (e instanceof EngineError) throw new RunPlanError(e.code, 400, e.extra);
      throw e;
    }
  });
  const v = validateChanges(adaptContext(st), built);
  return { ok: v.ok, violations: v.violations, deviations: v.deviations, checks: v.checks, days: built.map((b) => ({ local_date: b.local_date, ...b.after })) };
}

export async function coachOptions(userId: string, today: string, date: string, intent: OptionIntent, extra: { minutes?: number; to_date?: string }) {
  const st = await loadState(userId, today);
  if (!st.days.has(date)) throw new RunPlanError("date_outside_plan", 400);
  if (date < today) throw new RunPlanError("past_date", 400);
  const ctx = adaptContext(st);
  return {
    options: optionsFor(ctx, date, intent, extra).map((o) => {
      const v = validateChanges(ctx, o.changes);
      return { label: o.label, changes: o.changes.map((c) => ({ local_date: c.local_date, after: c.after.spec, day: c.after })), checks: v.checks, deviations: v.deviations };
    }),
  };
}

export async function coachEstimate(userId: string, distance: string, distanceMi: number | null) {
  const plan = await activePlan(userId);
  const { profile } = await getProfile(userId);
  const v = plan ? { vdot: plan.baseline.vdot / (plan.baseline.pace_factor ?? 1), source: "vdot" } : resolveVdot(profile);
  const d = distance === "custom" ? distanceMi : goalDistanceMi({ distance: distance as any });
  if (!d || d <= 0 || d > 50) throw new RunPlanError("invalid_goals", 400, { field: "distance" });
  return { distance_mi: Math.round(d * 100) / 100, estimate_s: estimateFor(v.vdot, d), method: v.source };
}

export async function putCoachNotes(userId: string, today: string, source: string, notes: unknown, summaries: unknown) {
  if (!["apple", "anthropic", "overseer", "user_claude"].includes(source)) throw new RunPlanError("invalid_source", 400);
  const plan = await requirePlan(userId);
  const list = (x: unknown) => (x == null ? [] : Array.isArray(x) && x.length <= 31 ? x : (() => { throw new RunPlanError("invalid_day_spec", 400); })());
  let updated = 0;
  for (const n of list(notes) as any[]) {
    if (!isIsoDate(n?.local_date) || typeof n?.note !== "string" || n.note.length > 600 || n.local_date < today) throw new RunPlanError("invalid_day_spec", 400, { field: "notes" });
    const r = await db.query(
      `UPDATE run_plan_days SET note = $3, note_source = $4, day = jsonb_set(day, '{note}', to_jsonb($3::text)), updated_at = now() WHERE plan_id = $1 AND local_date = $2::date RETURNING 1`,
      [plan.plan_id, n.local_date, n.note, source],
    );
    updated += r.length;
  }
  for (const s of list(summaries) as any[]) {
    if (!isIsoDate(s?.local_date) || typeof s?.summary !== "string" || s.summary.length > 600 || s.local_date > today) throw new RunPlanError("invalid_day_spec", 400, { field: "grade_summaries" });
    const r = await db.query(`UPDATE run_plan_grades SET summary = $3, summary_source = $4 WHERE plan_id = $1 AND local_date = $2::date RETURNING 1`, [plan.plan_id, s.local_date, s.summary, source]);
    updated += r.length;
  }
  return { ok: true as const, updated };
}

export async function getStatus(userId: string, plus: boolean) {
  const [plan, ai, profile] = await Promise.all([activePlan(userId), getAiStatus(userId, plus), getProfile(userId)]);
  const pending = plan ? await db.query<{ n: number }>(`SELECT COUNT(*)::int AS n FROM run_plan_proposals WHERE plan_id = $1 AND status = 'pending'`, [plan.plan_id]) : [];
  return { plus, has_plan: !!plan, plan_id: plan?.plan_id ?? null, ai, fitness_profile_at: profile.updated_at, pending_proposals: pending[0]?.n ?? 0 };
}

export type { AiStatus };

// ─── Overseer (admin connector) ───────────────────────────────────────────

async function isAdmin(userId: string): Promise<boolean> {
  const r = await db.query<{ role: string | null }>(`SELECT role FROM users WHERE user_id = $1`, [userId]);
  return r[0]?.role === "admin";
}

export interface OverseerChange {
  title?: string;
  reason?: string;
  changes: { local_date: string; day: DaySpec }[];
  deviation_reason?: string | null;
}

/** Overseer `propose_plan_change`: a pending proposal (source 'overseer') on ANY user's plan; the user decides. */
export async function proposeOverseerChange(adminId: string, targetUserId: string, change: OverseerChange, today: string): Promise<ServedProposal> {
  if (!(await isAdmin(adminId))) throw new RunPlanError("admin_required", 403);
  return createProposal(targetUserId, { source: "overseer", kind: "adjust", title: change.title ?? "Suggested change", reason: change.reason ?? "From the coach review.", changes: change.changes.map((c) => ({ local_date: c.local_date, spec: c.day })), deviation_reason: change.deviation_reason ?? null, created_by: adminId }, today);
}

/**
 * Overseer `set_plan`: applies DIRECTLY, no in-app approval — only for the
 * admin's OWN plan and only after the admin said yes in chat
 * (`confirmed_in_chat: true`, with the summary that was shown). HARD rules
 * still apply. Recorded as an applied 'overseer' proposal (undo works).
 */
export async function applyOverseerChange(
  userId: string,
  change: OverseerChange,
  opts: { confirmed_in_chat: boolean; summary: string; target_user_id?: string; today?: string },
): Promise<{ proposal: ServedProposal; days: ServedDay[] }> {
  if (opts?.confirmed_in_chat !== true) throw new RunPlanError("confirmation_required", 400);
  if (!opts.summary || typeof opts.summary !== "string" || !opts.summary.trim()) throw new RunPlanError("summary_required", 400);
  if (opts.target_user_id && opts.target_user_id !== userId) throw new RunPlanError("own_plan_only", 403);
  if (!(await isAdmin(userId))) throw new RunPlanError("admin_required", 403);
  const today = opts.today ?? new Date().toISOString().slice(0, 10);
  const st = await loadState(userId, today);
  const p = await createProposalInState(st, { source: "overseer", kind: "adjust", title: change.title ?? "Overseer change", reason: change.reason ?? opts.summary, changes: change.changes.map((c) => ({ local_date: c.local_date, spec: c.day })), deviation_reason: change.deviation_reason ?? null, created_by: userId });
  const out = await inTransaction(async (client) => {
    const row = await lockPlanAndProposal(client, userId, p!.id);
    const r = await applyChecked(client, row, today, "now");
    if (r.ok) await history(client, row.plan_id, userId, "overseer_set_plan", "overseer", row.id, opts.summary.slice(0, 500), row.changes.map((c) => c.local_date), { confirmed_in_chat: true, summary: opts.summary });
    return r;
  });
  if (!out.ok) throw out.error;
  return proposalResponse(userId, p!.id, today);
}

/** For the admin connector / Coach tab: plan detail of any user. */
export async function getPlanDetailForAdmin(userId: string, today = new Date().toISOString().slice(0, 10)) {
  const plan = await activePlan(userId);
  const { profile } = await getProfile(userId);
  if (!plan) {
    const e = await listEfforts(userId, addDays(today, -42), today);
    return { plan: null, days: [], proposals: [], fitness_profile: profile, checkins: [], grades: [], history: [], efforts: e.efforts, effort_calibration: e.calibration };
  }
  const st = await loadState(userId, today, { plan, back: 42 });
  const [days, proposals, checkins, hist, eff] = await Promise.all([
    serveDays(st, addDays(today, -42), addDays(today, DAYS_AHEAD)),
    listProposalRows(plan.plan_id, null, 200),
    listCheckins(userId, addDays(today, -42), today),
    db.query(`SELECT id::text AS id, at, event, source, proposal_id, summary, dates, detail FROM run_plan_history WHERE plan_id = $1 ORDER BY at DESC LIMIT 200`, [plan.plan_id]),
    listEfforts(userId, addDays(today, -42), today),
  ]);
  return { plan: servePlan(st, today), days, proposals: proposals.map((p) => serveProposal(p, nextRunDate(st))), fitness_profile: profile, checkins, grades: [...st.grades.values()], history: hist, efforts: eff.efforts, effort_calibration: eff.calibration };
}

// ─── Notifications (spec §6) ──────────────────────────────────────────────

export interface NotifyCandidate {
  proposal_id: string;
  user_id: string;
  first_date: string;
  title: string;
  reason: string;
  changes: StoredChange[];
  offset_minutes: number;
  typical_hour: number | null;
  plan_id: string;
}
/** Pending, un-notified proposals of active plans, with the user's offset and typical run hour. */
export async function notificationCandidates(): Promise<NotifyCandidate[]> {
  return db.query<NotifyCandidate>(
    `SELECT p.id AS proposal_id, p.user_id, p.first_date::text AS first_date, p.title, p.reason, p.changes, p.plan_id,
            ${userOffsetMinutesSql("p.user_id")} AS offset_minutes,
            COALESCE((fp.profile->>'typical_run_hour')::int, (
              SELECT percentile_disc(0.5) WITHIN GROUP (ORDER BY EXTRACT(HOUR FROM ((w.device_end_date AT TIME ZONE 'UTC') - w.total_duration * INTERVAL '1 second' + w.timezone_offset * INTERVAL '1 minute'))::int)
                FROM (SELECT * FROM workouts w0 WHERE w0.user_id = p.user_id AND w0.workout_type = 'running' AND ${countedWorkoutSql("w0")} ORDER BY w0.device_end_date DESC LIMIT 30) w
            )) AS typical_hour
       FROM run_plan_proposals p
       JOIN run_plans rp ON rp.plan_id = p.plan_id AND rp.status = 'active'
       LEFT JOIN run_fitness_profiles fp ON fp.user_id = p.user_id
      WHERE p.status = 'pending' AND p.notified_at IS NULL AND p.first_date >= CURRENT_DATE - 1
      LIMIT 2000`,
  );
}

/** Next planned, not-yet-done run on or after `today` for a plan (for "affects the next run"). */
export async function nextRunFor(userId: string, today: string): Promise<{ date: string; day: Day } | null> {
  const plan = await activePlan(userId);
  if (!plan) return null;
  const st = await loadState(userId, today, { plan, back: 1 });
  const d = nextRunDate(st);
  return d ? { date: d, day: st.days.get(d)! } : null;
}

export async function claimProposalNotification(id: string): Promise<boolean> {
  const r = await db.query(`UPDATE run_plan_proposals SET notified_at = now() WHERE id = $1 AND notified_at IS NULL AND status = 'pending' RETURNING 1`, [id]);
  return r.length > 0;
}

// ─── Flexible plans (Dec 2 2026, /p/mad-run-plans-flex-contract) ──────────

function requireFlexible(st: PlanState): Schedule {
  const sch = st.settings.schedule ?? normalizeSchedule(null);
  if (sch.mode !== "flexible") throw new RunPlanError("not_flexible", 409);
  return sch;
}
function flexDate(raw: unknown, today: string): string {
  const date = raw == null || raw === "" ? today : raw;
  // Plan ahead (§9): any day from today through today + 6.
  if (!isIsoDate(date) || date < today || date > addDays(today, 6)) throw new RunPlanError("invalid_today", 400, { field: "date", reason: "today through today + 6" });
  return date;
}
/** The check-in for `date` (latest), plus the fatigue signals. */
async function readinessFor(st: PlanState, date: string): Promise<FlexReadiness> {
  const rows = await db.query<{ energy: number | null; soreness: number | null; time_available_min: number | null }>(
    `SELECT energy, soreness, time_available_min FROM run_plan_checkins WHERE user_id = $1 AND local_date = $2::date ORDER BY created_at DESC LIMIT 1`,
    [st.plan.user_id, date],
  );
  const c = rows[0];
  const sig = fatigueSignals(adaptContext(st));
  return { energy: c?.energy ?? null, soreness: c?.soreness ?? null, time_available_min: c?.time_available_min ?? null, fatigue: sig.fatigue_flag, from_checkin: Boolean(c) };
}
function flexOptionsIn(st: PlanState, sch: Schedule, date: string, readiness: FlexReadiness, original: Day | null = null): { options: FlexOption[]; rest_bank: RestBank } {
  const f = scheduleFields(st, st.today);
  const bank = f.rest_bank ?? restBank(st.settings.runs_per_week, st.plan.start_date, st.today, st.runMiles ?? new Map());
  return { rest_bank: bank, options: flexOptions({ date, vctx: adaptContext(st), bctx: st.bctx, schedule: sch, runs: st.runs, readiness, bank, zone2: f.zone2, original }) };
}
/** The day the plan had for `date` before the first still-applied flex pick that changed it (its `before`); null = none. */
async function originalFlexDay(st: PlanState, date: string): Promise<Day | null> {
  const rows = await db.query<{ changes: { local_date: string; before?: Day | null }[] }>(
    `SELECT changes FROM run_plan_proposals
      WHERE plan_id = $1 AND kind = 'flex_pick' AND status = 'applied'
        AND changes @> jsonb_build_array(jsonb_build_object('local_date', $2::text))
      ORDER BY created_at ASC LIMIT 1`,
    [st.plan.plan_id, date],
  );
  return rows[0]?.changes?.find((c) => c.local_date === date)?.before ?? null;
}

/** GET /run-plans/flex/options: the options for a day (today … today + 6) on a flexible plan; 409 `not_flexible` on a fixed one. */
export async function getFlexOptions(userId: string, today: string, rawDate: unknown) {
  const date = flexDate(rawDate, today);
  const st = await loadState(userId, today);
  const sch = requireFlexible(st);
  const readiness = await readinessFor(st, date);
  const { options, rest_bank } = flexOptionsIn(st, sch, date, readiness, await originalFlexDay(st, date));
  return { date, readiness, rest_bank, options };
}

/** Recompute the options, find `optionId` (409 `option_gone`), and store it as a `flex_pick` proposal. */
async function flexProposalIn(st: PlanState, date: string, optionId: unknown, source: ProposalSource, reason?: string | null): Promise<ServedProposal> {
  const sch = requireFlexible(st);
  if (typeof optionId !== "string" || !optionId) throw new RunPlanError("option_gone", 409);
  const { options } = flexOptionsIn(st, sch, date, await readinessFor(st, date), await originalFlexDay(st, date));
  const o = options.find((x) => x.id === optionId);
  if (!o) throw new RunPlanError("option_gone", 409, { option_ids: options.map((x) => x.id) });
  const p = await createProposalInState(st, {
    source,
    kind: "flex_pick",
    title: o.label,
    reason: (reason && reason.trim()) || o.reason || o.label,
    changes: [{ local_date: date, after: o.day }, ...o.changes.map((c) => ({ local_date: c.local_date, after: c.after }))],
    deviation_reason: "Picked from today's options on a flexible plan (the week's sessions rearranged by code).",
    dedupe_key: null,
    extra_checks: { flex: { option_id: o.id, kind: o.kind, date, dropped: o.dropped, warnings: o.warnings } },
  });
  return p!;
}

/** POST /run-plans/flex/pick: the user's tap IS the decision: a `flex_pick` proposal (source user), applied at once. Undo as usual. */
export async function flexPick(userId: string, today: string, rawDate: unknown, optionId: unknown) {
  const date = flexDate(rawDate, today);
  const st = await loadState(userId, today);
  const p = await flexProposalIn(st, date, optionId, "user");
  return applyProposal(userId, p.id, today);
}

/** POST /run-plans/flex/propose: the coach's suggestion, left PENDING for the user (source apple | anthropic). */
export async function flexPropose(userId: string, today: string, rawDate: unknown, optionId: unknown, source: "apple" | "anthropic", reason?: string | null) {
  const date = flexDate(rawDate, today);
  const st = await loadState(userId, today);
  return { proposal: await flexProposalIn(st, date, optionId, source, reason) };
}

/** Patterns / day notes are written ONLY here, after the user tapped Save (the coach can only suggest one). */
async function writeSchedule(userId: string, today: string, summary: string, fn: (sch: Schedule) => Schedule): Promise<Schedule> {
  return inTransaction(async (client) => {
    const plan = await activePlan(userId, client);
    if (!plan) throw new RunPlanError("no_plan", 404);
    await lockPlan(client, plan.plan_id);
    const cur = (await client.query<{ schedule: unknown }>(`SELECT schedule FROM run_plans WHERE plan_id = $1`, [plan.plan_id])).rows[0]?.schedule;
    const prev = normalizeSchedule(cur);
    const pruned = { ...prev, day_notes: prev.day_notes.filter((n) => n.local_date >= addDays(today, -7)) };
    const next = fn(pruned);
    await client.query(`UPDATE run_plans SET schedule = $2::jsonb, updated_at = now() WHERE plan_id = $1`, [plan.plan_id, JSON.stringify(next)]);
    await history(client, plan.plan_id, userId, "schedule_changed", "user", null, summary, []);
    return next;
  });
}
function cleanNote(raw: unknown, code: string): string | null {
  if (raw == null || raw === "") return null;
  if (typeof raw !== "string" || raw.length > MAX_NOTE_CHARS) throw new RunPlanError(code, 400, { field: "note", max: MAX_NOTE_CHARS });
  return raw.trim() || null;
}
const WEEKDAY_LONG = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];

export async function addPattern(userId: string, today: string, body: any) {
  const weekday = body?.weekday;
  if (!Number.isInteger(weekday) || weekday < 0 || weekday > 6) throw new RunPlanError("invalid_pattern", 400, { field: "weekday" });
  const kind = body?.kind as PatternKind;
  if (!PATTERN_KINDS.includes(kind)) throw new RunPlanError("invalid_pattern", 400, { field: "kind" });
  const note = cleanNote(body?.note, "invalid_pattern");
  const source = body?.source == null ? "user" : body.source;
  if (source !== "user" && source !== "coach") throw new RunPlanError("invalid_pattern", 400, { field: "source" });
  const sch = await writeSchedule(userId, today, `Pattern saved: ${WEEKDAY_LONG[weekday]} ${kind}`, (s) => {
    if (s.patterns.some((p) => p.weekday === weekday && p.kind === kind)) throw new RunPlanError("pattern_exists", 409);
    if (s.patterns.length >= MAX_PATTERNS) throw new RunPlanError("too_many_patterns", 400, { max: MAX_PATTERNS });
    const p: SchedulePattern = { id: `p_${randomBytes(4).toString("hex")}`, weekday, kind, note, source, created_at: new Date().toISOString() };
    return { ...s, patterns: [...s.patterns, p] };
  });
  return { patterns: sch.patterns };
}
export async function deletePattern(userId: string, today: string, id: string) {
  const sch = await writeSchedule(userId, today, "Pattern removed", (s) => {
    if (!s.patterns.some((p) => p.id === id)) throw new RunPlanError("pattern_not_found", 404);
    return { ...s, patterns: s.patterns.filter((p) => p.id !== id) };
  });
  return { patterns: sch.patterns };
}
export async function addDayNote(userId: string, today: string, body: any) {
  const d = body?.local_date;
  if (!isIsoDate(d) || d < today || d > addDays(today, 60)) throw new RunPlanError("invalid_day_note", 400, { field: "local_date" });
  const kind = body?.kind as PatternKind;
  if (!PATTERN_KINDS.includes(kind)) throw new RunPlanError("invalid_day_note", 400, { field: "kind" });
  const note = cleanNote(body?.note, "invalid_day_note");
  const sch = await writeSchedule(userId, today, `Day note saved: ${d} ${kind}`, (s) => {
    const rest = s.day_notes.filter((n) => n.local_date !== d);
    if (rest.length >= MAX_DAY_NOTES) throw new RunPlanError("too_many_day_notes", 400, { max: MAX_DAY_NOTES });
    return { ...s, day_notes: [...rest, { local_date: d, kind, note }].sort((a, b) => a.local_date.localeCompare(b.local_date)) };
  });
  return { day_notes: sch.day_notes.filter((n) => n.local_date >= today) };
}
export async function deleteDayNote(userId: string, today: string, date: string) {
  const sch = await writeSchedule(userId, today, `Day note removed: ${date}`, (s) => {
    if (!s.day_notes.some((n) => n.local_date === date)) throw new RunPlanError("day_note_not_found", 404);
    return { ...s, day_notes: s.day_notes.filter((n) => n.local_date !== date) };
  });
  return { day_notes: sch.day_notes.filter((n) => n.local_date >= today) };
}
