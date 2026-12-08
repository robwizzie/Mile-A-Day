/**
 * Run Plans v2 engine — PURE. No DB, no clock, no Express.
 *
 * "The coach model decides. Code measures and checks." Every number in a
 * plan comes from here: paces (Daniels VDOT), HR bands, weekly volume and
 * phases, the week layout, each day's segments, the HARD-rule validator every
 * proposal from every source must pass, the formula's own adaptations
 * (missed runs, time off, pace updates, walk-day suggestions, check-in
 * tweaks), the post-run grade and the notification time. The research rules
 * these implement are numbered as in /p/mad-run-plans-research ("rule N").
 *
 * Dates are the phone's LOCAL dates ('YYYY-MM-DD'). Weeks run Mon–Sun.
 * Distances miles, paces seconds per mile, HR bpm.
 */

// ─── Dates ────────────────────────────────────────────────────────────────

const DAY_MS = 86_400_000;
const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

export function isIsoDate(s: unknown): s is string {
  if (typeof s !== "string" || !ISO_DATE.test(s)) return false;
  const d = new Date(`${s}T00:00:00Z`);
  return !Number.isNaN(d.getTime()) && d.toISOString().slice(0, 10) === s;
}
const toMs = (s: string) => Date.parse(`${s}T00:00:00Z`);
export function addDays(s: string, n: number): string {
  return new Date(toMs(s) + n * DAY_MS).toISOString().slice(0, 10);
}
/** b − a in days. */
export function dayDiff(a: string, b: string): number {
  return Math.round((toMs(b) - toMs(a)) / DAY_MS);
}
/** 0 = Monday … 6 = Sunday. */
export function weekdayIndex(s: string): number {
  return (new Date(toMs(s)).getUTCDay() + 6) % 7;
}
export function weekStart(s: string): string {
  return addDays(s, -weekdayIndex(s));
}
const WEEKDAY_NAMES = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
export const weekdayName = (s: string) => WEEKDAY_NAMES[weekdayIndex(s)];
export function dateRange(from: string, to: string): string[] {
  const out: string[] = [];
  for (let d = from; d <= to; d = addDays(d, 1)) out.push(d);
  return out;
}

// ─── Small helpers ──────────────────────────────────────────────────────

export const round2 = (n: number) => Math.round(n * 100) / 100;
const round1 = (n: number) => Math.round(n * 10) / 10;
const round05 = (n: number) => Math.round(n * 2) / 2;
const round025 = (n: number) => Math.round(n * 4) / 4;
const clamp = (n: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, n));
const fmtMi = (n: number) => `${round2(n)}`;
export function formatPace(s: number): string {
  const t = Math.round(s);
  const m = Math.floor(t / 60);
  const ss = t % 60;
  return `${m}:${ss < 10 ? "0" : ""}${ss}`;
}
export function formatDuration(seconds: number): string {
  const t = Math.round(seconds);
  const h = Math.floor(t / 3600);
  const m = Math.floor((t % 3600) / 60);
  const s = t % 60;
  const ss = s < 10 ? `0${s}` : `${s}`;
  return h > 0 ? `${h}:${m < 10 ? `0${m}` : m}:${ss}` : `${m}:${ss}`;
}
const median = (xs: number[]) => {
  if (!xs.length) return null;
  const s = [...xs].sort((a, b) => a - b);
  const m = Math.floor(s.length / 2);
  // Even length: the mean of the two middle values (was the upper one).
  return s.length % 2 ? s[m] : (s[m - 1] + s[m]) / 2;
};

export class EngineError extends Error {
  constructor(
    public code: string,
    public extra: Record<string, unknown> = {},
  ) {
    super(code);
  }
}

// ─── Enums ────────────────────────────────────────────────────────────────

export const GOAL_TYPES = ["distance_time", "just_improve", "burn_calories"] as const;
export type GoalType = (typeof GOAL_TYPES)[number];
export const GOAL_DISTANCES = ["mile", "5k", "10k", "half", "marathon", "custom"] as const;
export type GoalDistance = (typeof GOAL_DISTANCES)[number];
export const DISTANCE_MI: Record<Exclude<GoalDistance, "custom">, number> = {
  mile: 1,
  "5k": 3.10686,
  "10k": 6.21371,
  half: 13.1094,
  marathon: 26.2188,
};
const DISTANCE_LABEL: Record<GoalDistance, string> = {
  mile: "mile",
  "5k": "5K",
  "10k": "10K",
  half: "half marathon",
  marathon: "marathon",
  custom: "race",
};

export const GOAL_ROLES = ["primary", "secondary"] as const;
export type GoalRole = (typeof GOAL_ROLES)[number];
export interface Goal {
  type: GoalType;
  distance?: GoalDistance;
  distance_mi?: number;
  target_s?: number | null;
  weekly_minutes?: number;
  /** primary drives volume / long run / phases; secondary gets ≤ 1 speed session a week. null = legacy extra (ignored). */
  role?: GoalRole | null;
  /** This goal's date; null = as soon as possible. The primary's is the plan's `target_date`. */
  target_date?: string | null;
}

export const DAY_KINDS = ["easy", "long", "tempo", "intervals", "race", "calibration", "walk"] as const;
export type DayKind = (typeof DAY_KINDS)[number];
export const HARD_KINDS: ReadonlySet<string> = new Set(["tempo", "intervals", "race", "calibration"]);
export const isHard = (k: string) => HARD_KINDS.has(k);
export const isKey = (k: string) => isHard(k) || k === "long";
export const isRun = (k: string) => k !== "walk";

export const WALK_MODES = ["built_in", "fixed", "flexible"] as const;
export type WalkMode = (typeof WALK_MODES)[number];
export type Difficulty = 1 | 2 | 3 | 4;
export const DIFFICULTY_LABEL: Record<Difficulty, string> = {
  1: "Easy does it",
  2: "Steady",
  3: "Push",
  4: "All in",
};
export const PROPOSAL_SOURCES = ["formula", "apple", "anthropic", "overseer", "user_claude", "user"] as const;
export type ProposalSource = (typeof PROPOSAL_SOURCES)[number];
export const PROPOSAL_KINDS = [
  "adjust",
  "missed_run",
  "return_from_break",
  "pace_update",
  "checkin",
  "walk_day_earned",
  "walk_day_needed",
  "post_run",
  "weekly_review",
  "plan_build",
  "goal_promotion",
  "effort_fatigue",
  "effort_progression",
  // Flexible plans (Dec 2 2026): today's pick from `flexOptions` (the tap is the decision).
  "flex_pick",
] as const;
export type ProposalKind = (typeof PROPOSAL_KINDS)[number];
export type Phase = "base" | "build" | "peak" | "taper" | "race" | "rolling" | "cutback" | "return";
/** Shoes are assigned per RUN type only; walk days never get a shoe (spec §2.6). */
export const SHOE_RUN_TYPES = ["easy", "long", "tempo", "intervals", "race"] as const;
export type ShoeRunType = (typeof SHOE_RUN_TYPES)[number];
export const shoeRunTypeFor = (k: DayKind): ShoeRunType | null =>
  k === "walk" ? null : k === "calibration" ? "race" : (k as ShoeRunType);

// ─── Fitness profile (from the phone) ─────────────────────────────────────

export interface Zone {
  zone: number;
  low: number;
  high: number;
}
export interface BestEffort {
  distance: GoalDistance;
  seconds: number;
  date?: string | null;
  indoor?: boolean | null;
  distance_mi?: number;
  /** A near-maximal test (RPE ≥ 9). Short ones set speed paces (`speedVdots`). */
  all_out?: boolean | null;
}
/** Training level (spec §2.3, audit #2): server-derived by `experienceFor`. */
export const EXPERIENCES = ["new", "novice", "intermediate", "experienced"] as const;
export type Experience = (typeof EXPERIENCES)[number];
export interface FitnessProfile {
  /**
   * Server-attached (getProfile, never from the phone): the fastest pace
   * actually held on a recent tempo/threshold block with heart rate at or
   * near the zone-4 floor (last 42 days), and the day it's judged from.
   * Current fitness beats a best-ever effort (Nov 29 2026, audit follow-up).
   */
  threshold_evidence_pace_s?: number | null;
  as_of?: string | null;
  computed_at?: string | null;
  runs_analyzed?: number | null;
  weekly_miles_4w?: number | null;
  weekly_miles_by_week?: number[] | null;
  longest_run_30d_mi?: number | null;
  longest_run_mi?: number | null;
  treadmill_fraction?: number | null;
  has_hr?: boolean | null;
  max_hr?: number | null;
  max_hr_source?: string | null;
  resting_hr?: number | null;
  resting_hr_7d?: (number | null)[] | null;
  hrv_7d_ms?: (number | null)[] | null;
  hrv_baseline_ms?: number | null;
  lthr?: number | null;
  zones?: Zone[] | null;
  zone_method?: string | null;
  vdot?: number | null;
  critical_speed_mps?: number | null;
  zone2_pace_s?: number | null;
  zone2_hr?: number | null;
  easy_pace_s?: number | null;
  best_efforts?: BestEffort[] | null;
  race_estimates?: Record<string, number> | null;
  steady_segments?: Record<string, unknown> | null;
  run_walk?: Record<string, unknown> | null;
  typical_run_hour?: number | null;
  age?: number | null;
  experience?: Experience | null;
  /** All running workouts ever (phone's all-history totals pass). */
  lifetime_miles?: number | null;
  lifetime_runs?: number | null;
  /** Sum over the analysed window (what `total_miles` really was). */
  runs_window_miles?: number | null;
  /** max(4-week mean, 4-week median, mean of the best 3 of the last 6 weeks). */
  chronic_weekly_mi?: number | null;
  /** Last 6 full weeks, oldest first. */
  weekly_miles_6w?: number[] | null;
  first_run_date?: string | null;
  calibration_needed?: boolean | null;
  calibration_kind?: "mile_tt_talk_test" | "3k" | "5k" | "lthr_30min" | null;
  [k: string]: unknown;
}

const num = (v: unknown, lo: number, hi: number): number | null => {
  if (v === null || v === undefined) return null;
  const n = Number(v);
  if (!Number.isFinite(n) || n < lo || n > hi) throw new EngineError("invalid_profile", { value: v, range: [lo, hi] });
  return n;
};
const numArr = (v: unknown, lo: number, hi: number, max = 14): (number | null)[] | null => {
  if (v === null || v === undefined) return null;
  if (!Array.isArray(v) || v.length > max) throw new EngineError("invalid_profile");
  return v.map((x) => (x === null ? null : num(x, lo, hi)));
};

/** Validate the uploaded profile: known fields range-checked, unknown fields kept. */
export function normalizeProfile(raw: unknown): FitnessProfile {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new EngineError("invalid_profile");
  const r = raw as Record<string, unknown>;
  const zones =
    r.zones == null
      ? null
      : Array.isArray(r.zones) && r.zones.length <= 7
        ? r.zones.map((z: any) => ({ zone: num(z?.zone, 1, 7)!, low: num(z?.low, 40, 230)!, high: num(z?.high, 40, 230)! }))
        : (() => {
            throw new EngineError("invalid_profile", { field: "zones" });
          })();
  const exp = r.experience;
  if (exp != null && !EXPERIENCES.includes(exp as Experience)) throw new EngineError("invalid_profile", { field: "experience" });
  const ck = r.calibration_kind;
  if (ck != null && !["mile_tt_talk_test", "3k", "5k", "lthr_30min"].includes(ck as string)) throw new EngineError("invalid_profile", { field: "calibration_kind" });
  const efforts = r.best_efforts == null
    ? null
    : Array.isArray(r.best_efforts) && r.best_efforts.length <= 20
      ? r.best_efforts.map((e: any) => {
          if (!GOAL_DISTANCES.includes(e?.distance)) throw new EngineError("invalid_profile", { field: "best_efforts" });
          return { ...e, seconds: num(e.seconds, 120, 36000)! } as BestEffort;
        })
      : (() => {
          throw new EngineError("invalid_profile", { field: "best_efforts" });
        })();
  return {
    ...r,
    weekly_miles_4w: num(r.weekly_miles_4w, 0, 250),
    weekly_miles_by_week: numArr(r.weekly_miles_by_week, 0, 250, 12) as number[] | null,
    longest_run_30d_mi: num(r.longest_run_30d_mi, 0, 120),
    longest_run_mi: num(r.longest_run_mi, 0, 200),
    treadmill_fraction: num(r.treadmill_fraction, 0, 1),
    has_hr: r.has_hr == null ? null : Boolean(r.has_hr),
    max_hr: num(r.max_hr, 120, 230),
    resting_hr: num(r.resting_hr, 30, 110),
    resting_hr_7d: numArr(r.resting_hr_7d, 30, 120),
    hrv_7d_ms: numArr(r.hrv_7d_ms, 5, 300),
    hrv_baseline_ms: num(r.hrv_baseline_ms, 5, 300),
    lthr: num(r.lthr, 100, 220),
    zones,
    vdot: num(r.vdot, 15, 90),
    critical_speed_mps: num(r.critical_speed_mps, 1.5, 7),
    zone2_pace_s: num(r.zone2_pace_s, 240, 1500),
    zone2_hr: num(r.zone2_hr, 60, 220),
    easy_pace_s: num(r.easy_pace_s, 240, 1500),
    best_efforts: efforts,
    typical_run_hour: num(r.typical_run_hour, 0, 23),
    age: num(r.age, 10, 100),
    experience: (exp as FitnessProfile["experience"]) ?? null,
    calibration_needed: r.calibration_needed == null ? null : Boolean(r.calibration_needed),
    calibration_kind: (ck as FitnessProfile["calibration_kind"]) ?? null,
    // Additive fields (Nov 29 2026, contract v3): a bad value is dropped, never a 400.
    lifetime_miles: soft(r.lifetime_miles, 0, 200_000),
    lifetime_runs: soft(r.lifetime_runs, 0, 100_000),
    runs_window_miles: soft(r.runs_window_miles, 0, 100_000),
    chronic_weekly_mi: soft(r.chronic_weekly_mi, 0, 250),
    weekly_miles_6w: Array.isArray(r.weekly_miles_6w) && r.weekly_miles_6w.length <= 12 && r.weekly_miles_6w.every((x) => soft(x, 0, 250) != null) ? (r.weekly_miles_6w as number[]).map(Number) : null,
    first_run_date: typeof r.first_run_date === "string" && isIsoDate(r.first_run_date.slice(0, 10)) ? r.first_run_date.slice(0, 10) : null,
  };
}
const soft = (v: unknown, lo: number, hi: number): number | null => {
  if (v === null || v === undefined) return null;
  const n = Number(v);
  return Number.isFinite(n) && n >= lo && n <= hi ? n : null;
};

// ─── Paces (Daniels VDOT) ─────────────────────────────────────────────────

const M_PER_MI = 1609.344;
/** VO2 cost (ml/kg/min) at v m/min. */
const vo2At = (v: number) => -4.6 + 0.182258 * v + 0.000104 * v * v;
/** Fraction of VO2max sustainable for t minutes. */
const pctMaxFor = (tMin: number) => 0.8 + 0.1894393 * Math.exp(-0.012778 * tMin) + 0.2989558 * Math.exp(-0.1932605 * tMin);
export function vdotFromRace(distanceMi: number, seconds: number): number {
  const tMin = seconds / 60;
  const v = (distanceMi * M_PER_MI) / tMin;
  return vo2At(v) / pctMaxFor(tMin);
}
function velocityForVo2(vo2: number): number {
  const a = 0.000104, b = 0.182258, c = -(4.6 + vo2);
  return (-b + Math.sqrt(b * b - 4 * a * c)) / (2 * a);
}
/** Pace (s/mi) at a fraction of VDOT. */
export function paceAt(vdot: number, fraction: number): number {
  return (M_PER_MI / velocityForVo2(vdot * fraction)) * 60;
}
/** Race time (s) for a distance at a VDOT (bisection on Daniels' formula). */
export function raceTimeFor(vdot: number, distanceMi: number): number {
  let lo = distanceMi * 150, hi = distanceMi * 1500;
  for (let i = 0; i < 60; i++) {
    const mid = (lo + hi) / 2;
    if (vdotFromRace(distanceMi, mid) > vdot) lo = mid;
    else hi = mid;
  }
  return Math.round((lo + hi) / 2);
}
/** Riegel (research: 1.06; 1.07+ for recreational marathoners). */
export function riegel(t1: number, d1: number, d2: number, exp = 1.06): number {
  return t1 * Math.pow(d2 / d1, exp);
}

export const DEFAULT_VDOT = 30;
/** Fractions of VDOT (in the VO2–velocity curve) that reproduce Daniels' tables (VDOT 40: E 9:12–10:30, M 8:24, T 7:52, I 7:14, R 6:48). */
export const EASY_FRACTION: [number, number] = [0.76, 0.65];
export interface Paces {
  vdot: number;
  source: "vdot" | "best_effort" | "critical_speed" | "easy_pace" | "default";
  /** [fast, slow] */
  easy_s: [number, number];
  long_s: [number, number];
  marathon_s: number;
  threshold_s: number;
  interval_s: number;
  rep_s: number;
}

export function goalDistanceMi(g: Pick<Goal, "distance" | "distance_mi">): number | null {
  if (!g.distance) return null;
  if (g.distance === "custom") return g.distance_mi ?? null;
  return DISTANCE_MI[g.distance];
}

const effortMi = (e: BestEffort): number | null => (e.distance === "custom" ? e.distance_mi ?? null : DISTANCE_MI[e.distance]);
const effortVdot = (e: BestEffort): number | null => {
  const d = effortMi(e);
  if (!d) return null;
  const v = vdotFromRace(d, e.seconds);
  return v > 15 && v < 90 ? v : null;
};
/** Efforts this short (a mile, a 2-mile) say more about speed than endurance. */
const SPEED_EFFORT_MAX_MI = 2.5;

/**
 * The ENDURANCE VDOT the plan is built on (audit #25): the best effort of 5K
 * or longer → the phone's VDOT → critical speed → easy pace → default. A
 * short all-out effort (a mile) never sets it: one fast mile from a runner
 * whose 5K is 29 minutes would make every easy run, long run and the half
 * estimate too fast (Daniels: use the race closest to the event; Vickers &
 * Vertosick 2016). Short efforts set the speed paces instead (`speedVdots`).
 */
export function resolveVdot(p: FitnessProfile | null): { vdot: number; source: Paces["source"] } {
  const r = resolveVdotRaw(p);
  const cap = thresholdCapVdot(p);
  return cap != null && cap < r.vdot ? { vdot: round1(cap), source: r.source } : r;
}

/**
 * How much an effort still says about fitness today: full value for 6 weeks,
 * then 0.15 VDOT a week (about 1% of race pace a month, Daniels' detraining
 * guidance; Mujika & Padilla 2000), at most 5 points. David's Aug 30 26:00 5K
 * counted at full value three months later (Nov 29 2026).
 */
function decayedVdot(e: BestEffort, asOf: string | null | undefined): number | null {
  const v = effortVdot(e);
  if (v == null || !asOf || !e.date) return v;
  const weeks = dayDiff(e.date, asOf) / 7;
  return v - Math.min(5, Math.max(0, weeks - 6) * 0.15);
}

/**
 * The VDOT whose threshold pace is 5% faster than the pace the runner
 * actually held at the zone-4 floor lately: the plan's tempo may ask a little
 * more than that, never a lot more (a best-ever 5K gave him 8:27/mi tempos
 * when 9:30 already put his heart rate at 166). Null without evidence.
 */
export function thresholdCapVdot(p: FitnessProfile | null): number | null {
  const obs = p?.threshold_evidence_pace_s;
  if (!obs || obs < 240 || obs > 1500) return null;
  const target = obs * 0.95;
  let lo = 15, hi = 85;
  for (let i = 0; i < 50; i++) {
    const m = (lo + hi) / 2;
    if (paceAt(m, 0.926) > target) lo = m;
    else hi = m;
  }
  return (lo + hi) / 2;
}

/**
 * The VDOT to estimate a race of `distanceMi` from: the effort closest to that
 * distance (a 10K says more about a half than a 5K does: Riegel; Vickers &
 * Vertosick 2016), never above the plan's VDOT. Falls back to `vdot`.
 */
/**
 * Riegel's exponent when an effort is stretched to a race more than twice
 * its length: 1.10, not the tables' ~1.06, which is too optimistic for
 * recreational runners (research: Race prediction). A 26:00 5K would
 * otherwise "predict" a 1:58 half for someone whose longest run is 6 miles.
 */
const LONG_EXTRAPOLATION_EXP = 1.1;

/**
 * The VDOT a race estimate for `distanceMi` uses, and the effort it came
 * from: the HARD effort nearest that distance (aged by `decayedVdot`),
 * stretched by `LONG_EXTRAPOLATION_EXP` when the race is over twice as long,
 * never above the plan's `vdot`. An effort the phone judged not all-out
 * (`all_out === false`) is a training run, not a race, and never counts
 * (Dec 2 2026: David's half came from the fastest 10K inside an 8-mile run
 * of alternating 8:41 and 11:24 miles).
 */
export function estimateSourceFor(p: FitnessProfile | null, distanceMi: number, vdot: number): { vdot: number; effort: BestEffort | null } {
  const efforts = (p?.best_efforts ?? []).filter((e) => (effortMi(e) ?? 0) > SPEED_EFFORT_MAX_MI && e.all_out !== false);
  let best: { v: number; gap: number; e: BestEffort; d: number } | null = null;
  for (const e of efforts) {
    const v = decayedVdot(e, p?.as_of);
    const d = effortMi(e);
    if (v == null || !d) continue;
    const gap = Math.abs(Math.log(d / distanceMi));
    if (!best || gap < best.gap) best = { v, gap, e, d };
  }
  if (!best) return { vdot, effort: null };
  let v = best.v;
  if (distanceMi > best.d * 2) {
    const t = raceTimeFor(best.v, best.d) * Math.pow(distanceMi / best.d, LONG_EXTRAPOLATION_EXP);
    v = vdotFromRace(distanceMi, t);
  }
  return { vdot: Math.min(vdot, v), effort: best.e };
}
/** The best aged VDOT among hard efforts from 2.5 mi up to half of `distanceMi`, capped at `vdot`; null if none. */
export function shorterEffortVdot(p: FitnessProfile | null, distanceMi: number, vdot: number): { vdot: number; effort: BestEffort } | null {
  let best: { vdot: number; effort: BestEffort } | null = null;
  for (const e of p?.best_efforts ?? []) {
    if (e.all_out === false || (effortMi(e) ?? 0) <= SPEED_EFFORT_MAX_MI || (effortMi(e) ?? Infinity) > distanceMi / 2) continue;
    const v = decayedVdot(e, p?.as_of);
    if (v != null && (!best || v > best.vdot)) best = { vdot: v, effort: e };
  }
  return best ? { vdot: Math.min(vdot, best.vdot), effort: best.effort } : null;
}
export function estimateVdotFor(p: FitnessProfile | null, distanceMi: number, vdot: number): number {
  return estimateSourceFor(p, distanceMi, vdot).vdot;
}

function resolveVdotRaw(p: FitnessProfile | null): { vdot: number; source: Paces["source"] } {
  const efforts = p?.best_efforts ?? [];
  const long = efforts.filter((e) => (effortMi(e) ?? 0) > SPEED_EFFORT_MAX_MI && e.all_out !== false).map((e) => decayedVdot(e, p?.as_of)).filter((x): x is number => x != null);
  if (long.length) return { vdot: round1(Math.max(...long)), source: "best_effort" };
  const short = efforts.filter((e) => (effortMi(e) ?? 99) <= SPEED_EFFORT_MAX_MI).map(effortVdot).filter((x): x is number => x != null);
  // Only short efforts: the phone's VDOT, but never above what a short effort
  // implies for 5K+ (about 3 points lower, Daniels' tables for a speed-type runner).
  if (p?.vdot) return { vdot: short.length ? Math.min(p.vdot, Math.max(...short) - 3) : p.vdot, source: "vdot" };
  if (short.length) return { vdot: Math.max(...short) - 3, source: "best_effort" };
  if (p?.critical_speed_mps) {
    // Critical speed ≈ the pace held for ~30–40 min: score it as a 10K.
    const d = 6.21371;
    return { vdot: vdotFromRace(d, (d * M_PER_MI) / p.critical_speed_mps), source: "critical_speed" };
  }
  const easy = p?.zone2_pace_s ?? p?.easy_pace_s;
  if (easy) {
    const mid = (EASY_FRACTION[0] + EASY_FRACTION[1]) / 2;
    let lo = 15, hi = 85;
    for (let i = 0; i < 50; i++) {
      const m = (lo + hi) / 2;
      if (paceAt(m, mid) > easy) lo = m;
      else hi = m;
    }
    return { vdot: (lo + hi) / 2, source: "easy_pace" };
  }
  return { vdot: DEFAULT_VDOT, source: "default" };
}

/**
 * Speed paces from short all-out efforts (audit #25; David's 6:49/6:51 indoor
 * miles, Nov 2026). A runner whose mile is far faster than his 5K implies has
 * speed his endurance can't yet use over 5K, so the gap is BLENDED, not
 * copied: interval (I) pace moves 30% of the way to the mile's VDOT (at most
 * +4), repetition/stride (R) pace 60% (at most +8). Easy, long, threshold and
 * every estimate stay on the endurance VDOT. With no short effort faster than
 * the endurance VDOT, both equal it (unchanged behaviour).
 */
export function speedVdots(p: FitnessProfile | null, endurance: number): { i: number; r: number } {
  const short = (p?.best_efforts ?? []).filter((e) => (effortMi(e) ?? 99) <= SPEED_EFFORT_MAX_MI).map((e) => decayedVdot(e, p?.as_of)).filter((x): x is number => x != null);
  const gap = short.length ? Math.max(0, Math.max(...short) - endurance) : 0;
  // When recent heart rate capped the endurance VDOT, the speed paces stay
  // near it too: intervals at most +1, reps/strides at most +4, so a capped
  // tempo isn't followed by intervals built on the old best.
  const capped = thresholdCapVdot(p) != null;
  return { i: round1(endurance + Math.min(gap * 0.3, capped ? 1 : 4)), r: round1(endurance + Math.min(gap * 0.6, capped ? 4 : 8)) };
}

export function pacesFor(vdot: number, source: Paces["source"] = "vdot", factor = 1, speed?: { i?: number | null; r?: number | null } | null): Paces {
  const p = (f: number, v = vdot) => Math.round(paceAt(v, f) * factor);
  const vi = speed?.i && speed.i > vdot ? speed.i : vdot;
  const vr = speed?.r && speed.r > vdot ? speed.r : vdot;
  return {
    vdot: round1(vdot),
    source,
    easy_s: [p(EASY_FRACTION[0]), p(EASY_FRACTION[1])],
    long_s: [p(0.74), p(0.63)],
    marathon_s: p(0.853),
    threshold_s: p(0.926),
    interval_s: p(1.027, vi),
    rep_s: p(1.109, vr),
  };
}

export interface HrBands {
  has_hr: boolean;
  easy_ceiling: number | null;
  /** Zone 2's floor: an easy/long run below it is too easy (a walk is not zone 2). */
  easy_floor?: number | null;
  tempo: [number, number] | null;
  zones: Zone[];
}
/** Rule 14–15: zones from the phone (LTHR → HRR → %HRmax), else derived; never 220 − age. */
export function hrBandsFor(p: FitnessProfile | null): HrBands {
  const zones = p?.zones ?? [];
  const z2 = zones.find((z) => z.zone === 2);
  const z4 = zones.find((z) => z.zone === 4);
  let ceiling: number | null = z2?.high ?? null;
  let tempo: [number, number] | null = z4 ? [z4.low, z4.high] : null;
  if (ceiling == null && p?.lthr) ceiling = Math.round(p.lthr * 0.89);
  if (ceiling == null && p?.max_hr && p?.resting_hr) ceiling = Math.round(p.resting_hr + 0.7 * (p.max_hr - p.resting_hr));
  if (ceiling == null && p?.max_hr) ceiling = Math.round(p.max_hr * 0.8);
  if (tempo == null && p?.lthr) tempo = [Math.round(p.lthr * 0.95), Math.round(p.lthr * 1.0)];
  if (tempo == null && p?.max_hr) tempo = [Math.round(p.max_hr * 0.86), Math.round(p.max_hr * 0.91)];
  let floor: number | null = z2?.low ?? null;
  if (floor == null && p?.max_hr && p?.resting_hr) floor = Math.round(p.resting_hr + 0.6 * (p.max_hr - p.resting_hr));
  if (floor == null && p?.max_hr) floor = Math.round(p.max_hr * 0.7);
  if (floor == null && p?.lthr) floor = Math.round(p.lthr * 0.8);
  if (floor != null && ceiling != null && floor >= ceiling) floor = ceiling - 8;
  const has = Boolean(p?.has_hr) && ceiling != null;
  return { has_hr: has, easy_ceiling: has ? ceiling : null, easy_floor: has ? floor : null, tempo: has ? tempo : null, zones: has ? zones : [] };
}

/**
 * Easy and long paces from the runner's own zone 2 (Nov 29 2026): VDOT comes
 * from race times, and a fast racer's VDOT easy pace can sit well above zone
 * 2 (David: 5.0 mph planned, ~4 mph held at 146 bpm). When the profile has
 * heart rate and a measured `zone2_pace_s` SLOWER than the VDOT easy middle,
 * the easy band is centred on it (±5%) and the long band scaled by the same
 * ratio. Never faster than VDOT, and VDOT, estimates and hard paces are
 * unchanged.
 */
export function zone2Paces(paces: Paces, p: FitnessProfile | null, hr: HrBands): Paces {
  const z2 = p?.zone2_pace_s;
  if (!hr.has_hr || !z2) return paces;
  const mid = (paces.easy_s[0] + paces.easy_s[1]) / 2;
  if (!(z2 > mid)) return paces;
  const ratio = z2 / mid;
  return {
    ...paces,
    easy_s: [Math.round(z2 * 0.95), Math.round(z2 * 1.05)],
    long_s: [Math.round(paces.long_s[0] * ratio), Math.round(paces.long_s[1] * ratio)],
  };
}

/**
 * A served zone-2 block without a floor (days stored before `easy_floor`)
 * gets the current one. Read-only: stored days are never rewritten for it.
 */
export function withEasyFloor<T extends { segments: Segment[] }>(day: T, hr: HrBands, opts: { recovery?: boolean } = {}): T {
  const floor = hr.easy_floor;
  const ceiling = hr.easy_ceiling;
  const tempo = hr.tempo;
  let changed = false;
  let recoveryBand = null as [number, number] | null;
  const segments = day.segments.map((s) => {
    if (s.score_by !== "hr" && s.score_by !== "pace_and_hr") return s;
    let out = s;
    // Zone 2 blocks follow the CURRENT zones (Nov 29 2026): the ceiling and floor were frozen at
    // build, so a zone change never reached days already in the plan.
    if (s.zone === 2 && ceiling != null && s.hr_high != null && s.hr_high !== ceiling) out = { ...out, hr_high: ceiling };
    if (s.zone === 2 && s.kind === "steady" && floor != null && floor < (out.hr_high ?? Infinity)) {
      // A floor already there follows the zones; a missing one is added except on a recovery day
      // (the day after a hard one: easy, no floor).
      if (out.hr_low != null && out.hr_low !== floor) out = { ...out, hr_low: floor };
      else if (out.hr_low == null && !opts.recovery) out = { ...out, hr_low: floor };
    }
    // Recovery blocks stored before they had a floor (Dec 2 2026) get the
    // bottom of zone 2 (`recoveryFloor`); the ceiling stays the stored one.
    if (s.zone === 1 && s.kind === "steady" && s.hr_low == null && s.hr_high != null) {
      const rf = recoveryFloor(hr);
      if (rf != null && rf <= s.hr_high - 5) {
        out = { ...out, hr_low: rf };
        recoveryBand = [rf, s.hr_high];
      }
    }
    if (s.zone === 4 && tempo && s.hr_low != null && s.hr_high != null && (s.hr_low !== tempo[0] || s.hr_high !== tempo[1])) out = { ...out, hr_low: tempo[0], hr_high: tempo[1] };
    if (out !== s) changed = true;
    return out;
  });
  if (!changed) return day;
  // The stored subtitle said "under N bpm": say the band now served.
  const sub = (day as { subtitle?: unknown }).subtitle;
  if (recoveryBand && typeof sub === "string") {
    const [lo, hi] = recoveryBand;
    return { ...day, segments, subtitle: sub.replace(`under ${hi} bpm`, `${lo}–${hi} bpm`) };
  }
  return { ...day, segments };
}

// ─── Segments / days ──────────────────────────────────────────────────────

export type SegmentKind = "warmup" | "steady" | "work" | "recover" | "cooldown" | "walk";
export interface Segment {
  kind: SegmentKind;
  distance_mi: number | null;
  duration_s: number | null;
  rep: number | null;
  reps: number | null;
  target_pace_s: number | null;
  pace_low_s: number | null;
  pace_high_s: number | null;
  speed_mph: number | null;
  hr_low: number | null;
  hr_high: number | null;
  zone: number | null;
  score_by: "pace" | "hr" | "pace_and_hr" | "effort" | null;
  feel: string;
}

/** What a coach model sends: intent only. Every number is computed by `buildDay`. */
export interface DaySpec {
  kind: DayKind;
  distance_mi?: number | null;
  work_mi?: number | null;
  reps?: number | null;
  rep_mi?: number | null;
  rep_s?: number | null;
  recover_s?: number | null;
  pace_factor?: number | null;
  strides?: boolean | null;
  /** Stride pace vs the plan's R pace (< 1 = quicker), learned from `stride_delta` (`strideProposal`). */
  stride_pace_factor?: number | null;
  /** "secondary" = the week's one session for the secondary goal (informational). */
  for_goal?: GoalRole | null;
  note?: string | null;
  /** Easy day right after a hard one: no zone-2 floor, ceiling at Z2's middle + 1 (audit #18). */
  recovery?: boolean | null;
  /** A race-type day that is a fitness TEST: paced from VDOT, not the goal (audit #27). */
  test?: boolean | null;
  /** Number of strides on an easy day (default 4 when `strides`). */
  stride_reps?: number | null;
  /** An easy day at least 60% of the week's long run (and 4+ mi): titled "Medium-long" (Dec 2 2026). */
  medium_long?: boolean | null;
  /** Flexible plans: "Your own run", any distance from 1 mi at easy effort (graded on completion ≥ 1 mi + easy effort). */
  own_run?: boolean | null;
}

export interface Day {
  kind: DayKind;
  title: string;
  subtitle: string;
  distance_mi: number;
  est_duration_s: number;
  is_hard: boolean;
  is_key: boolean;
  flex: boolean;
  phase: Phase;
  week_index: number;
  segments: Segment[];
  note: string | null;
  /** The spec this day was built from (proposals rebuild from it). */
  spec: DaySpec;
  /** Flexible plans (set by a `flex_pick`): today taken as a rest day from the bank. */
  flex_rest?: boolean;
  /** Flexible plans: sessions a pick dropped from the week (on the picked day), for the week budget. */
  flex_dropped?: FlexDropped[];
  /** Flexible plans: dropped easy miles that fit nowhere this week; they stay on the zone 2 balance. */
  flex_carry_mi?: number;
  /** Flexible plans: the runner picked this day (every `flex_pick` locks its date); never moved or re-arranged by a later pick. */
  flex_locked?: boolean;
}
export interface FlexDropped {
  local_date: string;
  kind: DayKind;
  title: string;
  distance_mi: number;
  is_key: boolean;
}

export interface BuildContext {
  paces: Paces;
  hr: HrBands;
  focus: GoalDistance | "calories";
  /** Goal pace (s/mi) for race days, if a target time was given. */
  race_pace_s?: number | null;
}

const FEEL = {
  easy: "Conversational. You could talk in full sentences the whole way.",
  long: "Easy and patient. Breathing steady; slow down on hills rather than push.",
  tempo: "Comfortably hard. You could say a few words, not sentences.",
  work: "Hard but controlled. You couldn't hold a conversation.",
  recover: "Easy jog or walk. Let your breathing settle before the next one.",
  warmup: "Start easy and let your legs wake up.",
  cooldown: "Bring it down gently.",
  walk: "Easy walk. 1 mile or 10k steps keeps your streak.",
  race: "Even effort. Hold back the first third, then race.",
  calibration: "A hard, even effort you could just hold to the end. This sets your paces.",
};

const MIN_RUN_MI = 1;
const LONG_MAX_S = 150 * 60;
/**
 * The long run's time cap, ONE function for generation, the validator and
 * the estimates (audit #32): 150 min, 165 for a half at difficulty 4, 180
 * for a marathon at difficulty 3+ (Pfitzinger; research rule 6).
 */
export function longRunCapS(focus: GoalDistance | "calories", difficulty: Difficulty): number {
  if (focus === "marathon" && difficulty >= 3) return 180 * 60;
  if (focus === "half" && difficulty >= 4) return 165 * 60;
  return LONG_MAX_S;
}
const easyMid = (p: Paces) => Math.round((p.easy_s[0] + p.easy_s[1]) / 2);

function seg(
  kind: SegmentKind,
  len: { distance_mi?: number; duration_s?: number },
  pace: { target: number | null; low?: number | null; high?: number | null },
  hr: { low?: number | null; high?: number | null; zone?: number | null },
  scoreBy: Segment["score_by"],
  feel: string,
  rep: { rep?: number; reps?: number } = {},
): Segment {
  const t = pace.target != null ? Math.round(pace.target) : null;
  return {
    kind,
    distance_mi: len.distance_mi != null ? round2(len.distance_mi) : null,
    duration_s: len.distance_mi == null && len.duration_s != null ? Math.round(len.duration_s) : null,
    rep: rep.rep ?? null,
    reps: rep.reps ?? null,
    target_pace_s: t,
    pace_low_s: pace.low != null ? Math.round(pace.low) : t,
    pace_high_s: pace.high != null ? Math.round(pace.high) : t,
    speed_mph: t ? round1(3600 / t) : null,
    hr_low: hr.low ?? null,
    hr_high: hr.high ?? null,
    zone: hr.zone ?? null,
    score_by: scoreBy,
    feel,
  };
}

/** A recovery jog's ceiling: the middle of zone 2 + 1 bpm (audit #18). */
export function recoveryCeiling(hr: HrBands): number | null {
  if (hr.easy_ceiling == null) return null;
  return hr.easy_floor != null ? Math.round((hr.easy_floor + hr.easy_ceiling) / 2) + 1 : hr.easy_ceiling - 5;
}
/**
 * A recovery jog's floor: 2 bpm under zone 2's floor (Dec 2 2026). David's
 * 4.1 mph recovery mile sat at ~131 bpm, below zone 2 the whole way; he asked
 * for the time to count as zone 2. So a recovery day is the bottom of zone 2
 * (140–149 for him): still gentler than easy (ceiling at zone 2's middle),
 * with a floor the live coach can nudge up to. null without zones, or when
 * the band would be under 5 bpm wide.
 */
export function recoveryFloor(hr: HrBands): number | null {
  const ceiling = recoveryCeiling(hr);
  if (hr.easy_floor == null || ceiling == null) return null;
  const floor = hr.easy_floor - 2;
  return floor <= ceiling - 5 ? floor : null;
}
function recoverySeg(mi: number, ctx: BuildContext, f: number): Segment {
  const band = ctx.paces.easy_s;
  const mid = (band[0] + band[1]) / 2;
  // Zone 1 marks a recovery block (served zone-2 rules never touch it): held
  // in the bottom of zone 2 (`recoveryFloor`–`recoveryCeiling`). Target pace
  // between the easy middle and the easy band's slow end; the coach moves it
  // by heart rate from there.
  return seg(
    "steady",
    { distance_mi: mi },
    { target: ((mid + band[1]) / 2) * f, low: band[0] * f, high: band[1] * 1.08 * f },
    { low: recoveryFloor(ctx.hr), high: recoveryCeiling(ctx.hr), zone: ctx.hr.has_hr ? 1 : null },
    ctx.hr.has_hr ? "hr" : "pace",
    "Recovery: gentler than easy. Let yesterday's work soak in.",
  );
}
function easySeg(kind: SegmentKind, mi: number, ctx: BuildContext, f: number, longRun = false): Segment {
  const band = longRun ? ctx.paces.long_s : ctx.paces.easy_s;
  return seg(
    kind,
    { distance_mi: mi },
    { target: ((band[0] + band[1]) / 2) * f, low: band[0] * f, high: band[1] * f },
    // Steady easy/long blocks hold zone 2 from both sides; a warm-up starts
    // below it and a cool-down comes down through it, so those get no floor.
    { low: kind === "steady" ? ctx.hr.easy_floor ?? null : null, high: ctx.hr.easy_ceiling, zone: ctx.hr.has_hr ? 2 : null },
    ctx.hr.has_hr ? "hr" : "pace",
    kind === "warmup" ? FEEL.warmup : kind === "cooldown" ? FEEL.cooldown : longRun ? FEEL.long : FEEL.easy,
  );
}

const REP_LABEL: Record<string, string> = { "0.25": "400m", "0.37": "600m", "0.5": "800m", "0.62": "1K", "0.75": "1200m", "1": "1 mi" };
const repLabel = (mi: number) => REP_LABEL[String(round2(mi))] ?? `${fmtMi(mi)} mi`;

function segDistance(segs: Segment[], ctx: BuildContext): number {
  return round2(
    segs.reduce((a, s) => {
      if (s.kind === "walk") return a;
      if (s.distance_mi != null) return a + s.distance_mi;
      const pace = s.target_pace_s ?? easyMid(ctx.paces) * 1.15;
      return a + (s.duration_s ?? 0) / pace;
    }, 0),
  );
}
function segDuration(segs: Segment[], ctx: BuildContext): number {
  return Math.round(
    segs.reduce((a, s) => {
      if (s.duration_s != null) return a + s.duration_s;
      const pace = s.target_pace_s ?? (s.kind === "walk" ? 1080 : easyMid(ctx.paces));
      return a + (s.distance_mi ?? 0) * pace;
    }, 0),
  );
}

function validSpec(spec: DaySpec): DaySpec {
  if (!spec || !DAY_KINDS.includes(spec.kind)) throw new EngineError("invalid_day_spec", { field: "kind" });
  const n = (v: unknown, lo: number, hi: number, field: string) => {
    if (v === null || v === undefined) return null;
    const x = Number(v);
    if (!Number.isFinite(x) || x < lo || x > hi) throw new EngineError("invalid_day_spec", { field, range: [lo, hi] });
    return x;
  };
  return {
    kind: spec.kind,
    distance_mi: n(spec.distance_mi, 0.5, 50, "distance_mi"),
    work_mi: n(spec.work_mi, 0.25, 20, "work_mi"),
    reps: n(spec.reps, 1, 30, "reps") != null ? Math.round(Number(spec.reps)) : null,
    rep_mi: n(spec.rep_mi, 0.05, 3, "rep_mi"),
    rep_s: n(spec.rep_s, 10, 1800, "rep_s"),
    recover_s: n(spec.recover_s, 0, 600, "recover_s"),
    pace_factor: n(spec.pace_factor, 0.85, 1.15, "pace_factor"),
    strides: spec.strides == null ? null : Boolean(spec.strides),
    stride_pace_factor: n(spec.stride_pace_factor, 0.85, 1.1, "stride_pace_factor"),
    for_goal: spec.for_goal === "primary" || spec.for_goal === "secondary" ? spec.for_goal : null,
    note: typeof spec.note === "string" ? spec.note.slice(0, 600) : null,
    ...(spec.recovery ? { recovery: true } : {}),
    ...(spec.test ? { test: true } : {}),
    ...(spec.stride_reps != null ? { stride_reps: clamp(Math.round(Number(spec.stride_reps) || 4), 2, 10) } : {}),
    ...(spec.medium_long ? { medium_long: true } : {}),
    ...(spec.own_run && spec.kind === "easy" ? { own_run: true } : {}),
  };
}

/** A full Day from a DaySpec: every distance, pace, speed and HR band computed here. */
export function buildDay(
  rawSpec: DaySpec,
  ctx: BuildContext,
  meta: { phase?: Phase; week_index?: number; flex?: boolean } = {},
): Day {
  const spec = validSpec(rawSpec);
  const f = spec.pace_factor ?? 1;
  const p = ctx.paces;
  const segs: Segment[] = [];
  let title = "";
  let subtitle = "";
  let note: string | null = spec.note ?? null;
  const total = spec.distance_mi ?? null;
  switch (spec.kind) {
    case "walk": {
      segs.push(seg("walk", { distance_mi: 1 }, { target: null }, {}, null, FEEL.walk));
      title = "Walk day";
      subtitle = "1 mile or 10k steps keeps the streak";
      note ??= "Walk it off. A walk day still keeps the streak: 1 mile or 10k steps.";
      break;
    }
    case "easy":
    case "long": {
      const long = spec.kind === "long";
      const d = Math.max(MIN_RUN_MI, round2(total ?? (long ? 4 : 3)));
      const recovery = !long && Boolean(spec.recovery);
      segs.push(recovery ? recoverySeg(d, ctx, f) : easySeg("steady", d, ctx, f, long));
      if (spec.strides) {
        // Strides at R pace: 20 s outdoors. Treadmill belts take several
        // seconds to reach speed, so the phone scores from 95% of target
        // (audit #11); 6 reps at difficulty 3+. `stride_pace_factor` is the
        // learned stride progression (strideProposal).
        const n = spec.stride_reps ?? 4;
        const sf = f * (spec.stride_pace_factor ?? 1);
        for (let r = 1; r <= n; r++) {
          segs.push(seg("work", { duration_s: 20 }, { target: p.rep_s * sf, low: p.rep_s * sf * 0.96, high: p.rep_s * sf * 1.04 }, {}, "pace", "Quick and relaxed, not a sprint.", { rep: r, reps: n }));
          if (r < n) segs.push(seg("recover", { duration_s: 60 }, { target: null }, {}, null, FEEL.recover, { rep: r, reps: n }));
        }
      }
      const band = long ? p.long_s : p.easy_s;
      const rc = recoveryCeiling(ctx.hr);
      const rf = recoveryFloor(ctx.hr);
      const recBpm = rc ? (rf ? `${rf}–${rc} bpm` : `under ${rc} bpm`) : null;
      const mediumLong = !long && !recovery && Boolean(spec.medium_long);
      title = `${long ? "Long" : recovery ? "Recovery" : mediumLong ? "Medium-long" : "Easy"} ${fmtMi(d)} mi${spec.strides ? " + strides" : ""}`;
      if (spec.own_run && !long) {
        title = "Your own run";
        note ??= `Your own run: any distance from 1 mi, about ${fmtMi(d)} mi if you want a number. Keep it easy.`;
      }
      if (mediumLong) note ??= "Medium-long run: easy, zone 2. Your second-longest run of the week builds endurance without a long run's fatigue.";
      subtitle = recovery
        ? `Gentle${recBpm ? `, ${recBpm}` : `, slower than ${formatPace(band[1] * f)}/mi`}`
        : `At ${formatPace(band[0] * f)}–${formatPace(band[1] * f)}/mi${ctx.hr.easy_ceiling ? (ctx.hr.easy_floor ? `, ${ctx.hr.easy_floor}–${ctx.hr.easy_ceiling} bpm` : `, under ${ctx.hr.easy_ceiling} bpm`) : ""}`;
      if (recovery) note ??= rf && rc
        ? `Recovery run after yesterday's hard session: the bottom of zone 2, ${rf}–${rc} bpm. Gentler than easy, still zone 2 time.`
        : `Recovery run after yesterday's hard session: gentler than easy${rc ? `, under ${rc} bpm` : ""}. No minimum pace.`;
      note ??= long
        ? "Long and easy. Time on your feet builds the engine; keep it conversational."
        : ctx.hr.easy_ceiling
          ? ctx.hr.easy_floor
            ? `Easy means easy: zone 2, ${ctx.hr.easy_floor}–${ctx.hr.easy_ceiling} bpm.`
            : `Easy means easy: zone 2, under ${ctx.hr.easy_ceiling} bpm.`
          : "Easy means easy: you should be able to talk in full sentences.";
      break;
    }
    case "tempo": {
      const wu = total != null && total >= 6 ? 1 : 0.5;
      const work = round025(spec.work_mi ?? Math.max(1, (total ?? 4) - 2 * wu));
      const rest = Math.max(0, round2((total ?? work + 2 * wu) - work));
      const w = rest > 0 ? round2(Math.min(wu, rest / 2)) : 0;
      const c = round2(rest - w);
      if (w > 0) segs.push(easySeg("warmup", w, ctx, f));
      const t = p.threshold_s * f;
      segs.push(seg("work", { distance_mi: work }, { target: t, low: t - 8, high: t + 8 }, { low: ctx.hr.tempo?.[0] ?? null, high: ctx.hr.tempo?.[1] ?? null, zone: ctx.hr.has_hr ? 4 : null }, ctx.hr.has_hr ? "pace_and_hr" : "pace", FEEL.tempo));
      if (c > 0) segs.push(easySeg("cooldown", c, ctx, f));
      title = `Tempo ${fmtMi(segDistance(segs, ctx))} mi`;
      subtitle = `${fmtMi(work)} mi at ${formatPace(t)}/mi (${round1(3600 / t)} mph)`;
      note ??= "Tempo day: comfortably hard in the middle, easy on both ends.";
      break;
    }
    case "intervals": {
      const reps = spec.reps ?? 5;
      const repMi = spec.rep_s != null ? null : spec.rep_mi ?? (ctx.focus === "mile" ? 0.25 : 0.5);
      const t = (ctx.focus === "mile" && repMi != null && repMi <= 0.25 ? (p.interval_s + p.rep_s) / 2 : p.interval_s) * f;
      const repDur = repMi != null ? repMi * t : spec.rep_s!;
      const recover = spec.recover_s ?? (repDur <= 120 ? 120 : repDur <= 240 ? 150 : 180);
      const tol = Math.max(3, t * 0.0125);
      const wu = total != null && total >= 6 ? 1 : 0.75;
      segs.push(easySeg("warmup", wu, ctx, f));
      for (let r = 1; r <= reps; r++) {
        segs.push(
          seg(
            "work",
            repMi != null ? { distance_mi: repMi } : { duration_s: spec.rep_s! },
            { target: t, low: t - tol, high: t + tol },
            { zone: ctx.hr.has_hr ? 5 : null },
            repDur < 120 || !ctx.hr.has_hr ? "pace" : "pace_and_hr",
            FEEL.work,
            { rep: r, reps },
          ),
        );
        if (r < reps) segs.push(seg("recover", { duration_s: recover }, { target: null }, {}, null, FEEL.recover, { rep: r, reps }));
      }
      const sofar = segDistance(segs, ctx);
      const cd = total != null ? Math.max(0.25, round2(total - sofar)) : wu >= 1 ? 1 : 0.5;
      segs.push(easySeg("cooldown", cd, ctx, f));
      title = repMi != null ? `${reps} × ${repLabel(repMi)}` : `${reps} × ${formatDuration(spec.rep_s!)}`;
      subtitle = `At ${formatPace(t)}/mi (${round1(3600 / t)} mph), ${formatDuration(recover)} jog between`;
      note ??= "Intervals day. Easy days stay easy so this one can be fast.";
      break;
    }
    case "race": {
      const d = total ?? 3.10686;
      // A retest is paced from current fitness (its own VDOT race pace), not
      // the goal's pace: a 5K at half-marathon goal pace measures nothing.
      const vdotPace = raceTimeFor(p.vdot, d) / d;
      const t = spec.test ? vdotPace : ctx.race_pace_s ?? vdotPace;
      segs.push(easySeg("warmup", 0.5, ctx, 1));
      segs.push(seg("work", { distance_mi: d }, { target: t, low: t - 10, high: t + 10 }, {}, spec.test ? "effort" : "pace", FEEL.race));
      title = spec.test ? `Retest: ${fmtMi(d)} mi` : `Race: ${fmtMi(d)} mi`;
      subtitle = spec.test ? `Hard and even, about ${formatPace(t)}/mi` : `Goal pace ${formatPace(t)}/mi`;
      note ??= spec.test ? "Retest: a hard, even effort. It updates your paces." : "Race day. Go see what the training built.";
      break;
    }
    case "calibration": {
      // A 30-minute LTHR test is built BY TIME at threshold pace (audit #27);
      // distance tests at interval pace (a mile) or 3K/5K race pace.
      const byTime = spec.rep_s != null && spec.rep_s >= 600;
      const d = total ?? 1;
      const t = (byTime ? p.threshold_s : d > 1.5 ? raceTimeFor(p.vdot, d) / d : p.interval_s) * f;
      segs.push(easySeg("warmup", 0.75, ctx, f));
      segs.push(seg("work", byTime ? { duration_s: spec.rep_s! } : { distance_mi: d }, { target: t, low: t - 30, high: t + 30 }, {}, "effort", FEEL.calibration));
      segs.push(easySeg("cooldown", 0.5, ctx, f));
      title = byTime ? `${Math.round(spec.rep_s! / 60)}-minute test` : d <= 1.01 ? "1-mile time trial" : `${fmtMi(d)} mi time trial`;
      subtitle = "Hard, even effort. This sets your paces.";
      note ??= "Calibration run: run it hard and even. Your plan's paces come from it.";
      break;
    }
  }
  const distance = spec.kind === "walk" ? 0 : segDistance(segs, ctx);
  return {
    kind: spec.kind,
    title,
    subtitle,
    distance_mi: distance,
    est_duration_s: segDuration(segs, ctx),
    is_hard: isHard(spec.kind),
    is_key: isKey(spec.kind),
    flex: Boolean(meta.flex),
    phase: meta.phase ?? "rolling",
    week_index: meta.week_index ?? 0,
    segments: segs,
    note,
    spec: { ...spec, distance_mi: spec.kind === "walk" ? null : spec.distance_mi ?? distance },
  };
}

/** Rebuild an existing day's spec with changes (keeps its meta). */
export function rebuild(day: Day, patch: Partial<DaySpec>, ctx: BuildContext): Day {
  return buildDay({ ...day.spec, ...patch, note: patch.note ?? null }, ctx, { phase: day.phase, week_index: day.week_index, flex: day.flex });
}

// ─── Plan settings → structure ────────────────────────────────────────────

export interface PlanSettings {
  goals: Goal[];
  target_date: string | null;
  runs_per_week: number;
  difficulty: Difficulty;
  walk_mode: WalkMode;
  fixed_walk_days: number[];
  start_date: string;
  /** Plan-wide pace multiplier from applied pace updates (>1 slower). */
  pace_factor?: number;
  /** Week-1 volume fixed at plan creation (`baseline.start_weekly_mi`, audit #19); else from the profile. */
  start_weekly_mi?: number | null;
  /** Plan-level levers (proposal `plan_patch.levers`, audit W-24). */
  growth_mi?: number | null;
  hard_sessions?: number | null;
  long_target_mi?: number | null;
  /** Flexible plans (Dec 2 2026): mode, busy days, patterns, day notes (`normalizeSchedule`). Absent = fixed, none. */
  schedule?: Schedule | null;
}

/**
 * Parse goals. With roles: 1–2 goals, exactly one primary, ≤ 1 secondary.
 * Legacy (no role anywhere): 1–4 goals, roles assigned by `withRoles`.
 * `target_date` is kept only when sent (range-checked by the caller, which knows the start date).
 */
export function validateGoals(raw: unknown): Goal[] {
  if (!Array.isArray(raw) || raw.length < 1 || raw.length > 4) throw new EngineError("invalid_goals");
  let ji = 0, bc = 0;
  const out = raw.map((g: any, gi: number) => {
    if (!g || !GOAL_TYPES.includes(g.type)) throw new EngineError("invalid_goals");
    let goal: Goal;
    if (g.type === "distance_time") {
      if (!GOAL_DISTANCES.includes(g.distance)) throw new EngineError("invalid_goals", { field: "distance" });
      const o: Goal = { type: "distance_time", distance: g.distance };
      if (g.distance === "custom") {
        const d = Number(g.distance_mi);
        if (!Number.isFinite(d) || d < 0.5 || d > 31.1) throw new EngineError("invalid_goals", { field: "distance_mi" });
        o.distance_mi = round2(d);
      } else o.distance_mi = round2(DISTANCE_MI[g.distance as Exclude<GoalDistance, "custom">]);
      if (g.target_s != null) {
        const t = Number(g.target_s);
        if (!Number.isFinite(t) || t / o.distance_mi! < 180 || t / o.distance_mi! > 1800) throw new EngineError("invalid_goals", { field: "target_s" });
        o.target_s = Math.round(t);
      } else o.target_s = null;
      goal = o;
    } else if (g.type === "just_improve") {
      if (++ji > 1) throw new EngineError("invalid_goals");
      goal = { type: "just_improve" };
    } else {
      if (++bc > 1) throw new EngineError("invalid_goals");
      const m = g.weekly_minutes == null ? 150 : Number(g.weekly_minutes);
      if (!Number.isFinite(m) || m < 60 || m > 600) throw new EngineError("invalid_goals", { field: "weekly_minutes" });
      goal = { type: "burn_calories", weekly_minutes: Math.round(m) };
    }
    if (g.role != null) {
      if (!GOAL_ROLES.includes(g.role)) throw new EngineError("invalid_goals", { field: "role", goal_index: gi });
      goal.role = g.role;
    }
    if (g.target_date !== undefined) {
      if (g.target_date !== null && !isIsoDate(g.target_date)) throw new EngineError("invalid_target_date", { goal_index: gi });
      goal.target_date = g.target_date;
    }
    return goal;
  });
  if (out.some((g) => g.role != null)) {
    if (out.length > 2 || out.some((g) => g.role == null)) throw new EngineError("invalid_goals", { field: "role" });
    if (out.filter((g) => g.role === "primary").length !== 1) throw new EngineError("invalid_goals", { field: "role" });
    return out;
  }
  return withRoles(out);
}

/** Roles for legacy goal lists: the longest race (else just improve, else calories) is primary, the next goal secondary. */
export function withRoles(goals: Goal[]): Goal[] {
  if (goals.some((g) => g.role === "primary")) return goals;
  let pi = -1;
  goals.forEach((g, i) => {
    if (g.type !== "distance_time") return;
    if (pi < 0 || (goalDistanceMi(g) ?? 0) > (goalDistanceMi(goals[pi]) ?? 0)) pi = i;
  });
  if (pi < 0) pi = goals.findIndex((g) => g.type === "just_improve");
  if (pi < 0) pi = 0;
  const si = goals.findIndex((_, i) => i !== pi);
  return goals.map((g, i) => ({ ...g, role: i === pi ? "primary" : i === si ? "secondary" : null }));
}
export const primaryGoal = (goals: Goal[]): Goal => withRoles(goals).find((g) => g.role === "primary")!;
export const secondaryGoal = (goals: Goal[]): Goal | null => withRoles(goals).find((g) => g.role === "secondary") ?? null;

const focusOfGoal = (g: Goal): GoalDistance | "calories" =>
  g.type === "distance_time" ? g.distance! : g.type === "just_improve" ? "5k" : "calories";
/** The goal the plan's sessions are shaped around (rule 23): the PRIMARY goal. */
export function focusOf(goals: Goal[]): GoalDistance | "calories" {
  return focusOfGoal(primaryGoal(goals));
}
const focusDistanceMi = (goals: Goal[]) => {
  const p = primaryGoal(goals);
  return p.type === "distance_time" ? goalDistanceMi(p) ?? 0 : 0;
};

/**
 * Rule 3: hard sessions per week (audit #3): the smallest of
 *  - runs/week: 1–3 → 1, 4–5 → 2, 6–7 → 2 (3 when experienced);
 *  - training level: new 0 (strides), novice 1, intermediate 2, experienced 3;
 *  - weekly volume, when known: under 8 mi → 1, under 20 mi → 2, else 3
 *    (quality work scales with volume: Daniels; Seiler 2010 / Esteve-Lanao
 *    2007 ~80/20 by time — 2 short sessions are ~10–15% of a 14 mi week).
 * Calorie primary ≤ 1 (rule 22). A plan lever (`hard_sessions`) may move it
 * within the runs/week limit and ≤ 3.
 */
export function hardSessionsFor(
  runsPerWeek: number,
  experience: FitnessProfile["experience"],
  goals: Goal[],
  opts: { weekly_mi?: number | null; override?: number | null } = {},
): number {
  const byRuns = runsPerWeek <= 3 ? 1 : runsPerWeek <= 5 ? 2 : experience === "experienced" ? 3 : 2;
  const byLevel = experience === "new" ? 0 : experience === "novice" ? 1 : experience === "intermediate" ? 2 : experience === "experienced" ? 3 : byRuns;
  const V = opts.weekly_mi;
  const byVol = V == null ? 3 : V < 8 ? 1 : V < 20 ? 2 : 3;
  let h = Math.min(byRuns, byLevel, byVol);
  if (opts.override != null) h = clamp(Math.round(opts.override), 0, Math.min(3, runsPerWeek <= 3 ? 1 : runsPerWeek <= 5 ? 2 : 3));
  if (focusOf(goals) === "calories") h = Math.min(h, 1);
  if (experience === "new") h = 0; // strides only for a new runner's first 8 weeks
  return h;
}

/**
 * Chronic weekly load (audit #1): the mileage a runner has TOLERATED, not a
 * 4-week mean dragged down by one off week (Gabbett 2016: chronic load
 * protects; Impellizzeri 2020 / Lolli 2019 on rolling-average artefacts).
 * max(4-week mean, 4-week median, mean of the best 3 of the last 6 weeks).
 * The phone's `chronic_weekly_mi` wins when sent.
 */
export function chronicLoad(p: FitnessProfile | null): number {
  if (!p) return 0;
  if (p.chronic_weekly_mi != null) return round1(p.chronic_weekly_mi);
  const weeks = (p.weekly_miles_6w?.length ? p.weekly_miles_6w : p.weekly_miles_by_week ?? []).filter((x): x is number => Number.isFinite(x));
  const last4 = weeks.slice(-4);
  const mean4 = p.weekly_miles_4w ?? (last4.length ? last4.reduce((a, b) => a + b, 0) / last4.length : 0);
  const sorted = [...last4].sort((a, b) => a - b);
  const median4 = sorted.length ? (sorted.length % 2 ? sorted[(sorted.length - 1) / 2] : (sorted[sorted.length / 2 - 1] + sorted[sorted.length / 2]) / 2) : 0;
  const best3 = [...weeks.slice(-6)].sort((a, b) => b - a).slice(0, 3);
  const best3mean = best3.length >= 3 ? best3.reduce((a, b) => a + b, 0) / 3 : 0;
  return round1(Math.max(mean4, median4, best3mean));
}

const EXP_RANK: Record<Experience, number> = { new: 0, novice: 1, intermediate: 2, experienced: 3 };

/**
 * Training level from history, not one rolling average (audit #2; Videbæk
 * 2015: the novice injury rate is defined by training history). Uses the
 * contract fields when the phone sends them, else the older ones.
 *  - new: under 8 weeks running, or fewer than 4 runs;
 *  - experienced: 1 year+ running and ≥ 20 mi/week chronic and a 10 mi run;
 *  - intermediate: 26 weeks+ running AND (≥ 150 lifetime mi OR a 5 mi run) AND ≥ 8 mi/week chronic;
 *  - novice otherwise.
 */
export function experienceFor(p: FitnessProfile | null, today: string): { level: Experience; reason: string } {
  if (!p) return { level: "novice", reason: "novice: no running history yet" };
  const first = p.first_run_date;
  const weeks = first && isIsoDate(first) ? Math.max(0, dayDiff(first, today) / 7) : null;
  const lifetime = p.lifetime_miles ?? (typeof p.total_miles === "number" ? (p.total_miles as number) : null);
  const runs = p.lifetime_runs ?? p.runs_analyzed ?? null;
  const longest = p.longest_run_mi ?? p.longest_run_30d_mi ?? 0;
  const chronic = chronicLoad(p);
  const yrs = weeks != null ? `${round1(weeks / 52)} years running` : "running history unknown";
  const facts = `${yrs}, ${lifetime != null ? `${Math.round(lifetime)} lifetime mi` : "lifetime miles unknown"}, longest run ${fmtMi(longest)} mi, ${fmtMi(chronic)} mi/week`;
  if ((weeks != null && weeks < 8) || (runs != null && runs < 4)) return { level: "new", reason: `new: ${facts}` };
  // Without a first-run date, the phone's own label is the best evidence of time running.
  const time26 = weeks != null ? weeks >= 26 : p.experience === "experienced" || p.experience === "intermediate" || (p.experience === "novice" && (lifetime ?? 0) >= 150);
  const time52 = weeks != null ? weeks >= 52 : p.experience === "experienced";
  if (time52 && chronic >= 20 && longest >= 10) return { level: "experienced", reason: `experienced: ${facts}` };
  if (time26 && ((lifetime ?? 0) >= 150 || longest >= 5) && chronic >= 8) return { level: "intermediate", reason: `intermediate: ${facts}` };
  return { level: p.experience === "new" ? "new" : "novice", reason: `novice: ${facts}` };
}

/**
 * Weekly re-derivation with hysteresis (audit #2): an upgrade needs 2
 * qualifying checks in a row; a downgrade never happens here (only a return
 * from a break resets volume, rule 13).
 */
export function nextExperience(current: Experience | null | undefined, derived: Experience, pending: { level: Experience; count: number } | null | undefined): { level: Experience; pending: { level: Experience; count: number } | null; changed: boolean } {
  if (!current) return { level: derived, pending: null, changed: true };
  if (EXP_RANK[derived] <= EXP_RANK[current]) return { level: current, pending: null, changed: false };
  const count = pending && pending.level === derived ? pending.count + 1 : 1;
  if (count >= 2) return { level: derived, pending: null, changed: true };
  return { level: current, pending: { level: derived, count }, changed: false };
}

/**
 * What the effort slider (difficulty 1–4) scales (audit #5): `start`
 * first-week volume vs CHRONIC load, `peak` peak weekly volume, `growth`
 * weekly ramp with `cap_mi` its absolute limit, `long` long-run share, `vo2`
 * / `tempo` work per session as a share of the week (rule 4 caps: VO2 ≤ 8%,
 * threshold ≤ 10%), `strides` stride days a week. Every knob rises strictly
 * from 1 to 4, so "max" is never "push". 10% steps aren't protective
 * (Buist 2008); risk rose above ~30% (Nielsen 2014), so growth stays ≤ 12%.
 */
export const VOLUME_KNOBS: Record<Difficulty, { start: number; peak: number; growth: number; cap_mi: number; long: number; vo2: number; tempo: number; strides: number }> = {
  1: { start: 0.9, peak: 0.75, growth: 0.05, cap_mi: 1.5, long: 0.8, vo2: 0.05, tempo: 0.07, strides: 0 },
  2: { start: 1, peak: 0.9, growth: 0.075, cap_mi: 2, long: 0.9, vo2: 0.06, tempo: 0.08, strides: 1 },
  3: { start: 1.05, peak: 1.1, growth: 0.1, cap_mi: 2.5, long: 1, vo2: 0.07, tempo: 0.09, strides: 2 },
  4: { start: 1.2, peak: 1.3, growth: 0.12, cap_mi: 3, long: 1.05, vo2: 0.08, tempo: 0.1, strides: 2 },
};

/** Rule 9 taper length by race distance. */
export function taperDays(distanceMi: number): number {
  if (distanceMi <= 3.2) return 7;
  if (distanceMi <= 6.3) return 9;
  if (distanceMi <= 13.2) return 14;
  return 21;
}
const TAPER_FACTORS: Record<number, number[]> = { 1: [0.55], 2: [0.75, 0.5], 3: [0.8, 0.65, 0.5] };

export interface WeekInfo {
  index: number;
  monday: string;
  phase: Phase;
  cutback: boolean;
  volume_mi: number;
  hard: number;
  long: boolean;
  retest: boolean;
}

/**
 * Rule 5: the next week's increase — the difficulty's % or its mile cap
 * (whichever is smaller), ≥ +1 under 10 mi/wk, never > 30%. A plan lever
 * (`growth_mi`) replaces the % step, within the same 30% and 3 mi limits.
 */
export function rampStep(current: number, difficulty: Difficulty, leverMi?: number | null): number {
  const k = VOLUME_KNOBS[difficulty];
  let inc = leverMi != null ? clamp(leverMi, 0, 3) : Math.min(current * k.growth, k.cap_mi);
  if (leverMi == null && current < 10) inc = Math.max(inc, difficulty === 1 ? 0.5 : 1);
  return Math.min(inc, Math.max(0.5, current * 0.3));
}

function peakWeekly(s: PlanSettings, start: number, paces: Paces): number {
  const dfac = VOLUME_KNOBS[s.difficulty].peak;
  const focus = focusOf(s.goals);
  let peak: number;
  if (focus === "calories") {
    const g = primaryGoal(s.goals);
    const minutes = (g?.weekly_minutes ?? 150) * (s.difficulty === 4 ? 1.5 : 1); // stretch 225+
    peak = (minutes * 60) / easyMid(paces);
  } else {
    const byFocus: Record<GoalDistance, number> = { mile: 15, "5k": 20, "10k": 25, half: 30, marathon: 40, custom: 20 };
    peak = byFocus[focus] * dfac;
    if (focus === "custom") peak = Math.max(15, focusDistanceMi(s.goals) * 2.2) * dfac;
    if (primaryGoal(s.goals).type === "just_improve") peak = Math.min(30, Math.max(start * 1.5, 15)) * dfac;
  }
  const byRuns = s.runs_per_week * (s.runs_per_week <= 2 ? 5 : 7);
  return Math.max(start, Math.min(peak, byRuns));
}

/**
 * Week-1 volume (audit #1): chronic load × the difficulty's start factor,
 * never below one mile per run day. A plan stores it at creation
 * (`baseline.start_weekly_mi`, audit #19) so later profile changes don't
 * re-anchor every future week; levers replace it.
 */
export function startWeekly(s: PlanSettings, profile: FitnessProfile | null): number {
  if (s.start_weekly_mi != null && s.start_weekly_mi > 0) return round1(Math.max(s.runs_per_week * MIN_RUN_MI, s.start_weekly_mi));
  return Math.max(s.runs_per_week * MIN_RUN_MI, round1(chronicLoad(profile) * VOLUME_KNOBS[s.difficulty].start));
}

const cutbackEvery = (p: FitnessProfile | null) => ((p?.age ?? 0) >= 50 || p?.experience === "new" ? 3 : 4);

/** Week descriptors 0..n−1: phases (rule 1), cutbacks (rule 2), ramp (rule 5), taper (rule 9). */
export function planWeeks(s: PlanSettings, profile: FitnessProfile | null, paces: Paces, through: number): WeekInfo[] {
  const start = startWeekly(s, profile);
  const peak = peakWeekly(s, start, paces);
  const every = cutbackEvery(profile);
  const longOk = s.runs_per_week >= 3 || (s.runs_per_week === 2 && focusDistanceMi(s.goals) >= 6);
  const monday0 = weekStart(s.start_date);
  const out: WeekInfo[] = [];
  let level = start;
  let peakReached = start;
  let total = Infinity;
  let taperW = 0, peakW = 0, baseW = 0;
  if (s.target_date) {
    total = Math.floor(dayDiff(monday0, weekStart(s.target_date)) / 7) + 1;
    taperW = Math.min(3, Math.max(1, Math.round(taperDays(focusDistanceMi(s.goals) || 3.1) / 7)));
    if (total <= taperW + 1) taperW = Math.max(0, total - 1);
    peakW = total - taperW >= 10 ? 2 : total - taperW >= 6 ? 1 : 0;
    baseW = Math.min(Math.max(1, total - taperW - peakW), Math.max(4, Math.floor((total - taperW - peakW) / 2)));
  }
  const n = Math.min(through, Number.isFinite(total) ? total : through);
  let sinceCutback = 0;
  let lastVol = start;
  for (let w = 0; w < n; w++) {
    const monday = addDays(monday0, 7 * w);
    let phase: Phase = "rolling";
    let cutback = false;
    let vol = level;
    let hard = hardSessionsFor(s.runs_per_week, profile?.experience ?? null, s.goals, { weekly_mi: level, override: s.hard_sessions ?? null });
    let retest = false;
    if (Number.isFinite(total)) {
      const fromEnd = total - 1 - w; // 0 = race week
      if (fromEnd < taperW) {
        phase = fromEnd === 0 ? "race" : "taper";
        const fac = TAPER_FACTORS[taperW][taperW - 1 - fromEnd];
        vol = peakReached * fac;
      } else if (fromEnd < taperW + peakW) {
        phase = "peak";
        vol = level;
      } else {
        phase = w < baseW ? "base" : "build";
      }
    }
    if (phase !== "taper" && phase !== "race" && phase !== "peak") {
      if (sinceCutback === every - 1 && w > 0) {
        cutback = true;
        vol = lastVol * 0.75; // rule 2: −25% on the week before, keep one short quality session
        hard = Math.min(hard, 1);
        retest = !Number.isFinite(total) && w >= 6 && (w + 1) % 8 === 0 && focusOf(s.goals) !== "calories";
        sinceCutback = 0;
      } else {
        sinceCutback++;
      }
    }
    if (phase === "base") hard = Math.min(hard, 1);
    vol = Math.max(s.runs_per_week * MIN_RUN_MI, round1(vol));
    out.push({ index: w, monday, phase: cutback ? "cutback" : phase, cutback, volume_mi: vol, hard, long: longOk, retest });
    if (!cutback) lastVol = vol;
    if (!cutback && phase !== "taper" && phase !== "race") {
      peakReached = Math.max(peakReached, level);
      if (phase !== "peak") level = Math.min(Math.max(peak, level), level + rampStep(level, s.difficulty, s.growth_mi ?? null));
    }
  }
  return out;
}

/** Run-day patterns (0 = Mon) by runs per week. */
const RUN_PATTERNS: Record<number, number[]> = {
  1: [5],
  2: [2, 5],
  3: [1, 3, 5],
  4: [0, 2, 3, 5],
  5: [0, 1, 3, 5, 6],
  6: [0, 1, 2, 3, 5, 6],
  7: [0, 1, 2, 3, 4, 5, 6],
};

export interface WeekLayout {
  /** weekday → kind; `flex` marks flexible-mode optional runs. */
  slots: { kind: DayKind | "easy"; flex: boolean }[];
}

/** Which weekdays are runs, walks, hard and long (rules 3, 11: never two hard days in a row). */
export function layoutWeek(
  s: Pick<PlanSettings, "runs_per_week" | "walk_mode" | "fixed_walk_days" | "goals"> & { schedule?: Schedule | null },
  week: Pick<WeekInfo, "hard" | "long" | "phase"> & { index?: number },
): WeekLayout {
  let runDays: number[];
  let flexDays: number[] = [];
  if (s.walk_mode === "fixed") {
    const walk = new Set(s.fixed_walk_days);
    runDays = [0, 1, 2, 3, 4, 5, 6].filter((d) => !walk.has(d));
  } else {
    runDays = RUN_PATTERNS[clamp(s.runs_per_week, 1, 7)];
    if (s.walk_mode === "flexible") flexDays = [0, 1, 2, 3, 4, 5, 6].filter((d) => !runDays.includes(d));
  }
  // Busy days and patterns (Dec 2 2026): a `rest` weekday is a walk day (its
  // run moves to the nearest free weekday); busy / no_hard weekdays never get
  // a hard session or the long run.
  const wd = scheduleWeekdays(s.schedule);
  if (wd.rest.size) {
    const out = runDays.filter((d) => !wd.rest.has(d));
    for (const d of runDays.filter((x) => wd.rest.has(x))) {
      const free = [1, -1, 2, -2, 3, -3].map((k) => d + k).find((x) => x >= 0 && x <= 6 && !out.includes(x) && !wd.rest.has(x) && !runDays.includes(x));
      if (free != null) out.push(free);
    }
    runDays = out.sort((a, b) => a - b);
    flexDays = flexDays.filter((d) => !wd.rest.has(d) && !runDays.includes(d));
  }
  const slots: WeekLayout["slots"] = Array.from({ length: 7 }, () => ({ kind: "walk" as DayKind, flex: false }));
  for (const d of runDays) slots[d] = { kind: "easy", flex: false };
  for (const d of flexDays) slots[d] = { kind: "easy", flex: true };
  // Long run: Saturday when it's a run day, else the last core run day.
  let longDay: number | null = null;
  if (week.long && runDays.length >= 2) {
    const open = runDays.filter((d) => !wd.avoid.has(d));
    longDay = open.includes(5) ? 5 : open.length ? open[open.length - 1] : null;
    if (longDay != null) slots[longDay] = { kind: "long", flex: false };
  }
  const H = week.hard;
  if (H > 0) {
    const candidates = runDays.filter((d) => d !== longDay && !wd.avoid.has(d));
    const combos = combinations(candidates, Math.min(H, candidates.length));
    let best: number[] | null = null;
    let bestScore = -Infinity;
    for (const c of combos) {
      const set = new Set(c);
      // HARD: no two hard days in a row, Sunday→Monday included.
      if (c.some((d) => set.has((d + 1) % 7))) continue;
      let score = 0;
      for (const d of c) {
        if (longDay != null && Math.abs(d - longDay) === 1) score -= 3; // hard next to long: avoid
        if (flexDays.includes((d + 1) % 7) || slots[(d + 1) % 7].kind === "walk") score += 1; // recovery after
      }
      const gaps = c.map((d, i) => ((c[(i + 1) % c.length] - d + 7) % 7) || 7);
      score += Math.min(...gaps) * 0.5 - c[0] * 0.01;
      if (score > bestScore) {
        bestScore = score;
        best = c;
      }
    }
    const kinds = hardKindsFor(s.goals, best?.length ?? 0, week.phase, week.index ?? 0);
    (best ?? []).forEach((d, i) => (slots[d] = { kind: kinds[i], flex: false }));
  }
  return { slots };
}

function combinations<T>(xs: T[], k: number): T[][] {
  if (k <= 0) return [[]];
  if (xs.length < k) return [];
  const out: T[][] = [];
  const rec = (i: number, acc: T[]) => {
    if (acc.length === k) return void out.push([...acc]);
    for (let j = i; j < xs.length; j++) rec(j + 1, [...acc, xs[j]]);
  };
  rec(0, []);
  return out;
}

/**
 * Rule 1/23: pyramidal (threshold) in base/build, polarized (intervals) near
 * the race. Audit #4: with ONE hard session a week, rolling/build weeks
 * alternate tempo and intervals (so a runner never goes months without VO2
 * work: Muñoz 2014, Filipas 2022); with two or more and a SHORTER secondary
 * goal, one of them is always intervals (that goal's session).
 */
export function hardKindsFor(goals: Goal[], n: number, phase: Phase, weekIndex = 0): DayKind[] {
  const focus = focusOf(goals);
  const shortFocus = focus === "mile" || focus === "5k" || focus === "calories";
  let order: DayKind[];
  if (phase === "base" || phase === "build") order = shortFocus ? ["tempo", "intervals", "tempo"] : ["tempo", "tempo", "intervals"];
  else if (phase === "peak" || phase === "taper" || phase === "race") order = ["intervals", "tempo", "intervals"];
  else order = shortFocus ? ["intervals", "tempo", "intervals"] : ["tempo", "intervals", "tempo"];
  if (phase === "build" && shortFocus) order = ["intervals", "tempo", "tempo"];
  let kinds = order.slice(0, n);
  if (n === 1 && (phase === "rolling" || phase === "build" || phase === "cutback") && weekIndex % 2 === 1) kinds = [kinds[0] === "tempo" ? "intervals" : "tempo"];
  const sec = secondaryGoal(goals);
  const secMi = sec && sec.type === "distance_time" ? goalDistanceMi(sec) : null;
  if (n >= 2 && secMi != null && secMi < (focusDistanceMi(goals) || 0) && !kinds.includes("intervals")) kinds[n - 1] = "intervals";
  return kinds;
}

// ─── Spike guard (rule 6, HARD) ───────────────────────────────────────────

export interface RunHistoryItem {
  local_date: string;
  distance_mi: number;
}
export const SPIKE_FACTOR = 1.1;
export const SPIKE_FLOOR_MI = 1.1;
/**
 * The longest run allowed on `date`: 10% over the longest run of the 30 days
 * before it (actual runs, plus planned runs between today and `date`, which
 * the plan assumes done). Floor 1.1 mi so the streak mile is always allowed.
 */
export function spikeLimit(date: string, history: RunHistoryItem[]): number {
  const from = addDays(date, -30);
  let ref = 0;
  for (const h of history) if (h.local_date >= from && h.local_date < date) ref = Math.max(ref, h.distance_mi);
  return round2(Math.max(SPIKE_FLOOR_MI, ref * SPIKE_FACTOR));
}

// ─── Week generation ──────────────────────────────────────────────────────

export interface GenContext {
  settings: PlanSettings;
  profile: FitnessProfile | null;
  paces: Paces;
  hr: HrBands;
}

export function buildContextFor(g: Pick<GenContext, "settings" | "paces" | "hr">): BuildContext {
  const focus = focusOf(g.settings.goals);
  const prim = primaryGoal(g.settings.goals);
  const race = prim.type === "distance_time" && prim.target_s ? prim : null;
  const d = race ? goalDistanceMi(race) : null;
  return { paces: g.paces, hr: g.hr, focus, race_pace_s: race && d ? Math.round(race.target_s! / d) : null };
}

const TEMPO_MAX: Record<string, number> = { mile: 2, "5k": 3, "10k": 4, half: 6, marathon: 8, custom: 4, calories: 2 };

/**
 * Hard-session sizes for a week of `V` miles (rule 4 caps; difficulty scales
 * the share: `VOLUME_KNOBS`). Same session count at every difficulty.
 */
export function sessionSizes(V: number, focus: GoalDistance | "calories", difficulty: Difficulty, phase: Phase): { tempo_work_mi: number; rep_mi: number; reps: number } {
  const k = VOLUME_KNOBS[difficulty];
  const taper = phase === "taper" || phase === "race";
  const tempoWork = round025(clamp(Math.floor(V * k.tempo * 4 + 1e-9) / 4, 0.5, TEMPO_MAX[focus] ?? 3) * (taper ? 0.75 : 1));
  const iv = intervalSize(V, focus, difficulty);
  return { tempo_work_mi: tempoWork, rep_mi: iv.rep_mi, reps: Math.max(2, iv.reps - (taper ? 1 : 0)) };
}

/** Rep lengths offered, shortest first (400m, 600m, 800m, 1K, 1 mi). */
export const REP_CHOICES = [0.25, 0.37, 0.5, 0.62, 1] as const;
/**
 * VO2 intervals sized to the week (audit #12): total I work ≤ the
 * difficulty's VO2 share of V (≤ 8%, Daniels; at least 1 mi), as 4–6 reps of the
 * LONGEST rep that fits (reps of ~2–5 min: Daniels; Buchheit & Laursen
 * 2013), never longer than the goal allows (mile 600m, 5K 1K, longer 1 mi).
 * A week too small for 4 × 400m gets 2–3 of them.
 */
export function intervalSize(V: number, focus: GoalDistance | "calories", difficulty: Difficulty): { rep_mi: number; reps: number } {
  // Sized to the share itself; the validator allows +0.25 mi of slack on top.
  const cap = Math.max(1, V * Math.min(0.08, VOLUME_KNOBS[difficulty].vo2));
  const maxRep = focus === "mile" ? 0.37 : focus === "5k" || focus === "calories" ? 0.62 : 1;
  const fits = REP_CHOICES.filter((r) => r <= maxRep && 4 * r <= cap + 1e-9);
  if (!fits.length) return { rep_mi: 0.25, reps: clamp(Math.floor(cap / 0.25 + 1e-9), 2, 3) };
  const rep = fits[fits.length - 1];
  return { rep_mi: rep, reps: clamp(Math.floor(cap / rep + 1e-9), 4, 6) };
}

/** The secondary goal's one speed session (spec §2.1): shorter race → its intervals; longer race → a tempo. */
function secondarySession(sec: Goal, primaryMi: number, V: number, difficulty: Difficulty, phase: Phase, wuMi: number): DaySpec | null {
  if (sec.type !== "distance_time") return null;
  const d = goalDistanceMi(sec) ?? 3.1;
  const sz = sessionSizes(V, sec.distance!, difficulty, phase);
  if (d < primaryMi) return { kind: "intervals", reps: sz.reps, rep_mi: sz.rep_mi, for_goal: "secondary", note: `Speed for your ${DISTANCE_LABEL[sec.distance!]} goal. Easy days stay easy so this one can be fast.` };
  return { kind: "tempo", work_mi: sz.tempo_work_mi, distance_mi: round2(sz.tempo_work_mi + 2 * wuMi * 0.75), for_goal: "secondary", note: `Tempo for your ${DISTANCE_LABEL[sec.distance!]} goal: comfortably hard in the middle, easy on both ends.` };
}

/**
 * Generate plan days for [from, to]. `history` = actual runs before `today`
 * (spike guard reference). Pure and deterministic.
 */
/** A hard effort old enough that its pace is a guess (rule 17: efforts from the last 6–8 weeks). */
const TEST_STALE_DAYS = 56;
/**
 * Whether a new plan's first weeks need a time trial, and which (Dec 2 2026,
 * David: "include time trials if necessary to fill gaps in the plan"). The
 * phone's `calibration_needed` (thin history) wins. Otherwise the server
 * checks the evidence its paces and estimates use, the hard 5K+ efforts
 * (`all_out !== false`): none at all, the freshest one older than 8 weeks, or
 * two that disagree by more than 3 VDOT points once aged. A 5K for an
 * intermediate or experienced runner, else a mile + talk test.
 */
export function testNeededFor(p: FitnessProfile | null): { kind: NonNullable<FitnessProfile["calibration_kind"]>; reason: string } | null {
  if (!p) return null;
  const level = p.experience ?? null;
  const fallbackKind = level === "intermediate" || level === "experienced" ? "5k" : "mile_tt_talk_test";
  if (p.calibration_needed) return { kind: p.calibration_kind ?? fallbackKind, reason: "thin_history" };
  const hard = (p.best_efforts ?? []).filter((e) => (effortMi(e) ?? 0) > SPEED_EFFORT_MAX_MI && e.all_out !== false);
  if (!hard.length) return (p.lifetime_runs ?? 0) > 0 ? { kind: fallbackKind, reason: "no_hard_effort" } : null;
  const asOf = p.as_of ?? null;
  const ages = hard.map((e) => (asOf && e.date ? dayDiff(e.date, asOf) : 0));
  if (Math.min(...ages) > TEST_STALE_DAYS) return { kind: fallbackKind, reason: "stale" };
  const vs = hard.map((e) => decayedVdot(e, asOf)).filter((x): x is number => x != null);
  if (vs.length >= 2 && Math.max(...vs) - Math.min(...vs) > 3) return { kind: fallbackKind, reason: "conflicting" };
  return null;
}

/** An easy day's share of the week's long run: titled medium-long from 60%, never above 75%. */
export const MEDIUM_LONG_MIN = 0.6;
export const MEDIUM_LONG_MAX = 0.75;
/** Any other easy day: at most half the long run. */
export const EASY_MAX = 0.5;

/**
 * The week's long run before the spike guard: its share of V, never below
 * 70% of the longest run of the last 30 days, capped by time
 * (`longRunCapS`) and by 40% of the week; a cutback week's is ≤ 33%.
 * ONE formula for the generator and the goal estimate's date
 * (`planLongRunWeeks`), so the estimate can't promise a long run the plan
 * never schedules.
 */
export function longRunMiFor(g: GenContext, focus: GoalDistance | "calories", V: number, cutback: boolean): number {
  const s = g.settings;
  const longCapMi = longRunCapS(focus, s.difficulty) / easyMid(g.paces);
  const longShare = (focus === "mile" || focus === "5k" ? 0.25 : 0.3) * VOLUME_KNOBS[s.difficulty].long;
  const recentLongest = g.profile?.longest_run_30d_mi ?? 0;
  const target = s.long_target_mi != null ? s.long_target_mi : Math.max(V * longShare, recentLongest * 0.7);
  let long = Math.max(2, round025(Math.min(target, longCapMi, Math.max(2, V * 0.4))));
  if (cutback) long = Math.max(2, round025(Math.min(long, V * 0.33)));
  return long;
}

/**
 * Whole weeks from `today` until the plan's own long run first reaches
 * `needMi` (null if not within a year). Walks the same weeks and long-run
 * formula the generator uses, with the 10% single-run spike guard against
 * the previous 4 weeks' long runs. The goal estimate's distance date comes
 * from this (Dec 2 2026: it said Feb 10 for an 11 mi long run the plan only
 * scheduled for Mar 13).
 */
export function planLongRunWeeks(g: GenContext, today: string, needMi: number): number | null {
  const s = g.settings;
  const focus = focusOf(s.goals);
  const weeks = planWeeks(s, g.profile, g.paces, 52);
  const w0 = Math.max(0, Math.floor(dayDiff(weekStart(s.start_date), weekStart(today)) / 7));
  const longs: number[] = [];
  for (let i = 0; i < weeks.length; i++) {
    const wk = weeks[i];
    if (!wk.long) { longs.push(0); continue; }
    const recent = [...longs.slice(-4), ...(i < 4 ? [g.profile?.longest_run_30d_mi ?? 0] : [])];
    const limit = Math.max(MIN_RUN_MI, ...recent) * SPIKE_FACTOR;
    const long = Math.min(longRunMiFor(g, focus, wk.volume_mi, wk.cutback), Math.floor(limit * 4) / 4);
    longs.push(long);
    if (i >= w0 && long >= needMi - 0.05) return i - w0;
  }
  return null;
}

export function generateDays(
  g: GenContext,
  from: string,
  to: string,
  history: RunHistoryItem[],
): { local_date: string; day: Day }[] {
  const s = g.settings;
  const bctx = buildContextFor(g);
  const monday0 = weekStart(s.start_date);
  const lastW = Math.floor(dayDiff(monday0, weekStart(to)) / 7);
  const weeks = planWeeks(s, g.profile, g.paces, lastW + 1);
  const hist = [...history];
  const out: { local_date: string; day: Day }[] = [];
  const pf = s.pace_factor ?? 1;
  const prim = primaryGoal(s.goals);
  const raceGoal = prim.type === "distance_time" ? prim : null;
  for (const wk of weeks) {
    const days = generateWeek(g, wk, bctx, hist, pf, raceGoal ?? null, from);
    for (const d of days) {
      if (d.local_date >= from && d.local_date <= to && d.local_date >= s.start_date) out.push(d);
    }
  }
  return out;
}

function generateWeek(
  g: GenContext,
  wk: WeekInfo,
  bctx: BuildContext,
  hist: RunHistoryItem[],
  pf: number,
  raceGoal: Goal | null,
  histFrom: string,
): { local_date: string; day: Day }[] {
  const s = g.settings;
  const lay = layoutWeek(s, wk);
  const busy = scheduleWeekdays(s.schedule).busy;
  const busyCap = busyCapMi(g.paces);
  const V = wk.volume_mi;
  const focus = bctx.focus;
  const meta = (i: number) => ({ phase: wk.phase, week_index: wk.index, flex: lay.slots[i].flex });
  const specs: (DaySpec | null)[] = Array(7).fill(null);
  const wuMi = V >= 15 ? 1 : 0.75;
  // Hard sessions (rule 4 caps; difficulty scales their size).
  const sz = sessionSizes(V, focus, s.difficulty, wk.phase);
  for (let i = 0; i < 7; i++) {
    const k = lay.slots[i].kind;
    if (k === "tempo") {
      specs[i] = { kind: "tempo", work_mi: sz.tempo_work_mi, distance_mi: round2(sz.tempo_work_mi + 2 * wuMi * 0.75) };
    } else if (k === "intervals") {
      specs[i] = { kind: "intervals", reps: sz.reps, rep_mi: sz.rep_mi };
    }
  }
  // Secondary goal: one of the week's hard sessions (≥ 2 hard), else strides on an easy day (below).
  const sec = secondaryGoal(s.goals);
  const secOn = sec && sec.type === "distance_time" && wk.phase !== "taper" && wk.phase !== "race";
  let secStrides = false;
  if (secOn) {
    const hardIdx = specs.map((x, i) => (x && isHard(x.kind) ? i : -1)).filter((i) => i >= 0);
    const ss = secondarySession(sec!, focusDistanceMi(s.goals) || 3.1, V, s.difficulty, wk.phase, wuMi);
    if (hardIdx.length >= 2 && ss) {
      const at = hardIdx.find((i) => specs[i]!.kind === ss.kind) ?? hardIdx[hardIdx.length - 1];
      specs[at] = ss;
    } else secStrides = true;
  }
  let hardTotal = 0;
  for (let i = 0; i < 7; i++) if (specs[i]) hardTotal += buildDay(specs[i]!, bctx).distance_mi;
  const runSlots = lay.slots.map((x, i) => (x.kind !== "walk" ? i : -1)).filter((i) => i >= 0);
  const longIdx = lay.slots.findIndex((x) => x.kind === "long");
  const easyIdx = runSlots.filter((i) => lay.slots[i].kind === "easy");
  const flexIdx = easyIdx.filter((i) => lay.slots[i].flex);
  const coreEasy = easyIdx.filter((i) => !lay.slots[i].flex);
  // Recovery: a core easy day right after a hard one (audit #18).
  const recoveryIdx = new Set(coreEasy.filter((i) => i > 0 && specs[i - 1] && isHard(specs[i - 1]!.kind)));
  // Long run FIRST (audit #1): its share of V, never below 70% of the
  // longest run of the last 30 days (keeps the long run the runner already
  // does; Frandsen 2025: risk tracks single-run spikes vs the 30-day
  // longest), capped by time (`longRunCapS`) and by 40% of the week.
  // The flex day counts 0: it's optional.
  // Under the single-run spike limit up front (the build loop below would
  // shrink it anyway), so the easy days' 75% cap reads the real long run.
  const long = longIdx >= 0
    ? Math.max(2, Math.min(longRunMiFor(g, focus, V, wk.cutback), Math.floor(spikeLimit(addDays(wk.monday, longIdx), hist) * 4) / 4))
    : 0;
  // Easy days: at least max(1.5 mi, 20 min) when the week can afford it
  // (a 1-mile day is a streak mile, not training); recovery days get the
  // minimum, the rest share what's left.
  const minEasy = Math.max(1.5, round025(1200 / easyMid(g.paces)));
  let remaining = V - hardTotal - long;
  const nCore = coreEasy.length;
  const affordable = nCore > 0 && remaining >= nCore * minEasy;
  const easyMin = affordable ? minEasy : MIN_RUN_MI;
  const recoveryMi = Math.max(MIN_RUN_MI, Math.min(easyMin, nCore ? remaining / nCore : easyMin));
  const nRecovery = [...recoveryIdx].length;
  const nNormal = nCore - nRecovery;
  const rawPerEasy = nNormal > 0 ? Math.max(easyMin, round025((remaining - nRecovery * recoveryMi) / nNormal)) : 0;
  // An easy day is never more than 75% of the long run (a medium-long run's
  // ceiling; Pfitzinger: 60-75%). It used to be the long run minus 0.5 mi, so
  // with one regular easy day a week it soaked up the whole week's growth
  // (David's Feb 10: easy 7.6 mi beside an 8.75 mi long run, Dec 2 2026).
  // What the cap leaves goes to the recovery days, each up to 40% of the
  // long run; anything left after that is not run.
  // ONE medium-long day a week (Pfitzinger), midweek, never the day after
  // or before the long run; the other easy days stay general aerobic, at
  // most half the long run.
  const mlCap = longIdx >= 0 ? Math.max(MIN_RUN_MI, round025(long * MEDIUM_LONG_MAX)) : Infinity;
  const easyCap = longIdx >= 0 ? Math.max(easyMin, round025(long * EASY_MAX)) : Infinity;
  const normalIdx = coreEasy.filter((i) => !recoveryIdx.has(i));
  const nextToLong = (i: number) => longIdx >= 0 && (i === (longIdx + 1) % 7 || i === (longIdx + 6) % 7);
  const mlDay = (busy.size ? normalIdx.find((i) => !nextToLong(i) && !busy.has(i)) ?? normalIdx.find((i) => !busy.has(i)) : undefined) ?? normalIdx.find((i) => !nextToLong(i)) ?? normalIdx[0] ?? -1;
  // A busy weekday's easy run: at most 30 minutes (`busyCapMi`).
  const dayCap = (i: number) => Math.min(i === mlDay ? mlCap : easyCap, busy.has(i) ? busyCap : Infinity);
  const budget = nNormal > 0 ? rawPerEasy * nNormal : 0;
  const share = new Map<number, number>();
  for (const i of normalIdx) share.set(i, Math.max(easyMin, Math.min(rawPerEasy, dayCap(i))));
  let left = budget - [...share.values()].reduce((a, b) => a + b, 0);
  if (left >= 0.25 && mlDay >= 0) {
    const add = Math.floor(Math.min(left, mlCap - (share.get(mlDay) ?? 0)) * 4) / 4;
    if (add > 0) { share.set(mlDay, (share.get(mlDay) ?? 0) + add); left -= add; }
  }
  const overflow = Math.max(0, left);
  const recoveryCap = longIdx >= 0 ? Math.max(recoveryMi, round025(long * 0.4)) : recoveryMi;
  const recoveryFinal = nRecovery > 0 ? Math.min(recoveryCap, round025(recoveryMi + overflow / nRecovery)) : recoveryMi;
  // Strides (Daniels phase I): difficulty 3+ puts them on 2 easy days (6 reps),
  // 2 on 1 day (4 reps); a new runner's strides-only weeks too; the
  // secondary goal's strides when it gets no hard session.
  const nStrides = Math.max(wk.hard === 0 && s.difficulty >= 2 ? 1 : 0, secStrides ? 1 : 0, wk.cutback ? Math.min(1, VOLUME_KNOBS[s.difficulty].strides) : VOLUME_KNOBS[s.difficulty].strides);
  const strideDays = coreEasy.filter((i) => !recoveryIdx.has(i) && !busy.has(i)).slice(0, nStrides);
  const strideReps = s.difficulty >= 3 ? 6 : 4;
  // Strides (and their walk-backs) are part of the day's miles, not on top.
  const strideExtra = round2(buildDay({ kind: "easy", distance_mi: 2, strides: true, stride_reps: strideReps }, bctx).distance_mi - 2);
  for (const i of easyIdx) {
    const flex = lay.slots[i].flex;
    const rec = recoveryIdx.has(i);
    const st = !flex && strideDays.includes(i);
    const total = Math.min(flex ? MIN_RUN_MI : rec ? round025(recoveryFinal) : round025(share.get(i) ?? easyMin), busy.has(i) ? busyCap : Infinity);
    const d = st ? Math.max(MIN_RUN_MI, round025(total - strideExtra)) : total;
    const mediumLong = !flex && !rec && long > 0 && total >= 4 && total >= long * MEDIUM_LONG_MIN;
    specs[i] = {
      kind: "easy",
      distance_mi: d,
      strides: st,
      ...(mediumLong ? { medium_long: true } : {}),
      ...(st ? { stride_reps: strideReps } : {}),
      ...(rec ? { recovery: true } : {}),
      ...(st && secStrides ? { for_goal: "secondary" as const } : {}),
    };
  }
  if (longIdx >= 0) specs[longIdx] = { kind: "long", distance_mi: long };
  // Calibration (rule 18): a time trial in week 1 when what the plan knows
  // has a gap (`testNeededFor`), on the week's first hard day (a hard day
  // swapped for a test keeps the week's load and the no-back-to-back rule);
  // week 2 when the plan starts after week 1's hard days. Without hard days
  // (a new runner), the first run day, as before.
  const test = wk.index <= 1 ? testNeededFor(g.profile) : null;
  const hardFrom = (monday: string) => lay.slots.findIndex((x, i) => isHard(x.kind) && addDays(monday, i) >= s.start_date);
  const testSlot = !test ? -1
    : wk.index === 0 ? (hardFrom(wk.monday) >= 0 ? hardFrom(wk.monday) : lay.slots.some((x) => isHard(x.kind)) ? -1 : runSlots.find((i) => addDays(wk.monday, i) >= s.start_date) ?? -1)
    : hardFrom(addDays(wk.monday, -7)) < 0 && lay.slots.some((x) => isHard(x.kind)) ? hardFrom(wk.monday) : -1;
  if (test && testSlot >= 0) {
    const first = testSlot;
    {
      const ck = test.kind;
      specs[first] =
        ck === "lthr_30min"
          ? { kind: "calibration", rep_s: 1800, note: "30-minute test: run 30 minutes as hard as you can hold evenly." }
          : { kind: "calibration", distance_mi: ck === "3k" ? 1.86 : ck === "5k" ? 3.11 : 1 };
      const next = runSlots.find((i) => i > first && specs[i]?.kind === "easy");
      if (ck === "mile_tt_talk_test" && next != null)
        specs[next] = { kind: "easy", distance_mi: Math.min(2, specs[next]!.distance_mi ?? 2), note: "Talk-test run: easy enough to talk in full sentences. If speech gets unsure, slow down." };
    }
  }
  // Retest (rule 1: just improve retests every 6–8 weeks) in the cutback week.
  if (wk.retest) {
    const hi = lay.slots.findIndex((x) => isHard(x.kind));
    if (hi >= 0) specs[hi] = { kind: "race", test: true, distance_mi: focus === "mile" ? 1 : 3.11, note: "Retest: a hard, even effort. It updates your paces." };
  }
  // Race week: the race on target_date, shakeouts around it.
  if (wk.phase === "race" && s.target_date && raceGoal) {
    const ri = weekdayIndex(s.target_date);
    const dist = goalDistanceMi(raceGoal) ?? 3.11;
    for (let i = 0; i < 7; i++) {
      if (i === ri) specs[i] = { kind: "race", distance_mi: round2(dist) };
      else if (i > ri) specs[i] = { kind: "walk" };
      else if (i === ri - 1 && specs[i] && specs[i]!.kind !== "walk") specs[i] = { kind: "easy", distance_mi: Math.min(2, Math.max(1, specs[i]!.distance_mi ?? 1)), strides: true, note: "Shakeout: easy, a few strides, legs up after." };
      else if (i === ri - 2 && specs[i] && isHard(specs[i]!.kind)) specs[i] = { kind: "easy", distance_mi: specs[i]!.distance_mi ?? 2 };
    }
  }
  // Build + spike guard, in date order.
  const out: { local_date: string; day: Day }[] = [];
  for (let i = 0; i < 7; i++) {
    const date = addDays(wk.monday, i);
    let spec = specs[i] ?? { kind: "walk" as DayKind };
    if (pf !== 1 && spec.kind !== "walk" && spec.kind !== "race") spec = { ...spec, pace_factor: clamp(pf, 0.85, 1.15) };
    let day = buildDay(spec, bctx, meta(i));
    if (day.kind !== "walk" && (day.kind !== "race" || spec.test)) {
      const limit = spikeLimit(date, hist);
      if (day.distance_mi > limit) day = day.kind === "race" ? buildDay({ ...spec, distance_mi: 1 }, bctx, meta(i)) : shrinkTo(day, limit, bctx);
    }
    if (wk.cutback && day.kind !== "walk" && !day.note?.startsWith("Retest")) day = { ...day, note: day.note ? `${day.note} Lighter week on purpose.` : "Lighter week on purpose." };
    out.push({ local_date: date, day });
    // Generated days before `from` are history the caller already supplied (actual runs).
    if (day.kind !== "walk" && date >= histFrom) hist.push({ local_date: date, distance_mi: day.distance_mi });
  }
  // Shortfall (audit PB-6): miles the spike guard or rounding cut go back on
  // the regular easy days (never recovery, flex or the long run), each up to
  // its own spike limit and 0.5 mi under the long run.
  const delivered = out.reduce((a, d) => a + (d.day.kind === "walk" ? 0 : d.day.distance_mi), 0) - flexIdx.length * MIN_RUN_MI;
  let deficit = round025(V - delivered);
  if (deficit >= 0.25 && !wk.cutback && wk.phase !== "taper" && wk.phase !== "race") {
    for (let i = 0; i < 7 && deficit >= 0.25; i++) {
      const o = out[i];
      if (o.day.kind !== "easy" || o.day.flex || o.day.spec.recovery) continue;
      const others = hist.filter((h) => h.local_date !== o.local_date);
      const room = Math.min(spikeLimit(o.local_date, others) - o.day.distance_mi, dayCap(i) - o.day.distance_mi);
      const add = Math.floor(Math.min(room, deficit) * 4 + 1e-9) / 4;
      if (add < 0.25) continue;
      const grown = round2((o.day.spec.distance_mi ?? o.day.distance_mi) + add);
      const ml = long > 0 && o.day.distance_mi + add >= 4 && o.day.distance_mi + add >= long * MEDIUM_LONG_MIN;
      const next = buildDay({ ...o.day.spec, distance_mi: grown, ...(ml ? { medium_long: true } : {}) }, bctx, meta(i));
      out[i] = { local_date: o.local_date, day: { ...next, note: o.day.note } };
      const h = hist.find((x) => x.local_date === o.local_date);
      if (h) h.distance_mi = next.distance_mi;
      deficit = round025(deficit - add);
    }
  }
  return out;
}

/**
 * Fit a day under `limit` miles: easy/long shorten; a hard session first
 * loses warm-up / cool-down (to the day's total), then reps or tempo work,
 * keeping at least 2 reps (audit PB-7).
 */
export function shrinkTo(day: Day, limit: number, ctx: BuildContext): Day {
  const meta = { phase: day.phase, week_index: day.week_index, flex: day.flex };
  let spec = { ...day.spec };
  let trimmedEnds = false;
  for (let guard = 0; guard < 40; guard++) {
    const d = buildDay(spec, ctx, meta);
    if (d.distance_mi <= limit + 1e-9) return { ...d, note: day.note };
    if (spec.kind === "easy" || spec.kind === "long") {
      // Strides add distance on top of the steady part: take the overage off the steady part.
      const next = Math.max(MIN_RUN_MI, Math.floor(((spec.distance_mi ?? d.distance_mi) - (d.distance_mi - limit)) * 4 - 1e-9) / 4);
      if (next === spec.distance_mi) spec = { ...spec, strides: false };
      else spec = { ...spec, distance_mi: next };
    }
    else if ((spec.kind === "intervals" || spec.kind === "tempo") && !trimmedEnds) {
      trimmedEnds = true;
      spec = { ...spec, distance_mi: Math.floor(limit * 4 + 1e-9) / 4 };
    }
    else if (spec.kind === "intervals" && (spec.reps ?? 0) > 2) spec = { ...spec, reps: (spec.reps ?? 3) - 1 };
    else if (spec.kind === "tempo" && (spec.work_mi ?? 1) > 0.5) spec = { ...spec, work_mi: (spec.work_mi ?? 1) - 0.25, distance_mi: Math.max(1, (spec.distance_mi ?? 2) - 0.25) };
    else if (spec.kind === "calibration") return d;
    else return buildDay({ kind: "easy", distance_mi: Math.max(MIN_RUN_MI, Math.floor(limit * 4) / 4) }, ctx, meta);
  }
  return buildDay(spec, ctx, meta);
}

// ─── Validator: HARD rules + conventions ──────────────────────────────────

export interface Violation {
  rule: "spike_guard" | "no_back_to_back_hard";
  local_date: string;
  message: string;
  limit_mi?: number;
}
export interface Deviation {
  rule: string;
  local_date?: string;
  message: string;
}
export interface Checks {
  week_mi_before: number;
  week_mi_after: number;
  hard_rules_passed: string[];
  deviations: Deviation[];
  deviation_reason: string | null;
  text: string;
}
export interface ValidationContext {
  today: string;
  /** Current plan days (as the user sees them), by date. */
  days: Map<string, Day>;
  /** Actual runs (counted running workouts) before today. */
  actual: RunHistoryItem[];
  /** When known: the plan's settings and profile (hard-count, ramp and long-run checks scale with them). */
  settings?: PlanSettings;
  profile?: FitnessProfile | null;
}
export interface ProposedChange {
  local_date: string;
  after: Day;
}

const weekTotal = (days: Map<string, Day>, monday: string) =>
  round2(dateRange(monday, addDays(monday, 6)).reduce((a, d) => a + (days.get(d)?.distance_mi ?? 0), 0));

function historyFor(ctx: ValidationContext, days: Map<string, Day>): RunHistoryItem[] {
  const h = ctx.actual.filter((r) => r.local_date < ctx.today);
  for (const [d, day] of days) if (d >= ctx.today && day.kind !== "walk") h.push({ local_date: d, distance_mi: day.distance_mi });
  return h;
}

function violationsIn(ctx: ValidationContext, days: Map<string, Day>, dates: Iterable<string>): Violation[] {
  const hist = historyFor(ctx, days);
  const out: Violation[] = [];
  for (const date of dates) {
    const day = days.get(date);
    if (!day || day.kind === "walk") continue;
    if (day.kind !== "race" || day.spec?.test) {
      const limit = spikeLimit(date, hist);
      if (day.distance_mi > limit + 1e-6)
        out.push({ rule: "spike_guard", local_date: date, limit_mi: limit, message: `${weekdayName(date)} ${fmtMi(day.distance_mi)} mi is more than 10% over the longest run of the past 30 days (limit ${fmtMi(limit)} mi).` });
    }
    if (day.is_hard) {
      // Always HARD (audit #13): no week size makes back-to-back hard days a plan.
      for (const nb of [addDays(date, -1), addDays(date, 1)]) {
        if (days.get(nb)?.is_hard)
          out.push({ rule: "no_back_to_back_hard", local_date: date, message: `${weekdayName(date)} and ${weekdayName(nb)} would be hard days in a row.` });
      }
    }
  }
  return out;
}
const vkey = (v: Violation) => `${v.rule}|${v.local_date}`;

/** Miles of VO2 (interval/stride reps), threshold (tempo work) and race/test work in a set of days. */
export function qualityMiles(days: Day[]): { vo2: number; threshold: number; race: number } {
  let vo2 = 0, threshold = 0, race = 0;
  for (const d of days) {
    for (const sgm of d.segments) {
      if (sgm.kind !== "work") continue;
      const mi = sgm.distance_mi ?? (sgm.duration_s != null && sgm.target_pace_s ? sgm.duration_s / sgm.target_pace_s : 0);
      if (d.kind === "intervals") vo2 += mi;
      else if (d.kind === "tempo") threshold += mi;
      else if (d.kind === "race" || d.kind === "calibration") race += mi;
    }
  }
  return { vo2: round2(vo2), threshold: round2(threshold), race: round2(race) };
}

function deviationsIn(ctx: ValidationContext, after: Map<string, Day>, changes: ProposedChange[]): Deviation[] {
  const deviations: Deviation[] = [];
  const changed = changes.map((c) => c.local_date).sort();
  const weeks = [...new Set(changed.map(weekStart))];
  for (const monday of weeks) {
    const b = weekTotal(ctx.days, monday);
    const a = weekTotal(after, monday);
    const prevMonday = addDays(monday, -7);
    const prev = Math.max(
      weekTotal(ctx.days, prevMonday),
      round2(ctx.actual.filter((r) => r.local_date >= prevMonday && r.local_date < monday).reduce((x, r) => x + r.distance_mi, 0)),
    );
    const diff = ctx.settings?.difficulty ?? 3;
    if (a > b + 0.01 && prev > 0) {
      // Ramp threshold scales with the plan's difficulty (audit #33).
      const allowed = prev + rampStep(prev, diff, ctx.settings?.growth_mi ?? null);
      if (a > prev * 1.3 + 0.01) deviations.push({ rule: "ramp_30", local_date: monday, message: `Week goes ${fmtMi(prev)} → ${fmtMi(a)} mi, over +30%.` });
      else if (a > allowed + 0.5) deviations.push({ rule: "ramp", local_date: monday, message: `Week goes ${fmtMi(prev)} → ${fmtMi(a)} mi (rule: about +${fmtMi(rampStep(prev, diff, ctx.settings?.growth_mi ?? null))} mi this week).` });
    }
    const wkDays = dateRange(monday, addDays(monday, 6)).map((d) => after.get(d)).filter((d): d is Day => d != null);
    const longs = wkDays.filter((d) => d.kind === "long");
    const focus = ctx.settings ? focusOf(ctx.settings.goals) : null;
    const shareCap = focus === "mile" || focus === "5k" ? 0.3 : 0.4;
    for (const l of longs) if (a > 0 && l.distance_mi > 3 && l.distance_mi > a * shareCap + 0.01) deviations.push({ rule: "long_run_share", local_date: monday, message: `Long run ${fmtMi(l.distance_mi)} mi is over ${Math.round(shareCap * 100)}% of the week.` });
    // Quality caps (rule 4) and the easy share (rule 3), audit #13.
    if (a > 0) {
      const q = qualityMiles(wkDays);
      if (q.vo2 > a * 0.08 + 0.25 + 1e-6) deviations.push({ rule: "quality_cap", local_date: monday, message: `Interval work ${fmtMi(q.vo2)} mi is over 8% of the week.` });
      if (q.threshold > a * 0.1 + 0.25 + 1e-6) deviations.push({ rule: "quality_cap", local_date: monday, message: `Threshold work ${fmtMi(q.threshold)} mi is over 10% of the week.` });
      if (a >= 6 && (q.vo2 + q.threshold + q.race) / a > 0.25 + 1e-6) deviations.push({ rule: "easy_share", local_date: monday, message: "Less than about 75-80% of the week is easy running." });
    }
    // Hard sessions a week vs what this runner's level and volume allow (rule 3).
    if (ctx.settings) {
      const allowed = hardSessionsFor(ctx.settings.runs_per_week, ctx.profile?.experience ?? null, ctx.settings.goals, { weekly_mi: a || null, override: ctx.settings.hard_sessions ?? null });
      const hard = wkDays.filter((d) => d.is_hard && !(d.kind === "race" && !d.spec?.test)).length;
      const hardBefore = dateRange(monday, addDays(monday, 6)).filter((d) => ctx.days.get(d)?.is_hard).length;
      if (hard > Math.max(allowed, 1) && hard > hardBefore) deviations.push({ rule: "hard_count", local_date: monday, message: `${hard} hard sessions this week; this runner's level and volume allow ${allowed}.` });
    }
    const wk = dateRange(monday, addDays(monday, 6)).map((d) => after.get(d));
    if (wk.some((d) => d?.phase === "taper" || d?.phase === "race") && a > b + 0.01) deviations.push({ rule: "taper", local_date: monday, message: "Adds volume during the taper." });
  }
  for (const c of changes) {
    const b = ctx.days.get(c.local_date);
    const capS = longRunCapS(ctx.settings ? focusOf(ctx.settings.goals) : "5k", ctx.settings?.difficulty ?? 3);
    if (c.after.kind === "long" && c.after.est_duration_s > capS) deviations.push({ rule: "long_run_minutes", local_date: c.local_date, message: `Long run over ${Math.round(capS / 60)} minutes.` });
    if (c.local_date === ctx.today && b && isRun(b.kind) && isRun(c.after.kind)) {
      const dd = b.distance_mi > 0 ? Math.abs(c.after.distance_mi / b.distance_mi - 1) : 0;
      const pfb = b.spec.pace_factor ?? 1, pfa = c.after.spec.pace_factor ?? 1;
      if (dd > 0.1 + 1e-9 || Math.abs(pfa / pfb - 1) > 0.1 + 1e-9 || (!b.is_hard && c.after.is_hard))
        deviations.push({ rule: "today_small_change", local_date: c.local_date, message: "Today's change is bigger than about ±10%." });
    }
    if (c.after.is_hard) {
      const monday = weekStart(c.local_date);
      const hardInWeek = dateRange(monday, addDays(monday, 6)).filter((d) => after.get(d)?.is_hard).length;
      if (hardInWeek > 3) deviations.push({ rule: "hard_cap", local_date: c.local_date, message: `${hardInWeek} hard sessions in one week (rule: cap 3).` });
      for (const nb of [addDays(c.local_date, -1), addDays(c.local_date, 1)]) if (after.get(nb)?.kind === "long") deviations.push({ rule: "hard_next_to_long", local_date: c.local_date, message: "Hard session next to the long run." });
    }
  }
  return deviations;
}

/**
 * Validate a change set against the plan as it stands. HARD violations
 * (spike guard, back-to-back hard days while ≤ 3 hard/week) block the
 * proposal. Convention deviations are allowed with a stated reason.
 */
export function validateChanges(
  ctx: ValidationContext,
  changes: ProposedChange[],
): { ok: boolean; violations: Violation[]; deviations: Deviation[]; checks: Omit<Checks, "deviation_reason"> } {
  const after = new Map(ctx.days);
  for (const c of changes) after.set(c.local_date, c.after);
  const changed = changes.map((c) => c.local_date).sort();
  const first = changed[0] ?? ctx.today;
  const windowDates = dateRange(addDays(first, -1), addDays(changed[changed.length - 1] ?? first, 31)).filter((d) => after.has(d));
  const before = new Set(violationsIn(ctx, ctx.days, windowDates).map(vkey));
  const own = new Set(changed);
  const neighbors = new Set(changed.flatMap((d) => [addDays(d, -1), addDays(d, 1)]));
  const violations = violationsIn(ctx, after, windowDates).filter((v) => own.has(v.local_date) || (!before.has(vkey(v)) && (neighbors.has(v.local_date) || v.rule === "spike_guard")));
  // Dedupe symmetric back-to-back reports.
  const seen = new Set<string>();
  const uniq = violations.filter((v) => (seen.has(vkey(v)) ? false : (seen.add(vkey(v)), true)));

  // Only deviations this change introduces (an existing long-run share etc. isn't the proposal's doing).
  const beforeDevs = new Set(deviationsIn(ctx, ctx.days, changes.map((c) => ({ local_date: c.local_date, after: ctx.days.get(c.local_date) ?? c.after }))).map((d) => `${d.rule}|${d.local_date}`));
  const deviations = deviationsIn(ctx, after, changes).filter((d) => !beforeDevs.has(`${d.rule}|${d.local_date}`));
  const mainWeek = weekStart(first);
  const wb = weekTotal(ctx.days, mainWeek);
  const wa = weekTotal(after, mainWeek);
  const passed = ["spike_guard", "no_back_to_back_hard"].filter((r) => !uniq.some((v) => v.rule === r));
  const text = `Checked: week goes ${fmtMi(wb)} → ${fmtMi(wa)} mi${passed.includes("spike_guard") ? ", no run over the spike limit" : ""}${passed.includes("no_back_to_back_hard") ? ", no two hard days in a row" : ""}.`;
  return { ok: uniq.length === 0, violations: uniq, deviations, checks: { week_mi_before: wb, week_mi_after: wa, hard_rules_passed: passed, deviations, text } };
}

// ─── Completion / status ──────────────────────────────────────────────────

export interface ActualRun {
  workout_id: string;
  local_date: string;
  workout_type: string;
  distance_mi: number;
  duration_s: number;
  moving_s: number | null;
  start_hour?: number | null;
  splits?: { distance_mi: number | null; duration_s: number; pace_s: number | null }[];
}
export type DayStatus = "planned" | "today" | "done" | "partial" | "missed" | "walk_done";
export const DONE_FRACTION = 0.8;
export const MISSED_FRACTION = 0.3;
export function dayStatus(day: Day, date: string, today: string, runs: ActualRun[], anyOnFoot: number): DayStatus {
  const miles = runs.reduce((a, r) => a + r.distance_mi, 0);
  if (day.kind === "walk") return anyOnFoot >= 0.95 ? "walk_done" : date < today ? "missed" : date === today ? "today" : "planned";
  if (miles >= day.distance_mi * DONE_FRACTION) return "done";
  if (date > today) return "planned";
  if (miles >= day.distance_mi * MISSED_FRACTION) return "partial";
  return date === today ? "today" : "missed";
}

// ─── Formula adaptations (every one is a PROPOSAL draft) ──────────────────

export interface ProposalDraft {
  kind: ProposalKind;
  title: string;
  reason: string;
  changes: ProposedChange[];
  goal_impact: { label: string; before_s: number; after_s: number } | null;
  deviation_reason: string | null;
  dedupe_key: string | null;
  plan_patch?: { pace_factor?: number } | null;
}

export interface AdaptContext extends ValidationContext {
  settings: PlanSettings;
  bctx: BuildContext;
  profile: FitnessProfile | null;
  /** Actual counted RUNNING workouts, last ~60 days. */
  runs: ActualRun[];
  /** Graded sessions, last 30 days. */
  grades: GradeRecord[];
  /** Dates (≥ today) already touched by a pending proposal. */
  pendingDates: Set<string>;
  /** Of those, dates touched ONLY by pending pace proposals: safety drafts may take them (they supersede). */
  pacePendingDates?: Set<string>;
}

/** A safety draft (fatigue, overdoing it) is not blocked by an unanswered pace proposal. */
const safetyBlocked = (ctx: AdaptContext, d: string) => ctx.pendingDates.has(d) && !ctx.pacePendingDates?.has(d);

export interface GradeRecord {
  local_date: string;
  kind: DayKind;
  score: number;
  /** null = not enough data to judge time in band. */
  on_target: number | null;
  /** Avg work pace vs target (actual/target − 1; negative = faster). */
  pace_delta: number | null;
  /** Avg HR minus the band's high end (≤ 0 = at or under). */
  hr_delta: number | null;
  /** How sure the run's distance (so its pace) is. `pace_delta` is null when low. */
  distance_confidence: DistanceConfidence;
  /** Hard days: avg work HR minus the band's floor (< 0 = under the band: the rep was easier than meant). */
  hr_low_delta?: number | null;
  /** Easy days: stride pace vs target − 1 (< 0 = quicker than target). */
  stride_delta?: number | null;
  /** Steady running: speed/HR decoupling first vs second half, % (Friel Pa:HR; Maunder 2021). */
  decoupling_pct?: number | null;
  /** Median speed in zone 2 once warmed up, coach-cued minutes excluded (m/s). */
  z2_speed_mps?: number | null;
  /** HR after the warm-up grace. */
  avg_hr_settled?: number | null;
  /** Last rep vs first, % slower (intervals). */
  rep_fade_pct?: number | null;
  /** The runner's post-run RPE (1-10) and the target for this run type (`targetRpe`). */
  rpe?: number | null;
  target_rpe?: number | null;
  /** The day's planned distance (long-run hold). */
  distance_mi?: number | null;
}

/** Contract §5: the RPE each run type is meant to feel like (Foster 2001 session RPE; Seiler 2010 zones). */
export const TARGET_RPE: Record<string, number> = { easy: 3, long: 4, recovery: 2, tempo: 7, intervals: 8, strides: 4, race: 9, calibration: 9 };
export function targetRpe(runType: string | null | undefined): number | null {
  return runType ? TARGET_RPE[runType] ?? null : null;
}

const runsOn = (runs: ActualRun[], d: string) => runs.filter((r) => r.local_date === d);

/** Rule 11 placement test for moving a key session to `d`. */
function canHostKey(ctx: AdaptContext, d: string, days: Map<string, Day>): boolean {
  const cur = days.get(d);
  if (!cur || cur.is_key || cur.kind === "race") return false;
  if (cur.kind === "walk" && ctx.settings.walk_mode === "fixed") return false;
  if (days.get(addDays(d, -1))?.is_key || days.get(addDays(d, 1))?.is_key) return false;
  // ≥ 2 clear days before the next key session.
  for (let i = 1; i <= 2; i++) if (days.get(addDays(d, i))?.is_key) return false;
  return true;
}

/** Rules 10–12: missed runs. Easy → drop (no proposal). Key → move if rule 11 allows. Long → else hold next long. */
export function missedRunProposals(ctx: AdaptContext, lookbackDays = 3): ProposalDraft[] {
  const out: ProposalDraft[] = [];
  const end = addDays(ctx.today, 6 - weekdayIndex(ctx.today));
  for (let back = lookbackDays; back >= 1; back--) {
    const date = addDays(ctx.today, -back);
    const day = ctx.days.get(date);
    if (!day || !day.is_key || day.kind === "race") continue;
    const st = dayStatus(day, date, ctx.today, runsOn(ctx.runs, date), 0);
    if (st !== "missed") continue;
    // Move within the same week, from today on.
    let moved = false;
    if (weekStart(date) === weekStart(ctx.today)) {
      // From tomorrow: proposals for today stay small (spec §5).
      for (const d of dateRange(addDays(ctx.today, 1), end)) {
        if (ctx.pendingDates.has(d) || !canHostKey(ctx, d, ctx.days)) continue;
        const target = ctx.days.get(d)!;
        const after = rebuild({ ...day, phase: target.phase, week_index: target.week_index, flex: false }, {}, ctx.bctx);
        const v = validateChanges(ctx, [{ local_date: d, after }]);
        if (!v.ok) continue;
        out.push({
          kind: "missed_run",
          title: `Move ${day.title} to ${weekdayName(d)}`,
          reason: `You missed ${weekdayName(date)}'s ${day.kind === "long" ? "long run" : "key session"}. ${weekdayName(d)} has easy days around it, so it fits there.`,
          changes: [{ local_date: d, after }],
          goal_impact: null,
          deviation_reason: v.deviations.length ? `Moving a missed ${day.kind} session.` : null,
          dedupe_key: `missed:${date}`,
        });
        moved = true;
        break;
      }
    }
    if (!moved && day.kind === "long") {
      // Rule 12: drop it; the next long run stays at the missed one's length.
      const next = dateRange(addDays(ctx.today, 0), addDays(ctx.today, 13)).find((d) => ctx.days.get(d)?.kind === "long");
      const nl = next ? ctx.days.get(next)! : null;
      if (next && nl && nl.distance_mi > day.distance_mi + 0.01 && !ctx.pendingDates.has(next)) {
        const after = rebuild(nl, { distance_mi: day.distance_mi }, ctx.bctx);
        out.push({
          kind: "missed_run",
          title: `Keep ${weekdayName(next)}'s long run at ${fmtMi(day.distance_mi)} mi`,
          reason: `${weekdayName(date)}'s long run was missed, so the next one holds its length instead of growing.`,
          changes: [{ local_date: next, after }],
          goal_impact: null,
          deviation_reason: null,
          dedupe_key: `missed:${date}`,
        });
      }
    }
  }
  return out;
}

/** Rule 13: time off. ≤ 5 d resume · 6–28 d: week 1 at 50% easy, week 2 at 75% · > 4 wk: 33% then rebuild. */
export function returnFromBreakProposal(ctx: AdaptContext): ProposalDraft | null {
  const last = ctx.runs.filter((r) => r.local_date < ctx.today).map((r) => r.local_date).sort().pop();
  const gap = last ? dayDiff(last, ctx.today) - 1 : null;
  if (gap == null || gap <= 5) return null;
  const red = gap <= 28 ? 0.01 + ((gap - 6) / 22) * 0.06 : Math.min(0.2, 0.07 + ((gap - 28) / 7) * 0.015);
  const factor = round2(1 / (1 - red));
  const weekFactors = gap <= 28 ? [0.5, 0.75] : [0.33, 0.5];
  const changes: ProposedChange[] = [];
  for (let w = 0; w < 2; w++) {
    for (let i = 0; i < 7; i++) {
      const d = addDays(ctx.today, w * 7 + i);
      const day = ctx.days.get(d);
      if (!day || day.kind === "walk" || day.kind === "race" || ctx.pendingDates.has(d)) continue;
      const easyOnly = w === 0 || gap > 28;
      const spec: Partial<DaySpec> = easyOnly && day.is_hard
        ? { kind: "easy", distance_mi: Math.max(MIN_RUN_MI, round05(day.distance_mi * weekFactors[w])), reps: null, work_mi: null, rep_mi: null, strides: false }
        : day.kind === "easy" || day.kind === "long"
          ? { distance_mi: Math.max(MIN_RUN_MI, round05(day.distance_mi * weekFactors[w])) }
          : { distance_mi: null, reps: day.spec.reps ? Math.max(2, Math.round(day.spec.reps * weekFactors[w])) : null, work_mi: day.spec.work_mi ? Math.max(0.5, round025(day.spec.work_mi * weekFactors[w])) : null };
      const after = rebuild(day, { ...spec, pace_factor: clamp((day.spec.pace_factor ?? 1) * factor, 0.85, 1.15) }, ctx.bctx);
      changes.push({ local_date: d, after: { ...after, phase: "return" } });
    }
  }
  if (!changes.length) return null;
  return {
    kind: "return_from_break",
    title: gap <= 28 ? "Ease back in: two lighter weeks" : "Restart gently after the break",
    reason: `${gap} days since your last run. Easy running first${gap <= 28 ? " (50%, then 75%)" : " at about a third of the volume"}, paces ${Math.round(red * 100)}% gentler, then we rebuild.`,
    changes,
    goal_impact: null,
    deviation_reason: "Return-to-run after time off (research rule 13).",
    dedupe_key: `return:${last}`,
  };
}

/**
 * Rule 20 for HARD sessions only (easy and long days follow zone 2, `easyPaceProposal`).
 * Faster: 3+ sessions 3–5% fast at the same or lower HR, or (Nov 29 2026) the last 2 on pace with the
 * heart rate under the work band's floor or an RPE 2+ under the target (Impellizzeri 2019: internal load
 * below the external dose = the dose is too easy). Held when the last session's reps faded > 4% or it
 * felt 9+/10. Slower: 2+ sessions > 5% slow. Per day over the horizon; no plan-wide factor, which
 * would move the easy days too. Low-confidence runs carry no `pace_delta`, so they never move paces.
 */
export function paceUpdateProposal(ctx: AdaptContext, horizonDays = 14): ProposalDraft | null {
  const hard = ctx.grades.filter((g) => isHard(g.kind) && g.pace_delta != null && g.local_date < ctx.today).sort((a, b) => a.local_date.localeCompare(b.local_date));
  const last3 = hard.slice(-3);
  const last2 = hard.slice(-2);
  const latest = hard[hard.length - 1];
  const held = latest != null && ((latest.rep_fade_pct ?? 0) > 4 || (latest.rpe ?? 0) >= 9);
  let step = 0;
  let reason = "";
  if (!held && last3.length === 3 && last3.every((g) => g.pace_delta! <= -0.03 && (g.hr_delta == null || g.hr_delta <= 0))) {
    const m = median(last3.map((g) => -g.pace_delta!))!;
    step = -clamp(m, 0.03, 0.05);
    reason = `You beat your target pace ${last3.length} hard runs in a row${last3.some((g) => g.hr_delta != null) ? " at the same heart rate" : ""}.`;
  } else if (
    !held &&
    last2.length === 2 &&
    last2.every((g) => (g.on_target ?? 0) >= 80 && g.pace_delta! <= 0.01 && ((g.hr_low_delta != null && g.hr_low_delta <= -3) || (g.rpe != null && g.target_rpe != null && g.rpe <= g.target_rpe - 2)))
  ) {
    step = -0.02;
    const byHr = last2.every((g) => g.hr_low_delta != null && g.hr_low_delta <= -3);
    reason = byHr
      ? "Your last two hard sessions were on pace with your heart rate under the work zone. They're easier than they should be, so the hard paces step up 2%."
      : "Your last two hard sessions were on pace and felt well under how hard they're meant to feel. The hard paces step up 2%.";
  } else if (last2.length === 2 && last2.every((g) => g.pace_delta! > 0.05)) {
    const m = median(last2.map((g) => g.pace_delta!))!;
    step = clamp(m, 0.03, 0.05);
    reason = "The last two hard runs came in more than 5% slower than planned. Easing the paces so you can hit them.";
  }
  if (!step) return null;
  const changes: ProposedChange[] = [];
  for (const d of dateRange(ctx.today, addDays(ctx.today, horizonDays))) {
    const day = ctx.days.get(d);
    if (!day || !day.is_hard || day.kind === "race" || ctx.pendingDates.has(d)) continue;
    const pf = clamp(round2((day.spec.pace_factor ?? 1) * (1 + step)), 0.85, 1.15);
    if (pf === (day.spec.pace_factor ?? 1)) continue;
    changes.push({ local_date: d, after: rebuild(day, { pace_factor: pf }, ctx.bctx) });
  }
  if (!changes.length) return null;
  const est = estimateFor(ctx.bctx.paces.vdot, 3.10686);
  const est2 = Math.round(est * (1 + step));
  return {
    kind: "pace_update",
    title: step < 0 ? "Faster paces for hard sessions" : "Gentler paces for hard sessions",
    reason,
    changes,
    goal_impact: { label: "5K estimate", before_s: est, after_s: est2 },
    deviation_reason: null,
    dedupe_key: `pace:${latest.local_date}:${step}`,
  };
}

/**
 * Easy days learn the runner's zone 2 (Nov 29 2026): the last two HR-scored
 * easy/long runs stayed in zone (on target ≥ 85, distance not low-confidence)
 * but ran ≥ 8% slower than planned → slower easy/long paces on the coming
 * days, per day (`spec.pace_factor`), never plan-wide: a plan-level factor
 * would slow the hard days too. Faster: both ≥ 5% faster and ≥ 8 bpm under
 * the ceiling → 3% faster (never below 0.95).
 */
export function easyPaceProposal(ctx: AdaptContext, horizonDays = 14): ProposalDraft | null {
  if (!ctx.bctx.hr.has_hr) return null;
  // A MEASURED zone-2 speed wins: the pace gap below includes minutes the coach itself slowed the
  // runner, so it would chase its own cues. With a measurement, only it decides.
  if (measuredZone2Speed(ctx) != null) return zone2SpeedProposal(ctx, horizonDays);
  const easy = ctx.grades
    .filter((g) => (g.kind === "easy" || g.kind === "long") && g.pace_delta != null && g.distance_confidence !== "low" && g.local_date < ctx.today)
    .sort((a, b) => a.local_date.localeCompare(b.local_date));
  const last2 = easy.slice(-2);
  if (last2.length < 2) return null;
  let factor = 1;
  let title = "";
  let reason = "";
  const hrNote = (g: GradeRecord) => (g.hr_delta != null && ctx.bctx.hr.easy_ceiling ? `${ctx.bctx.hr.easy_ceiling + g.hr_delta} bpm` : "zone 2");
  if (last2.every((g) => (g.on_target ?? 0) >= 85 && g.pace_delta! >= 0.08)) {
    factor = clamp(round2(median(last2.map((g) => 1 + g.pace_delta!))!), 1, 1.15);
    title = "Easy pace to match your zone 2";
    reason = `Your last two easy runs stayed in zone 2 (about ${hrNote(last2[1])}) at a pace ${Math.round((factor - 1) * 100)}% slower than planned. Easy days should feel like that, so their target slows to match.`;
  } else if (last2.every((g) => (g.on_target ?? 0) >= 85 && g.pace_delta! <= -0.05 && g.hr_delta != null && g.hr_delta <= -8)) {
    factor = 0.97;
    title = "Easy pace a little quicker";
    reason = "Your last two easy runs were faster than planned and still well under the zone 2 ceiling.";
  } else return null;
  const changes: ProposedChange[] = [];
  for (const d of dateRange(ctx.today, addDays(ctx.today, horizonDays))) {
    const day = ctx.days.get(d);
    if (!day || (day.kind !== "easy" && day.kind !== "long") || ctx.pendingDates.has(d)) continue;
    const now = day.spec.pace_factor ?? 1;
    const pf = clamp(round2(Math.max(0.95, now * factor)), 0.85, 1.15);
    if (pf === now) continue;
    changes.push({ local_date: d, after: rebuild(day, { pace_factor: pf }, ctx.bctx) });
  }
  if (!changes.length) return null;
  return {
    kind: "pace_update",
    title,
    reason,
    changes,
    goal_impact: null,
    deviation_reason: null,
    dedupe_key: `easy-pace:${last2[1].local_date}`,
  };
}

/**
 * The measured zone-2 SPEED (Nov 29 2026): the phone's HR-clamped median speed once warmed up, with the
 * minutes after a coach cue left out (`derived.z2_speed_settled_mps`; else the profile's
 * `zone2_speed_mps`). When it is ≥ 3% off the easy target the plan carries, easy and long days move to
 * it, slower or faster (Seiler 2010: easy = below VT1, set by HR, not by a race-derived pace).
 */
function zone2Runs(ctx: AdaptContext): GradeRecord[] {
  return ctx.grades
    .filter((g) => (g.kind === "easy" || g.kind === "long") && g.z2_speed_mps != null && g.distance_confidence !== "low" && g.local_date < ctx.today)
    .sort((a, b) => a.local_date.localeCompare(b.local_date))
    .slice(-3);
}
/** Zone-2 speed from the last 2-3 easy/long runs, else the profile's; null when unmeasured (m/s). */
export function measuredZone2Speed(ctx: AdaptContext): number | null {
  const recent = zone2Runs(ctx);
  const fromRuns = recent.length >= 2 ? median(recent.map((g) => g.z2_speed_mps!)) : null;
  const prof = Number((ctx.profile as Record<string, unknown> | null)?.zone2_speed_mps);
  return fromRuns ?? (Number.isFinite(prof) && prof > 0.5 && prof < 8 ? prof : null);
}
export function zone2SpeedProposal(ctx: AdaptContext, horizonDays = 14): ProposalDraft | null {
  const recent = zone2Runs(ctx);
  const fromRuns = recent.length >= 2 ? median(recent.map((g) => g.z2_speed_mps!)) : null;
  const mps = measuredZone2Speed(ctx);
  if (mps == null) return null;
  const measuredPace = M_PER_MI / mps;
  const next = dateRange(ctx.today, addDays(ctx.today, horizonDays))
    .map((d) => ctx.days.get(d))
    .find((day) => day && (day.kind === "easy" || day.kind === "long"));
  const target = next?.segments.find((x) => x.kind === "steady")?.target_pace_s ?? null;
  if (!target) return null;
  const ratio = measuredPace / target;
  if (Math.abs(ratio - 1) < 0.03) return null;
  const changes: ProposedChange[] = [];
  for (const d of dateRange(ctx.today, addDays(ctx.today, horizonDays))) {
    const day = ctx.days.get(d);
    if (!day || (day.kind !== "easy" && day.kind !== "long") || ctx.pendingDates.has(d)) continue;
    const now = day.spec.pace_factor ?? 1;
    const pf = clamp(round2(now * ratio), 0.85, 1.15);
    if (pf === now) continue;
    changes.push({ local_date: d, after: rebuild(day, { pace_factor: pf }, ctx.bctx) });
  }
  if (!changes.length) return null;
  const mph = round1(mps * 2.236936);
  const slower = ratio > 1;
  return {
    kind: "pace_update",
    title: slower ? "Easy pace to match your zone 2" : "Easy pace a little quicker",
    reason: `${fromRuns != null ? `Your last ${recent.length} easy runs` : "Your recent runs"} held zone 2 at about ${mph} mph (${formatPace(measuredPace)}/mi) once you were warmed up. Easy and long days move to that${slower ? "" : ", since zone 2 now comes at a faster speed"}.`,
    changes,
    goal_impact: null,
    deviation_reason: null,
    dedupe_key: `easy-z2:${Math.round(measuredPace / 5) * 5}`,
  };
}

/**
 * Durability gate (Nov 29 2026): the last long run decoupled > 10% (speed/HR, first vs second half:
 * Friel's Pa:HR, Maunder 2021 durability) → the next long run doesn't grow past it until a long run
 * holds together (< 10%). Aerobic durability before more duration.
 */
export function longRunHoldProposal(ctx: AdaptContext, horizonDays = 10): ProposalDraft | null {
  const last = ctx.grades
    .filter((g) => g.kind === "long" && g.local_date < ctx.today && g.local_date >= addDays(ctx.today, -14))
    .sort((a, b) => a.local_date.localeCompare(b.local_date))
    .pop();
  if (!last || last.decoupling_pct == null || last.decoupling_pct <= 10) return null;
  const lastMi = last.distance_mi ?? ctx.days.get(last.local_date)?.distance_mi ?? null;
  if (!lastMi) return null;
  const d = dateRange(ctx.today, addDays(ctx.today, horizonDays)).find((x) => ctx.days.get(x)?.kind === "long");
  if (!d || ctx.pendingDates.has(d)) return null;
  const day = ctx.days.get(d)!;
  if (day.distance_mi <= lastMi + 0.05) return null;
  const after = rebuild(day, { distance_mi: Math.max(MIN_RUN_MI, round05(lastMi)) }, ctx.bctx);
  return {
    kind: "adjust",
    title: `Hold the long run at ${fmtMi(after.distance_mi)} mi`,
    reason: `Your last long run's heart rate drifted ${Math.round(last.decoupling_pct)}% against your speed by the end (under 5% is solid, over 10% means the distance is still a stretch). One more long run at this length before it grows.`,
    changes: [{ local_date: d, after }],
    goal_impact: null,
    deviation_reason: "Durability first: long-run decoupling over 10% (Friel; Maunder 2021).",
    dedupe_key: `long_hold:${last.local_date}`,
  };
}

/**
 * Strides learn fast (David asked for it): the last 2 stride sessions ≥ 3% quicker than target and not
 * hard (RPE ≤ the strides-day target) → strides 3% quicker; 2 sessions ≥ 5% slower → 3% gentler. Held
 * when the last one felt 9+/10. Applies per day through `stride_pace_factor`.
 */
export function strideProposal(ctx: AdaptContext, horizonDays = 14): ProposalDraft | null {
  const st = ctx.grades
    .filter((g) => !isHard(g.kind) && g.stride_delta != null && g.distance_confidence !== "low" && g.local_date < ctx.today)
    .sort((a, b) => a.local_date.localeCompare(b.local_date))
    .slice(-2);
  if (st.length < 2 || (st[1].rpe ?? 0) >= 9) return null;
  const tgt = TARGET_RPE.strides;
  let step = 0;
  if (st.every((g) => g.stride_delta! <= -0.03 && (g.rpe == null || g.rpe <= tgt))) step = -0.03;
  else if (st.every((g) => g.stride_delta! >= 0.05)) step = 0.03;
  if (!step) return null;
  const changes: ProposedChange[] = [];
  for (const d of dateRange(ctx.today, addDays(ctx.today, horizonDays))) {
    const day = ctx.days.get(d);
    if (!day || !day.spec.strides || ctx.pendingDates.has(d)) continue;
    const now = day.spec.stride_pace_factor ?? 1;
    const f = clamp(round2(now * (1 + step)), 0.85, 1.1);
    if (f === now) continue;
    changes.push({ local_date: d, after: rebuild(day, { stride_pace_factor: f }, ctx.bctx) });
  }
  if (!changes.length) return null;
  return {
    kind: "pace_update",
    title: step < 0 ? "Quicker strides" : "Strides a touch gentler",
    reason: step < 0
      ? `Your last two stride sessions came in about ${Math.round(-median(st.map((g) => g.stride_delta!))! * 100)}% quicker than the target without feeling hard. The next strides step up 3%.`
      : "Your last two stride sessions came in more than 5% slower than the target. The next ones ease 3% so they stay quick but relaxed.",
    changes,
    goal_impact: null,
    deviation_reason: null,
    dedupe_key: `strides:${st[1].local_date}:${step}`,
  };
}

export function estimateFor(vdot: number, distanceMi: number): number {
  return raceTimeFor(vdot, distanceMi);
}

export interface FatigueSignals {
  hard_efforts_last_6d: number;
  resting_hr_delta: number | null;
  resting_hr_up_3d: boolean;
  /** vs the 60-day baseline: ≥ +10 today, or ≥ +7 on 2 of the last 3 days. */
  resting_hr_acute: boolean;
  hrv_below_baseline: boolean;
  acwr: number | null;
  fatigue_flag: boolean;
}

/** Rule 21 + spec §2.4 "overdoing it". ACWR (rule 8) is reported, never the sole gate. */
export function fatigueSignals(ctx: Pick<AdaptContext, "today" | "days" | "runs" | "profile" | "bctx">): FatigueSignals {
  let hard = 0;
  for (let i = 1; i <= 6; i++) {
    const d = addDays(ctx.today, -i);
    const day = ctx.days.get(d);
    const rs = runsOn(ctx.runs, d);
    if (!rs.length) continue;
    if (day?.is_hard) hard++;
    else {
      const t = rs.reduce((a, r) => a + (r.moving_s ?? r.duration_s), 0);
      const mi = rs.reduce((a, r) => a + r.distance_mi, 0);
      if (mi > 0 && t / mi < ctx.bctx.paces.threshold_s * 1.02) hard++;
    }
  }
  const p = ctx.profile;
  const rhr = (p?.resting_hr_7d ?? []).filter((x): x is number => x != null);
  // The 60-day baseline (mean, SD) when the phone sends it: `resting_hr` is the median of the same 7
  // days, so a rise that lasts 4+ days used to become the baseline and clear its own flag (Buchheit
  // 2014; Plews 2013: judge against a long, clean baseline and its SD).
  const rhr60 = stat60((p as Record<string, unknown> | null)?.resting_hr_60d, 30, 120);
  const base = rhr60?.mean ?? p?.resting_hr ?? null;
  const last3 = rhr.slice(-3);
  const up3 = base != null && last3.length === 3 && last3.every((x) => x >= base + 5);
  const rhrAcute = base != null && rhr.length > 0 && (rhr[rhr.length - 1] >= base + 10 || last3.filter((x) => x >= base + 7).length >= 2);
  const hrv = (p?.hrv_7d_ms ?? []).filter((x): x is number => x != null);
  const hrv60 = stat60((p as Record<string, unknown> | null)?.hrv_60d, 5, 300);
  const hrv3 = hrv.slice(-3);
  const hrvLow = hrv60 && hrv60.sd > 0
    ? hrv3.length >= 2 && hrv3.reduce((a, b) => a + b, 0) / hrv3.length < hrv60.mean - hrv60.sd
    : hrv.length >= 3 && p?.hrv_baseline_ms != null && hrv.reduce((a, b) => a + b, 0) / hrv.length < p.hrv_baseline_ms * 0.93;
  const acute = ctx.runs.filter((r) => dayDiff(r.local_date, ctx.today) >= 1 && dayDiff(r.local_date, ctx.today) <= 7).reduce((a, r) => a + r.distance_mi, 0);
  const chronic = ctx.runs.filter((r) => dayDiff(r.local_date, ctx.today) >= 1 && dayDiff(r.local_date, ctx.today) <= 28).reduce((a, r) => a + r.distance_mi, 0) / 4;
  const acwr = chronic > 0 ? round2(acute / chronic) : null;
  return {
    hard_efforts_last_6d: hard,
    resting_hr_delta: base != null && rhr.length ? Math.round(rhr[rhr.length - 1] - base) : null,
    resting_hr_up_3d: up3,
    resting_hr_acute: rhrAcute,
    hrv_below_baseline: hrvLow,
    acwr,
    fatigue_flag: up3 || rhrAcute || hrvLow,
  };
}

/** A `{ mean, sd }` baseline from the profile, range-checked; null when absent or malformed. */
function stat60(v: unknown, lo: number, hi: number): { mean: number; sd: number } | null {
  if (!v || typeof v !== "object") return null;
  const m = Number((v as any).mean), sd = Number((v as any).sd ?? 0);
  return Number.isFinite(m) && m >= lo && m <= hi && Number.isFinite(sd) && sd >= 0 && sd < hi ? { mean: m, sd } : null;
}

/** Flexible walk days: "you've earned one" (today) and "you're overdoing it" (tomorrow). Fatigue elsewhere: next hard → easy. */
export function walkDayProposals(ctx: AdaptContext): ProposalDraft[] {
  const out: ProposalDraft[] = [];
  const sig = fatigueSignals(ctx);
  const flexible = ctx.settings.walk_mode === "flexible";
  const overdoing = sig.hard_efforts_last_6d >= 4 || sig.fatigue_flag;
  if (overdoing) {
    const why =
      sig.hard_efforts_last_6d >= 4
        ? `${sig.hard_efforts_last_6d} hard efforts in 6 days${sig.resting_hr_up_3d && sig.resting_hr_delta ? `, and your resting heart rate is up ${sig.resting_hr_delta} bpm` : ""}.`
        : sig.resting_hr_up_3d
          ? `Your resting heart rate has been up ${sig.resting_hr_delta ?? 5}+ bpm for 3 days.`
          : sig.resting_hr_acute
            ? `Your resting heart rate is up ${sig.resting_hr_delta ?? 7}+ bpm on your usual.`
            : "Your heart-rate variability is below your usual.";
    if (flexible) {
      const tm = addDays(ctx.today, 1);
      const day = ctx.days.get(tm);
      if (day && day.kind !== "walk" && day.kind !== "race" && !safetyBlocked(ctx, tm))
        out.push({ kind: "walk_day_needed", title: "Walk day tomorrow?", reason: `${why} A walk day lets it settle.`, changes: [{ local_date: tm, after: buildDay({ kind: "walk" }, ctx.bctx, { phase: day.phase, week_index: day.week_index }) }], goal_impact: null, deviation_reason: null, dedupe_key: `needed:${tm}` });
    } else {
      const next = dateRange(ctx.today, addDays(ctx.today, 6)).find((d) => ctx.days.get(d)?.is_hard && ctx.days.get(d)?.kind !== "race");
      if (next && !safetyBlocked(ctx, next)) {
        const day = ctx.days.get(next)!;
        const after = rebuild(day, { kind: "easy", distance_mi: Math.max(MIN_RUN_MI, round05(day.distance_mi)), reps: null, rep_mi: null, work_mi: null }, ctx.bctx);
        out.push({ kind: "adjust", title: `Easy run instead of ${day.title}`, reason: `${why} Your next hard session becomes easy.`, changes: [{ local_date: next, after }], goal_impact: null, deviation_reason: next === ctx.today ? "Fatigue signals (research rule 21)." : null, dedupe_key: `fatigue:${next}` });
      }
    }
  }
  if (flexible && !overdoing) {
    const today = ctx.days.get(ctx.today);
    const monday = weekStart(ctx.today);
    const past = dateRange(monday, addDays(ctx.today, -1));
    const doneCore = past.filter((d) => {
      const day = ctx.days.get(d);
      return day && day.kind !== "walk" && !day.flex && dayStatus(day, d, ctx.today, runsOn(ctx.runs, d), 0) === "done";
    });
    const plannedCore = past.filter((d) => ctx.days.get(d) && ctx.days.get(d)!.kind !== "walk" && !ctx.days.get(d)!.flex);
    const gradesOk = doneCore.every((d) => (ctx.grades.find((g) => g.local_date === d)?.score ?? 100) >= 70);
    const walksTaken = past.filter((d) => ctx.days.get(d)?.kind === "walk").length;
    const walksAllowed = 7 - ctx.settings.runs_per_week;
    if (today && today.flex && today.kind === "easy" && doneCore.length >= 2 && doneCore.length === plannedCore.length && gradesOk && walksTaken < walksAllowed && !ctx.pendingDates.has(ctx.today) && !runsOn(ctx.runs, ctx.today).length)
      out.push({ kind: "walk_day_earned", title: "You've earned a walk day", reason: `${doneCore.length} runs this week and you hit every target. Take today easy: a walk counts.`, changes: [{ local_date: ctx.today, after: buildDay({ kind: "walk" }, ctx.bctx, { phase: today.phase, week_index: today.week_index, flex: true }) }], goal_impact: null, deviation_reason: null, dedupe_key: `earned:${ctx.today}` });
  }
  return out;
}

export interface CheckinInput {
  local_date: string;
  time_available_min?: number | null;
  energy?: number | null;
  soreness?: number | null;
  go_further_mi?: number | null;
  text?: string | null;
}

/** Spec §7: check-in → fixed tweaks (formula tier). */
export function checkinProposal(ctx: AdaptContext, c: CheckinInput, lowEnergyStreak: number): ProposalDraft | null {
  const day = ctx.days.get(c.local_date);
  if (!day || day.kind === "walk" || day.kind === "race") return null;
  const tired = (c.energy != null && c.energy <= 3) || (c.soreness != null && c.soreness >= 7);
  if (tired && lowEnergyStreak >= 3) {
    const changes: ProposedChange[] = [];
    for (const d of dateRange(c.local_date, addDays(c.local_date, 2))) {
      const x = ctx.days.get(d);
      if (!x || x.kind === "walk" || x.kind === "race") continue;
      changes.push({ local_date: d, after: rebuild(x, { kind: x.is_hard ? "easy" : x.kind, distance_mi: Math.max(MIN_RUN_MI, round05(x.distance_mi * 0.8)), reps: null, work_mi: null, rep_mi: null }, ctx.bctx) });
    }
    return { kind: "checkin", title: "A lighter few days", reason: `Low energy ${lowEnergyStreak} days running. Easier for the next few days, then a gentle return.`, changes, goal_impact: null, deviation_reason: "Several low-energy check-ins in a row.", dedupe_key: null };
  }
  if (tired) {
    const after = day.is_hard
      ? rebuild(day, { kind: "easy", distance_mi: Math.max(MIN_RUN_MI, round05(day.distance_mi * 0.9)), reps: null, work_mi: null, rep_mi: null }, ctx.bctx)
      : rebuild(day, { distance_mi: Math.max(MIN_RUN_MI, round2(day.distance_mi * 0.9)) }, ctx.bctx);
    return { kind: "checkin", title: day.is_hard ? `Easy ${fmtMi(after.distance_mi)} mi instead of ${day.title}` : `${after.title} instead of ${fmtMi(day.distance_mi)} mi`, reason: c.soreness != null && c.soreness >= 7 ? "You're sore today. Keep it easy and let it recover." : "Low energy today. An easier run still counts.", changes: [{ local_date: c.local_date, after }], goal_impact: null, deviation_reason: day.is_hard ? "Check-in: tired or sore." : null, dedupe_key: null };
  }
  if (c.time_available_min != null && day.est_duration_s > c.time_available_min * 60 + 60) {
    const ratio = (c.time_available_min * 60) / day.est_duration_s;
    let after: Day;
    if (day.kind === "easy" || day.kind === "long") after = rebuild(day, { distance_mi: Math.max(MIN_RUN_MI, Math.floor(day.distance_mi * ratio * 4) / 4) }, ctx.bctx);
    else if (day.kind === "intervals") after = rebuild(day, { reps: Math.max(2, Math.floor((day.spec.reps ?? 4) * ratio)), distance_mi: null }, ctx.bctx);
    else after = rebuild(day, { work_mi: Math.max(0.5, round025((day.spec.work_mi ?? 1) * ratio)), distance_mi: Math.max(1, Math.floor(day.distance_mi * ratio * 4) / 4) }, ctx.bctx);
    return { kind: "checkin", title: `${after.title} to fit ${c.time_available_min} min`, reason: `You have about ${c.time_available_min} minutes, so it's shorter today.`, changes: [{ local_date: c.local_date, after }], goal_impact: null, deviation_reason: `Only ${c.time_available_min} minutes available.`, dedupe_key: null };
  }
  if (c.go_further_mi != null && c.go_further_mi > day.distance_mi + 0.2) {
    const hist = historyFor(ctx, ctx.days);
    const limit = spikeLimit(c.local_date, hist);
    const target = Math.min(c.go_further_mi, limit, day.distance_mi * 2);
    if (target <= day.distance_mi + 0.2) return null;
    const after = day.kind === "easy" || day.kind === "long" ? rebuild(day, { distance_mi: round2(Math.floor(target * 4) / 4) }, ctx.bctx) : rebuild(day, { distance_mi: round2(Math.floor(target * 4) / 4) }, ctx.bctx);
    const capped = target < c.go_further_mi;
    return { kind: "checkin", title: `Make it ${fmtMi(after.distance_mi)} mi, keep the extra easy?`, reason: `You've got time and energy.${capped ? ` ${fmtMi(after.distance_mi)} mi is as far as the spike rule allows today.` : ""}`, changes: [{ local_date: c.local_date, after }], goal_impact: null, deviation_reason: "You asked to go further.", dedupe_key: null };
  }
  return null;
}

// ─── Grade (rule 24) ──────────────────────────────────────────────────────

export interface GradeInputs {
  actual_distance_mi: number;
  /** Why a sent per-run series was dropped (the grade still landed). */
  series_rejected?: string;
  segments?: { index: number; scored_s: number; in_band_s: number; too_fast_s?: number; too_slow_s?: number; avg_pace_s?: number | null; avg_hr?: number | null }[];
  rep_paces_s?: number[];
  easy_hr_drift_pct?: number | null;
  avg_hr?: number | null;
  /** Server fallback: average pace of the run(s). */
  avg_pace_s?: number | null;
  split_paces_s?: number[];
  /** Phone grades: where the run's distance came from (see `distanceConfidence`). */
  distance_source?: DistanceSource | null;
  /** Contract v3 §2: what the phone derived from the run's 15 s series (the series itself is in `run_plan_run_series`). */
  derived?: RunDerived | null;
  prescription_version?: number | null;
}

/** The phone's per-run derived metrics (contract v3 §2). Every field optional. */
export interface RunDerived {
  hr_coverage_pct?: number | null;
  speed_coverage_pct?: number | null;
  source?: string | null;
  indoor?: boolean | null;
  warmup_end_s?: number | null;
  z2_speed_settled_mps?: number | null;
  z2_speed_end_mps?: number | null;
  speed_fade_pct_at_z2?: number | null;
  speed_at_ref_hr_mps?: number | null;
  ref_hr?: number | null;
  hr_per_mps?: number | null;
  decoupling_pct?: number | null;
  hr_slope_bpm_per_10min?: number | null;
  efficiency_factor?: number | null;
  avg_hr_settled?: number | null;
  time_in_zone_s?: number[] | null;
  above_ceiling_s?: number | null;
  walk_s?: number | null;
  reps?: { seg?: number | null; target_pace_s?: number | null; pace_s?: number | null; peak_speed_mps?: number | null; hr_peak?: number | null; hr_end?: number | null; hrr60?: number | null; cadence?: number | null; s_at_or_above_z5_low?: number | null }[] | null;
  stride_delta?: number | null;
  stride_reps_done?: number | null;
  cues?: { t_s?: number | null; kind?: string | null; target_before?: number | null; target_after?: number | null; obeyed_after_s?: number | null }[] | null;
  [k: string]: unknown;
}

// climb / climb_down: the start-of-run climb (iOS `PlanRunClimb`, Dec 3 2026): a quicker start, then steps down.
const CUE_KINDS = ["none", "high", "rising", "low", "walk", "unwind", "pace_fast", "pace_slow", "climb", "climb_down"];

/**
 * Server-side fallback when the phone sent a series but no decoupling: speed/HR efficiency of the first
 * vs second half of the settled running (after 5:00, HR and speed present, walking excluded), Friel's
 * Pa:HR. `rows` columns follow contract v3 §2 (t_s 0, hr 1, speed_mps 3). Needs 10+ settled minutes.
 */
export function seriesDecoupling(series: { step_s: number; rows: unknown[][] } | null): { decoupling_pct: number; avg_hr_settled: number } | null {
  if (!series) return null;
  const pts = series.rows
    .map((r) => ({ t: Number(r[0]), hr: r[1] == null ? NaN : Number(r[1]), v: r[3] == null ? NaN : Number(r[3]) }))
    .filter((p) => p.t >= 300 && Number.isFinite(p.hr) && Number.isFinite(p.v) && p.v > 1.4 && p.hr > 0)
    .sort((a, b) => a.t - b.t);
  if (pts.length * series.step_s < 600) return null;
  const mid = pts[0].t + (pts[pts.length - 1].t - pts[0].t) / 2;
  const ef = (xs: typeof pts) => xs.reduce((a, p) => a + p.v, 0) / xs.reduce((a, p) => a + p.hr, 0);
  const first = pts.filter((p) => p.t < mid), second = pts.filter((p) => p.t >= mid);
  if (!first.length || !second.length) return null;
  const e1 = ef(first), e2 = ef(second);
  return { decoupling_pct: Math.round(((e1 - e2) / e1) * 1000) / 10, avg_hr_settled: Math.round(pts.reduce((a, p) => a + p.hr, 0) / pts.length) };
}
/** Range-checks `derived` (unknown fields dropped, out-of-range numbers nulled, never thrown: it's advisory). */
export function normalizeDerived(raw: unknown): RunDerived | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, any>;
  const x = (v: unknown, lo: number, hi: number) => (v == null || !Number.isFinite(Number(v)) || Number(v) < lo || Number(v) > hi ? null : Number(v));
  const tiz = Array.isArray(r.time_in_zone_s) && r.time_in_zone_s.length <= 7 ? r.time_in_zone_s.map((v: unknown) => x(v, 0, 86400) ?? 0) : null;
  const reps = Array.isArray(r.reps)
    ? r.reps.slice(0, 40).map((q: any) => ({ seg: x(q?.seg, 0, 200), target_pace_s: x(q?.target_pace_s, 120, 2400), pace_s: x(q?.pace_s, 120, 2400), peak_speed_mps: x(q?.peak_speed_mps, 0, 12), hr_peak: x(q?.hr_peak, 40, 230), hr_end: x(q?.hr_end, 40, 230), hrr60: x(q?.hrr60, -20, 120), cadence: x(q?.cadence, 60, 260), s_at_or_above_z5_low: x(q?.s_at_or_above_z5_low, 0, 3600) }))
    : null;
  const cues = Array.isArray(r.cues)
    ? r.cues.slice(0, 120).filter((c: any) => CUE_KINDS.includes(c?.kind)).map((c: any) => ({ t_s: x(c.t_s, 0, 86400), kind: c.kind as string, target_before: x(c.target_before, 120, 2400), target_after: x(c.target_after, 120, 2400), obeyed_after_s: x(c.obeyed_after_s, 0, 3600) }))
    : null;
  return {
    hr_coverage_pct: x(r.hr_coverage_pct, 0, 100),
    speed_coverage_pct: x(r.speed_coverage_pct, 0, 100),
    source: typeof r.source === "string" ? r.source.slice(0, 20) : null,
    indoor: r.indoor == null ? null : Boolean(r.indoor),
    warmup_end_s: x(r.warmup_end_s, 0, 86400),
    z2_speed_settled_mps: x(r.z2_speed_settled_mps, 0.5, 8),
    z2_speed_end_mps: x(r.z2_speed_end_mps, 0.5, 8),
    speed_fade_pct_at_z2: x(r.speed_fade_pct_at_z2, -100, 100),
    speed_at_ref_hr_mps: x(r.speed_at_ref_hr_mps, 0.5, 8),
    ref_hr: x(r.ref_hr, 60, 220),
    hr_per_mps: x(r.hr_per_mps, -200, 200),
    decoupling_pct: x(r.decoupling_pct, -100, 200),
    hr_slope_bpm_per_10min: x(r.hr_slope_bpm_per_10min, -60, 60),
    efficiency_factor: x(r.efficiency_factor, 0, 10),
    avg_hr_settled: x(r.avg_hr_settled, 40, 230),
    time_in_zone_s: tiz,
    above_ceiling_s: x(r.above_ceiling_s, 0, 86400),
    walk_s: x(r.walk_s, 0, 86400),
    reps,
    stride_delta: x(r.stride_delta, -0.5, 0.5),
    stride_reps_done: x(r.stride_reps_done, 0, 40),
    cues,
  };
}

/** How the phone measured a run's distance. */
export const DISTANCE_SOURCES = ["treadmill", "gps", "watch_motion", "phone_motion"] as const;
export type DistanceSource = (typeof DISTANCE_SOURCES)[number];
export type DistanceConfidence = "high" | "medium" | "low";

/**
 * How far a run's pace can be trusted: a treadmill's belt is exact, GPS and
 * the Watch's calibrated steps are close, a phone-only indoor run (its
 * pedometer guessing stride) is the least sure. Unknown (server grades,
 * older apps) = medium, as before this existed.
 */
export function distanceConfidence(source: string | null | undefined): DistanceConfidence {
  if (source === "treadmill") return "high";
  if (source === "phone_motion") return "low";
  return "medium";
}
export interface Grade {
  score: number;
  completion: number;
  /** null = no time was judged (no pace or HR to score): "not enough data", never a free 100. */
  on_target: number | null;
  /** null = nothing to judge consistency by. */
  consistency: number | null;
  pace_delta: number | null;
  hr_delta: number | null;
  hr_low_delta: number | null;
  stride_delta: number | null;
  decoupling_pct: number | null;
}

export function completionScore(planned: number, actual: number): number {
  if (!(planned > 0)) return 100;
  const dev = Math.abs(actual / planned - 1);
  if (dev <= 0.2) return 100;
  if (dev >= 0.5) return 0;
  return Math.round(((0.5 - dev) / 0.3) * 100);
}
/** CV of rep paces: ≤ 3% full, > 6% zero. */
export function repConsistency(paces: number[]): number | null {
  if (paces.length < 2) return null;
  const m = paces.reduce((a, b) => a + b, 0) / paces.length;
  const sd = Math.sqrt(paces.reduce((a, b) => a + (b - m) ** 2, 0) / paces.length);
  const cv = sd / m;
  if (cv <= 0.03) return 100;
  if (cv > 0.06) return 0;
  return Math.round(((0.06 - cv) / 0.03) * 100);
}
/** Easy HR drift < 5% full credit → 0 at 10%. */
export function driftConsistency(pct: number): number {
  if (pct < 5) return 100;
  if (pct >= 10) return 0;
  return Math.round(((10 - pct) / 5) * 100);
}

/**
 * 40% completion, 40% time in band (rule 16 exclusions already applied by the phone), 20% consistency.
 * A part with no evidence is null and the weights rescale over the parts that exist (Nov 29 2026: missing
 * data used to score 100). Easy days learn pace from the steady block only (strides are their own
 * `stride_delta`); hard days from the work reps.
 */
export function gradeSession(day: Day, i: GradeInputs): Grade {
  // "Your own run" (flexible plans): any distance from 1 mi is complete.
  const completion = day.spec?.own_run
    ? i.actual_distance_mi >= MIN_RUN_MI ? 100 : completionScore(MIN_RUN_MI, i.actual_distance_mi)
    : completionScore(day.distance_mi, i.actual_distance_mi);
  let onTarget: number | null = null;
  let paceDelta: number | null = null;
  let hrDelta: number | null = null;
  let hrLowDelta: number | null = null;
  let strideDelta: number | null = null;
  const d = i.derived ?? null;
  const mean = (xs: number[]) => xs.reduce((a, b) => a + b, 0) / xs.length;
  const work = day.segments.filter((s) => s.kind === "work" || s.kind === "steady");
  const workTarget = work.find((s) => s.target_pace_s)?.target_pace_s ?? null;
  if (i.segments && i.segments.length) {
    const scored = i.segments.reduce((a, s) => a + Math.max(0, s.scored_s), 0);
    const inBand = i.segments.reduce((a, s) => a + Math.max(0, Math.min(s.in_band_s, s.scored_s)), 0);
    onTarget = scored > 0 ? Math.round((inBand / scored) * 100) : null;
    const withPace = (s: NonNullable<GradeInputs["segments"]>[number]) => {
      const seg = day.segments[s.index];
      return seg && s.avg_pace_s && seg.target_pace_s ? seg : null;
    };
    const learn = i.segments.filter((s) => {
      const seg = withPace(s);
      return seg && (day.is_hard ? seg.kind === "work" : seg.kind === "steady");
    });
    if (learn.length) {
      const deltas = learn.map((s) => s.avg_pace_s! / day.segments[s.index].target_pace_s! - 1);
      paceDelta = Math.round(mean(deltas) * 1000) / 1000;
      const hrs = learn.filter((s) => s.avg_hr != null && day.segments[s.index].hr_high != null).map((s) => s.avg_hr! - day.segments[s.index].hr_high!);
      hrDelta = hrs.length ? Math.round(mean(hrs)) : null;
      const lows = learn.filter((s) => s.avg_hr != null && day.segments[s.index].hr_low != null).map((s) => s.avg_hr! - day.segments[s.index].hr_low!);
      if (day.is_hard) hrLowDelta = lows.length ? Math.round(mean(lows)) : null;
    }
    if (!day.is_hard) {
      const strides = i.segments.filter((s) => withPace(s)?.kind === "work");
      if (strides.length) strideDelta = Math.round(mean(strides.map((s) => s.avg_pace_s! / day.segments[s.index].target_pace_s! - 1)) * 1000) / 1000;
    }
  } else if (i.avg_pace_s && workTarget) {
    // Server fallback: average pace vs the day's band, linear to 0 at 10% outside.
    const seg = work[0];
    const lo = seg.pace_low_s ?? workTarget, hi = seg.pace_high_s ?? workTarget;
    const p = i.avg_pace_s;
    const out = p < lo ? (lo - p) / lo : p > hi ? (p - hi) / hi : 0;
    // Hard days: average includes warm-ups, so judge only "not slower than easy".
    onTarget = day.is_hard ? (p <= day.segments[0].pace_high_s! * 1.05 ? 80 : 50) : Math.round(clamp(1 - out / 0.1, 0, 1) * 100);
    if (!day.is_hard) paceDelta = Math.round((p / workTarget - 1) * 1000) / 1000;
  }
  // The phone's settled HR (after the warm-up grace) beats a segment average that includes the ramp.
  const steadyHigh = day.segments.find((s) => s.kind === "steady" && s.hr_high != null)?.hr_high ?? null;
  if (!day.is_hard && d?.avg_hr_settled != null && steadyHigh != null) hrDelta = Math.round(d.avg_hr_settled - steadyHigh);
  if (!day.is_hard && d?.stride_delta != null) strideDelta = d.stride_delta;
  const decoupling = d?.decoupling_pct ?? i.easy_hr_drift_pct ?? null;
  // Consistency: rep evenness on intervals; on a pace-governed easy run, HR drift / split evenness. An
  // HR-governed easy run has no consistency part: holding HR means the pace SHOULD drift, and that
  // drift is fitness data (decoupling), not a mark against how the run was done.
  const hrGoverned = day.segments.some((s) => s.kind === "steady" && s.score_by === "hr");
  let consistency: number | null = null;
  if (day.kind === "intervals" && i.rep_paces_s?.length) consistency = repConsistency(i.rep_paces_s);
  else if (!day.is_hard && hrGoverned) consistency = null;
  else if (i.easy_hr_drift_pct != null) consistency = driftConsistency(i.easy_hr_drift_pct);
  else if (i.split_paces_s && i.split_paces_s.length >= 2 && !day.is_hard) consistency = repConsistency(i.split_paces_s);
  const parts: [number, number | null][] = [[0.4, completion], [0.4, onTarget], [0.2, consistency]];
  const have = parts.filter(([, v]) => v != null) as [number, number][];
  const w = have.reduce((a, [wt]) => a + wt, 0);
  const score = Math.round(have.reduce((a, [wt, v]) => a + wt * v, 0) / w);
  return { score, completion, on_target: onTarget, consistency, pace_delta: paceDelta, hr_delta: hrDelta, hr_low_delta: hrLowDelta, stride_delta: strideDelta, decoupling_pct: decoupling };
}

export function gradeSummaryTemplate(day: Day, g: Grade): string {
  const parts: string[] = [];
  parts.push(g.completion >= 100 ? "Full distance done." : g.completion >= 50 ? "Most of the distance done." : "A short one today.");
  if (g.on_target == null) parts.push("Not enough pace or heart-rate data to judge the target.");
  else if (g.on_target >= 85) parts.push(day.is_hard ? "Right on target pace." : "Easy stayed easy.");
  else if (g.pace_delta != null && g.pace_delta < -0.03 && !day.is_hard) parts.push("A bit fast for an easy day; slower easy runs make the hard ones better.");
  else if (g.on_target < 60) parts.push("Off the target band for a good part of it.");
  if (day.kind === "intervals" && g.consistency != null && g.consistency >= 85) parts.push("Reps were even.");
  return parts.join(" ");
}

// ─── Notification timing (spec §6) ────────────────────────────────────────

/** Typical run hour before 9 → 8 PM local the evening before; else 9 AM local on the day. */
export function notificationLocalTime(typicalRunHour: number | null, firstDate: string): { local_date: string; hour: number } {
  if (typicalRunHour != null && typicalRunHour < 9) return { local_date: addDays(firstDate, -1), hour: 20 };
  return { local_date: firstDate, hour: 9 };
}
/** UTC instant of a local date + hour given the user's UTC offset in minutes (local = UTC + offset). */
export function localToUtc(localDate: string, hour: number, offsetMinutes: number): Date {
  return new Date(toMs(localDate) + hour * 3_600_000 - offsetMinutes * 60_000);
}
export function notificationDueAt(typicalRunHour: number | null, firstDate: string, offsetMinutes: number): Date {
  const t = notificationLocalTime(typicalRunHour, firstDate);
  return localToUtc(t.local_date, t.hour, offsetMinutes);
}

// ─── Checkpoints for big jumps (goals screen) ────────────────────────────

export interface Checkpoint {
  label: string;
  goal_index: number;
  target_s: number;
  eta_week: number | null;
}
/** Plan-level checkpoints (legacy field): the goals' estimate checkpoints, primary first. */
export function checkpointsFor(estimates: (GoalEstimate | null)[]): Checkpoint[] {
  const out: Checkpoint[] = [];
  const order = estimates.map((e, i) => ({ e, i })).filter((x) => x.e).sort((a, b) => (a.e!.role === "primary" ? -1 : 0) - (b.e!.role === "primary" ? -1 : 0));
  for (const { e, i } of order) for (const c of e!.checkpoints) out.push({ label: c.label, goal_index: i, target_s: c.target_s, eta_week: c.eta_week });
  return out;
}

// ─── Goal estimates (spec §2.1) ──────────────────────────────────────────

/** The long run a distance needs before it's realistic (endurance limiter). */
export function longRunNeededMi(g: Goal): number {
  const d = goalDistanceMi(g) ?? 3.1;
  const by: Partial<Record<GoalDistance, number>> = { mile: 3, "5k": 5, "10k": 8, half: 11, marathon: 20 };
  return g.distance && g.distance !== "custom" ? by[g.distance]! : round05(clamp(d * 0.85, 3, 20));
}
/** ≤ 1 VDOT point per 2–3 weeks of training, plus a cutback every 4th week. */
export const WEEKS_PER_VDOT: [number, number] = [(2 * 4) / 3, (3 * 4) / 3];
const CHECKPOINT_STEP_S: Record<GoalDistance, number> = { mile: 15, "5k": 60, "10k": 60, half: 300, marathon: 300, custom: 60 };

/** Weeks to grow the longest run from `from` to `to` under the 10% single-run spike rule (one step a week, cutback every 4th). */
export function enduranceWeeks(from: number | null, to: number): [number, number] {
  const l = Math.max(1, from ?? 1);
  if (l >= to - 0.05) return [0, 0];
  const steps = Math.ceil(Math.log(to / l) / Math.log(SPIKE_FACTOR) - 1e-9);
  const w = steps + Math.floor(steps / 3);
  return [w, w + 2];
}
/** "your 5K on Aug 30 (26:00)". */
function effortSourceLabel(e: BestEffort): string {
  const name: Record<string, string> = { mile: "mile", "5k": "5K", "10k": "10K", half: "half", marathon: "marathon" };
  const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const when = e.date && /^\d{4}-\d{2}-\d{2}$/.test(e.date) ? ` on ${months[Number(e.date.slice(5, 7)) - 1]} ${Number(e.date.slice(8, 10))}` : "";
  const what = name[e.distance] ?? `${fmtMi(effortMi(e) ?? 0)} mi`;
  return `your ${what}${when} (${formatDuration(e.seconds)})`;
}
/** Weeks to gain the VDOT a target needs. */
export function speedWeeks(vdotNow: number, vdotNeeded: number | null): [number, number] {
  if (vdotNeeded == null || vdotNeeded <= vdotNow + 0.05) return [0, 0];
  const gap = vdotNeeded - vdotNow;
  return [Math.ceil(gap * WEEKS_PER_VDOT[0]), Math.ceil(gap * WEEKS_PER_VDOT[1])];
}

export interface GoalAchievement {
  workout_id: string | null;
  local_date: string;
  seconds: number;
}
/**
 * A counted run that really covered the goal (audit #30): the full distance
 * (−0.5% for GPS rounding), CONTINUOUS (moving time ≥ 90% of elapsed: a
 * paused treadmill run isn't a race), a plausible pace, and the ELAPSED time
 * scaled to the goal distance within the target; or a profile best effort.
 */
export function goalAchievement(g: Goal, runs: ActualRun[], profile: FitnessProfile | null, since: string): GoalAchievement | null {
  if (g.type !== "distance_time") return null;
  const d = goalDistanceMi(g);
  if (!d) return null;
  let best: GoalAchievement | null = null;
  for (const r of runs) {
    if (r.local_date < since || r.distance_mi < d * 0.995 || !(r.distance_mi > 0)) continue;
    if (r.moving_s != null && r.duration_s > 0 && r.moving_s < r.duration_s * 0.9) continue;
    if (r.duration_s / r.distance_mi < 180) continue;
    const secs = Math.round((r.duration_s * d) / r.distance_mi);
    if (g.target_s != null && secs > g.target_s) continue;
    if (!best || secs < best.seconds) best = { workout_id: r.workout_id, local_date: r.local_date, seconds: secs };
  }
  for (const e of profile?.best_efforts ?? []) {
    const ed = e.distance === "custom" ? e.distance_mi ?? null : DISTANCE_MI[e.distance];
    if (!ed || Math.abs(ed - d) > 0.02 || !e.date || e.date < since) continue;
    if (g.target_s != null && e.seconds > g.target_s) continue;
    if (!best || e.seconds < best.seconds) best = { workout_id: null, local_date: e.date, seconds: Math.round(e.seconds) };
  }
  return best;
}

export interface GoalEstimate {
  goal_index: number;
  role: GoalRole | null;
  now_s: number | null;
  now_label: string | null;
  target_s: number | null;
  limiter: "speed" | "endurance" | null;
  speed_weeks: [number, number] | null;
  endurance_weeks: [number, number] | null;
  weeks: [number, number] | null;
  projected_date: string | null;
  projected_date_range: [string, string] | null;
  feasibility: "on_track" | "stretch" | "unlikely" | "achieved" | null;
  weeks_available: number | null;
  vdot_now: number | null;
  vdot_needed: number | null;
  longest_run_mi: number | null;
  long_run_needed_mi: number | null;
  checkpoints: { label: string; target_s: number; eta_week: number; eta_date: string }[];
  achieved: boolean;
  achieved_at: string | null;
  achieved_by: GoalAchievement | null;
  text: string;
}

const weeksText = (w: [number, number]) => (w[0] === w[1] ? `${w[0]} week${w[0] === 1 ? "" : "s"}` : `${w[0]}–${w[1]} weeks`);
const shortLabel = (g: Goal) => (g.distance === "custom" ? `${fmtMi(goalDistanceMi(g) ?? 0)} mi` : g.distance === "half" ? "half" : DISTANCE_LABEL[g.distance!]);

/**
 * Per-goal estimate from the fitness numbers (code, never the model):
 * speed = VDOT gap (≤ 1 point per 2–3 weeks), endurance = longest run up to
 * `longRunNeededMi` under the 10% spike rule; the larger is the limiter.
 */
export function goalEstimate(
  g: Goal,
  index: number,
  ctx: {
    vdot: number; profile: FitnessProfile | null; today: string; easy_pace_s: number; achieved?: GoalAchievement | null;
    /** The plan to date the distance gap by (`planLongRunWeeks`); without one, the 10%-a-week formula. */
    gen?: GenContext | null;
  },
): GoalEstimate {
  const base: GoalEstimate = {
    goal_index: index, role: g.role ?? null, now_s: null, now_label: null, target_s: g.target_s ?? null, limiter: null,
    speed_weeks: null, endurance_weeks: null, weeks: null, projected_date: null, projected_date_range: null, feasibility: null,
    weeks_available: g.target_date ? Math.max(0, Math.floor(dayDiff(ctx.today, g.target_date) / 7)) : null,
    vdot_now: round1(ctx.vdot), vdot_needed: null, longest_run_mi: null, long_run_needed_mi: null, checkpoints: [],
    achieved: false, achieved_at: null, achieved_by: null, text: "",
  };
  const dated = (w: [number, number]) => {
    const mid = (w[0] + w[1]) / 2;
    base.weeks = w;
    base.projected_date = addDays(ctx.today, Math.round(mid * 7));
    base.projected_date_range = [addDays(ctx.today, w[0] * 7), addDays(ctx.today, w[1] * 7)];
    if (g.target_date) base.feasibility = w[1] <= base.weeks_available! ? "on_track" : w[0] <= base.weeks_available! ? "stretch" : "unlikely";
  };
  if (g.type === "just_improve") {
    base.text = "Rolling 4-week blocks that build, with a retest every 6–8 weeks.";
    return base;
  }
  if (g.type === "burn_calories") {
    const target = g.weekly_minutes ?? 150;
    const now = Math.round(((ctx.profile?.weekly_miles_4w ?? 0) * ctx.easy_pace_s) / 60);
    base.now_label = `${now} min a week now`;
    const w: [number, number] = now >= target ? [0, 0] : (() => {
      const steps = Math.ceil(Math.log(target / Math.max(30, now)) / Math.log(1.1) - 1e-9);
      const x = steps + Math.floor(steps / 3);
      return [x, x + 2] as [number, number];
    })();
    dated(w);
    base.text = w[1] === 0 ? `You're already moving ${now} minutes a week. The plan keeps you at ${target}+.` : `${now} → ${target} minutes a week in about ${weeksText(w)}.`;
    return base;
  }
  const d = goalDistanceMi(g)!;
  // Each race from the effort nearest its distance (a half from the 10K).
  const src = estimateSourceFor(ctx.profile, d, ctx.vdot);
  const vEst = src.vdot;
  const now = estimateFor(vEst, d);
  base.now_s = now;
  base.vdot_now = round1(vEst);
  const lbl = shortLabel(g);
  // Name the effort the number came from, never a converted 5K: "5K 34:39"
  // read as his 5K when it was his 10K's equivalent (Dec 2 2026).
  const from = src.effort ? effortSourceLabel(src.effort) : "your training paces";
  base.now_label = g.distance === "5k" ? `5K ${formatDuration(now)} now, from ${from}` : `${lbl} ≈ ${formatDuration(now)} now, from ${from}`;
  const vNeed = g.target_s ? round1(vdotFromRace(d, g.target_s)) : null;
  base.vdot_needed = vNeed;
  const longest = ctx.profile?.longest_run_30d_mi ?? ctx.profile?.longest_run_mi ?? null;
  base.longest_run_mi = longest;
  const need = longRunNeededMi(g);
  base.long_run_needed_mi = need;
  // Speed = can you already run the goal's pace over a SHORTER race? Judged
  // from the best hard effort of 2.5 mi up to half the goal's distance (a 5K
  // or 10K for a half), never from the goal-distance estimate, which is that
  // effort stretched out and so measures endurance too. David's half said
  // "the gap is speed" while his 5K pace (8:22/mi) was far under the half's
  // 11:26/mi; what he lacks is holding it for 13 miles (Dec 2 2026). No
  // shorter effort (a 5K goal): the estimate itself, as before.
  const speedSrc = shorterEffortVdot(ctx.profile, d, ctx.vdot);
  const sw = speedWeeks(speedSrc?.vdot ?? vEst, vNeed);
  const planWeeksToNeed = ctx.gen && (longest ?? 0) < need - 0.05 ? planLongRunWeeks(ctx.gen, ctx.today, need) : null;
  const ew: [number, number] = planWeeksToNeed != null ? [planWeeksToNeed, planWeeksToNeed + 1] : enduranceWeeks(longest, need);
  base.speed_weeks = sw;
  base.endurance_weeks = ew;
  const w: [number, number] = [Math.max(sw[0], ew[0]), Math.max(sw[1], ew[1])];
  base.limiter = w[1] === 0 ? null : sw[1] >= ew[1] ? "speed" : "endurance";
  dated(w);
  // Checkpoints for far speed goals: evenly spaced in VDOT, rounded up to a whole step.
  if (vNeed != null && sw[1] > 0) {
    const n = Math.min(3, Math.floor((sw[0] + sw[1]) / 2 / 20));
    const step = CHECKPOINT_STEP_S[g.distance!];
    const seen = new Set<number>();
    for (let k = 1; k <= n; k++) {
      const v = vEst + ((vNeed - vEst) * k) / (n + 1);
      const t = Math.ceil(raceTimeFor(v, d) / step) * step;
      if (t >= now || t <= g.target_s! || seen.has(t)) continue;
      seen.add(t);
      const cv = vdotFromRace(d, t - 1);
      const eta = Math.ceil((cv - vEst) * ((WEEKS_PER_VDOT[0] + WEEKS_PER_VDOT[1]) / 2));
      base.checkpoints.push({ label: `sub-${formatDuration(t).replace(/:00$/, "")} ${DISTANCE_LABEL[g.distance!] === "half marathon" ? "half" : DISTANCE_LABEL[g.distance!]}`, target_s: t, eta_week: eta, eta_date: addDays(ctx.today, eta * 7) });
    }
  }
  const a = ctx.achieved ?? null;
  if (a) {
    base.achieved = true;
    base.achieved_at = a.local_date;
    base.achieved_by = a;
    if (g.target_date) base.feasibility = "achieved";
  }
  const goalTxt = g.target_s ? `${lbl} in ${formatDuration(g.target_s)}` : `the ${lbl}`;
  if (a) base.text = `Done: ${goalTxt} on ${a.local_date} (${formatDuration(a.seconds)}).`;
  else if (base.limiter == null) base.text = `You're ready for ${goalTxt} now (${base.now_label}).`;
  else if (base.limiter === "endurance")
    base.text = `${sw[1] === 0 ? (speedSrc && g.target_s ? `Your speed is already there: ${effortSourceLabel(speedSrc.effort)} is faster than the goal's ${formatPace(Math.floor(g.target_s / d))}/mi. ` : `Your speed is already there (${base.now_label}). `) : ""}The gap is distance: longest run ${longest != null ? `${fmtMi(longest)} mi` : "unknown"}, the plan builds it to ${fmtMi(need)} mi. About ${weeksText(w)}.`;
  else {
    const big = w[0] >= 26 ? `a big jump: roughly ${Math.round(w[0] / 4.35)}–${Math.round(w[1] / 4.35)} months` : `about ${weeksText(w)}`;
    base.text = `From ~${formatDuration(now)} this is ${big}.${base.checkpoints.length ? ` Checkpoints: ${base.checkpoints.map((c) => c.label.split(" ")[0]).join(", then ")}.` : ""}`;
  }
  if (g.target_date && !a) base.text += base.feasibility === "on_track" ? " On track for your date." : base.feasibility === "stretch" ? " Your date is a stretch." : " Your date looks too soon for this.";
  return base;
}

// ─── Volume summary (what the effort slider means; spec §2.3) ───────────

export interface VolumeInfo {
  difficulty: Difficulty;
  label: string;
  weekly_growth_pct: number;
  long_run_target_mi: number | null;
  easy_day_mi: [number, number] | null;
  interval_reps: number | null;
  tempo_work_mi: number | null;
  text: string;
}
export function volumeInfo(g: GenContext, weekIndex: number): VolumeInfo {
  const s = g.settings;
  const weeks = planWeeks(s, g.profile, g.paces, Math.max(weekIndex + 1, 26));
  const wk = weeks[Math.min(weekIndex, weeks.length - 1)];
  const focus = focusOf(s.goals);
  const k = VOLUME_KNOBS[s.difficulty];
  const peakV = Math.max(...weeks.map((w) => w.volume_mi));
  const longShare = (focus === "mile" || focus === "5k" ? 0.25 : 0.3) * k.long;
  const longCap = (longRunCapS(focus, s.difficulty) / easyMid(g.paces)) | 0;
  const longOk = weeks.some((w) => w.long) && s.runs_per_week >= 2;
  const longTarget = longOk ? Math.max(2, round05(Math.min(peakV * longShare, longCap))) : null;
  const days = wk ? generateDays(g, wk.monday, addDays(wk.monday, 6), []).map((d) => d.day) : [];
  const easy = days.filter((d) => d.kind === "easy" && !d.flex).map((d) => d.distance_mi);
  const sz = sessionSizes(wk?.volume_mi ?? 0, focus, s.difficulty, wk?.phase ?? "rolling");
  const hasIv = days.some((d) => d.kind === "intervals");
  const hasTempo = days.some((d) => d.kind === "tempo");
  const label = DIFFICULTY_LABEL[s.difficulty];
  const parts = [`weekly miles grow up to ~${Math.round(k.growth * 100)}% a week`];
  if (longTarget) parts.push(`long run builds to ${fmtMi(longTarget)} mi`);
  if (easy.length) parts.push(`easy days ${fmtMi(Math.min(...easy))}${Math.max(...easy) > Math.min(...easy) ? `–${fmtMi(Math.max(...easy))}` : ""} mi`);
  if (hasIv) parts.push(`intervals ${sz.reps} × ${repLabel(sz.rep_mi)}`);
  else if (hasTempo) parts.push(`tempo ${fmtMi(sz.tempo_work_mi)} mi`);
  return {
    difficulty: s.difficulty,
    label,
    weekly_growth_pct: Math.round(k.growth * 1000) / 10,
    long_run_target_mi: longTarget,
    easy_day_mi: easy.length ? [Math.min(...easy), Math.max(...easy)] : null,
    interval_reps: hasIv ? sz.reps : null,
    tempo_work_mi: hasTempo ? sz.tempo_work_mi : null,
    text: `${label}: ${parts.join(", ")}.`,
  };
}

// ─── Effort guess (RPE) and learning (spec §9) ───────────────────────────

export const EFFORT_TYPES = ["easy", "long", "quality"] as const;
export type EffortType = (typeof EFFORT_TYPES)[number];
export const effortTypeFor = (k: string): EffortType | null =>
  k === "walk" ? null : k === "easy" ? "easy" : k === "long" ? "long" : "quality";
export const EFFORT_MIN_SAMPLES = 3;
export const EFFORT_ALPHA = 0.3;
export const EFFORT_MAX_OFFSET = 4;
/** Rated this far from the guess counts as a signal (fatigue above, progression below). */
export const EFFORT_SIGNAL_DELTA = 2;

export interface EffortFeatures {
  has_hr: boolean | null;
  avg_hr: number | null;
  peak_hr: number | null;
  avg_hr_zone: number | null;
  peak_hr_zone: number | null;
  time_in_zones_s: number[] | null;
  avg_pace_s: number | null;
  predicted_pace_s: number | null;
  pace_vs_predicted_pct: number | null;
  hr_drift_pct: number | null;
  duration_s: number | null;
  walk_fraction: number | null;
}
export function normalizeEffortFeatures(raw: unknown): EffortFeatures {
  if (raw != null && (typeof raw !== "object" || Array.isArray(raw))) throw new EngineError("invalid_effort", { field: "features" });
  if (JSON.stringify(raw ?? {}).length > 4096) throw new EngineError("invalid_effort", { field: "features" });
  const r = (raw ?? {}) as Record<string, unknown>;
  const n = (k: string, lo: number, hi: number) => {
    const v = r[k];
    if (v == null) return null;
    const x = Number(v);
    if (!Number.isFinite(x) || x < lo || x > hi) throw new EngineError("invalid_effort", { field: k });
    return Math.round(x * 100) / 100;
  };
  let zones: number[] | null = null;
  if (r.time_in_zones_s != null) {
    if (!Array.isArray(r.time_in_zones_s) || r.time_in_zones_s.length !== 5) throw new EngineError("invalid_effort", { field: "time_in_zones_s" });
    zones = r.time_in_zones_s.map((x) => {
      const v = Number(x);
      if (!Number.isFinite(v) || v < 0 || v > 86_400) throw new EngineError("invalid_effort", { field: "time_in_zones_s" });
      return Math.round(v);
    });
  }
  return {
    has_hr: r.has_hr == null ? null : Boolean(r.has_hr),
    avg_hr: n("avg_hr", 30, 240),
    peak_hr: n("peak_hr", 30, 240),
    avg_hr_zone: n("avg_hr_zone", 0, 5),
    peak_hr_zone: n("peak_hr_zone", 0, 5),
    time_in_zones_s: zones,
    avg_pace_s: n("avg_pace_s", 120, 3600),
    predicted_pace_s: n("predicted_pace_s", 120, 3600),
    pace_vs_predicted_pct: n("pace_vs_predicted_pct", -60, 200),
    hr_drift_pct: n("hr_drift_pct", -50, 100),
    duration_s: n("duration_s", 0, 86_400),
    walk_fraction: n("walk_fraction", 0, 1),
  };
}

export interface Calibration {
  effort_type: EffortType;
  offset: number;
  samples: number;
  applied: boolean;
}
/** EWMA (α 0.3) of rating − raw guess over rated runs, oldest first; applied from 3 samples. */
export function calibrationFrom(type: EffortType, rated: { raw_guess: number; user_rating: number }[]): Calibration {
  let off = 0;
  rated.forEach((r, i) => {
    const d = r.user_rating - r.raw_guess;
    off = i === 0 ? d : EFFORT_ALPHA * d + (1 - EFFORT_ALPHA) * off;
  });
  off = Math.round(clamp(off, -EFFORT_MAX_OFFSET, EFFORT_MAX_OFFSET) * 10) / 10;
  return { effort_type: type, offset: rated.length ? off : 0, samples: rated.length, applied: rated.length >= EFFORT_MIN_SAMPLES };
}
export function servedGuess(raw: number, cal: Calibration | null): { offset: number; guess: number } {
  const offset = cal?.applied ? cal.offset : 0;
  return { offset, guess: clamp(Math.round(raw + offset), 1, 10) };
}
export function rpeLabel(n: number): string {
  return n <= 2 ? "very easy" : n <= 4 ? "easy" : n <= 6 ? "moderate" : n <= 8 ? "hard" : n === 9 ? "very hard" : "max";
}
/** One-line "why" for the guess, from the phone's features (template, not a model). */
export function effortReason(f: EffortFeatures, runType: string): string {
  const parts: string[] = [];
  if (f.has_hr !== false && f.peak_hr_zone != null && f.avg_hr_zone != null) {
    const hard = runType !== "easy" && runType !== "long";
    if (hard && f.peak_hr_zone >= 4) parts.push(`HR reached zone ${Math.floor(f.peak_hr_zone)}${hard ? " on the hard parts" : ""}`);
    else parts.push(`HR averaged zone ${Math.max(1, Math.round(f.avg_hr_zone))}`);
  } else if (f.has_hr === false) parts.push("No heart rate, so this is from pace and time");
  if (f.pace_vs_predicted_pct != null && Math.abs(f.pace_vs_predicted_pct) >= 3)
    parts.push(`pace was ${Math.round(Math.abs(f.pace_vs_predicted_pct))}% ${f.pace_vs_predicted_pct < 0 ? "faster" : "slower"} than your fitness predicts`);
  if (f.hr_drift_pct != null && f.hr_drift_pct >= 5) parts.push(`HR drifted up ${Math.round(f.hr_drift_pct)}%`);
  if (f.walk_fraction != null && f.walk_fraction >= 0.15) parts.push(`${Math.round(f.walk_fraction * 100)}% walking`);
  if (!parts.length && f.duration_s) parts.push(`${Math.round(f.duration_s / 60)} minutes at a steady effort`);
  const t = parts.join(", ");
  return t ? `${t[0].toUpperCase()}${t.slice(1)}.` : "From the run's pace and time.";
}

export interface RatedEffort {
  workout_id: string;
  local_date: string;
  effort_type: EffortType;
  guess: number;
  user_rating: number;
  /** The plan day's kind (easy, long, tempo, intervals…): what the run was MEANT to feel like (`targetRpe`). */
  run_type?: string | null;
}

/**
 * What a rating is judged against (#20, Nov 29 2026): the run type's TARGET RPE (Foster 2001), not the
 * calibrated guess. Calibration pulls the guess toward the runner's ratings, so "too easy" used to
 * erase itself after three ratings. No target known → the guess, as before.
 */
const ratingBaseline = (r: RatedEffort) => targetRpe(r.run_type) ?? r.guess;

/** 3 of the last 4 rated runs of `type` at ≤ target − 2 (newest first input). */
export function progressionSignal(recentNewestFirst: RatedEffort[], type: EffortType): boolean {
  const last4 = recentNewestFirst.filter((r) => r.effort_type === type).slice(0, 4);
  return last4.filter((r) => r.user_rating <= ratingBaseline(r) - EFFORT_SIGNAL_DELTA).length >= 3;
}

/** Rated ≥ 2 harder than the run was meant to feel → ease the next hard day in the coming 7 days (proposal only). */
export function effortFatigueProposal(ctx: AdaptContext, rated: RatedEffort): ProposalDraft | null {
  if (rated.user_rating < ratingBaseline(rated) + EFFORT_SIGNAL_DELTA) return null;
  const next = dateRange(addDays(ctx.today, 1), addDays(ctx.today, 7)).find((d) => {
    const x = ctx.days.get(d);
    return x?.is_hard && (x.kind === "tempo" || x.kind === "intervals") && !ctx.pendingDates.has(d);
  });
  if (!next) return null;
  const day = ctx.days.get(next)!;
  const pf = clamp(round2((day.spec.pace_factor ?? 1) * 1.03), 0.85, 1.15);
  const after =
    day.kind === "intervals"
      ? rebuild(day, { reps: Math.max(2, Math.round((day.spec.reps ?? 4) * 0.75)), distance_mi: null, pace_factor: pf }, ctx.bctx)
      : rebuild(day, { work_mi: Math.max(0.5, round025((day.spec.work_mi ?? 1) * 0.75)), distance_mi: null, pace_factor: pf }, ctx.bctx);
  return {
    kind: "effort_fatigue",
    title: `Lighter ${weekdayName(next)}: ${after.title}`,
    reason: `You rated ${weekdayName(rated.local_date)}'s run ${rated.user_rating}/10, harder than the ${ratingBaseline(rated)}/10 it was meant to feel. ${weekdayName(next)}'s session gets a little lighter.`,
    changes: [{ local_date: next, after }],
    goal_impact: null,
    deviation_reason: null,
    dedupe_key: `effort_fatigue:${rated.workout_id}`,
  };
}

// ── The runner's note about a run (Dec 6 2026) ──

const BODY_PARTS: [RegExp, string][] = [
  [/achill/i, "achilles"], [/\bcal(f|ves)\b/i, "calves"], [/\bshin/i, "shins"], [/\bknee/i, "knees"], [/\bhip/i, "hips"],
  [/\bankle/i, "ankles"], [/\bfoot|\bfeet|\bplantar|\barch\b/i, "feet"], [/hamstring/i, "hamstrings"], [/\bquad/i, "quads"],
  [/\bback\b/i, "back"], [/\bglute/i, "glutes"],
];
const HURT = /\b(hurt|hurts|hurting|pain|painful|sore|ache|aching|achy|tight|strain|injur|tweak|twing|feeling it|niggle)/i;
const TIRED = /\b(tired|exhaust|fatigu|no energy|sluggish|dead legs|heavy legs|wiped|gassed|drained|didn'?t have it|ran out|ended (it )?early|stopped early|cut it short)/i;

export interface NoteSignal { parts: string[]; hurt: boolean; tired: boolean }

/** What a note says about the body: the parts named with a hurt word, and tiredness. */
export function noteSignal(note: string): NoteSignal {
  const hurt = HURT.test(note);
  const parts = hurt ? BODY_PARTS.filter(([re]) => re.test(note)).map(([, p]) => p) : [];
  return { parts: [...new Set(parts)], hurt, tired: TIRED.test(note) };
}

/**
 * A sore body part or a tired note → the next hard session in the next 3 days becomes an easy run of the
 * same distance (a body part), or lighter like `effortFatigueProposal` (tired only). A proposal: the runner
 * decides. None when nothing hard is coming up.
 */
export function noteLighterProposal(ctx: AdaptContext, workoutId: string, ranOn: string, sig: NoteSignal): ProposalDraft | null {
  const next = dateRange(addDays(ctx.today, 1), addDays(ctx.today, 3)).find((d) => {
    const x = ctx.days.get(d);
    return x?.is_hard && x.kind !== "race" && !ctx.pendingDates.has(d);
  });
  if (!next) return null;
  const day = ctx.days.get(next)!;
  const said = sig.parts.length ? `You said your ${listWords(sig.parts)} ${sig.parts.length > 1 || sig.parts[0].endsWith("s") ? "were" : "was"} sore` : "You said you were tired";
  const after = sig.parts.length
    ? rebuild(day, { kind: "easy", distance_mi: Math.max(1, round025(Math.min(day.distance_mi, 3))), reps: null, rep_mi: null, rep_s: null, work_mi: null, recover_s: null, pace_factor: null, strides: null, for_goal: null, test: null }, ctx.bctx)
    : day.kind === "intervals"
      ? rebuild(day, { reps: Math.max(2, Math.round((day.spec.reps ?? 4) * 0.75)), distance_mi: null, pace_factor: clamp(round2((day.spec.pace_factor ?? 1) * 1.03), 0.85, 1.15) }, ctx.bctx)
      : rebuild(day, { work_mi: Math.max(0.5, round025((day.spec.work_mi ?? 1) * 0.75)), distance_mi: null, pace_factor: clamp(round2((day.spec.pace_factor ?? 1) * 1.03), 0.85, 1.15) }, ctx.bctx);
  return {
    kind: "effort_fatigue",
    title: sig.parts.length ? `Easy ${weekdayName(next)} instead of ${day.title}` : `Lighter ${weekdayName(next)}: ${after.title}`,
    reason: `${said} after ${weekdayName(ranOn)}'s run. ${sig.parts.length ? `${weekdayName(next)}'s ${day.title} becomes an easy run so it can settle.` : `${weekdayName(next)}'s session gets a little lighter.`}`,
    changes: [{ local_date: next, after }],
    goal_impact: null,
    deviation_reason: null,
    dedupe_key: `effort_note:${workoutId}`,
  };
}

/** Flamey's short answer to a note (plain, no medical claims). */
export function noteReply(sig: NoteSignal | null, afterLong: boolean, lighterDay: string | null): string {
  if (!sig || (!sig.parts.length && !sig.tired && !sig.hurt)) return "Thanks, I'll keep that in mind for your next runs.";
  const parts: string[] = ["Thanks for telling me."];
  if (afterLong) parts.push("A hard run the day after your long run is a tough ask.");
  if (sig.parts.length) parts.push(`Sore ${listWords(sig.parts)} ${sig.parts.length > 1 || sig.parts[0].endsWith("s") ? "are" : "is"} worth backing off for.`);
  else if (sig.tired) parts.push("Some days the legs just aren't there; one run doesn't change your fitness.");
  parts.push(lighterDay ? `I've suggested an easier ${lighterDay}: it's yours to accept.` : "Keep the next runs easy.");
  if (sig.parts.length) parts.push("If it still hurts in a few days, or hurts to walk, rest it.");
  return parts.join(" ");
}

/**
 * Repeatedly easier than the run type's target → that type's paces 3% faster for 14 days (rule 20 step),
 * per day. Only that type's days: an easy run feeling easy says nothing about interval paces, and easy
 * paces are HR-governed (a plan-wide factor used to speed up everything).
 */
export function effortProgressionProposal(ctx: AdaptContext, type: EffortType, lastWorkoutId: string): ProposalDraft | null {
  const step = -0.03;
  const changes: ProposedChange[] = [];
  for (const d of dateRange(addDays(ctx.today, 1), addDays(ctx.today, 14))) {
    const day = ctx.days.get(d);
    if (!day || day.kind === "walk" || day.kind === "race" || ctx.pendingDates.has(d)) continue;
    if (effortTypeFor(day.kind) !== type) continue;
    const pf = clamp(round2((day.spec.pace_factor ?? 1) * (1 + step)), 0.85, 1.15);
    if (pf === (day.spec.pace_factor ?? 1)) continue;
    changes.push({ local_date: d, after: rebuild(day, { pace_factor: pf }, ctx.bctx) });
  }
  if (!changes.length) return null;
  const est = estimateFor(ctx.bctx.paces.vdot, 3.10686);
  const what = type === "quality" ? "hard sessions" : type === "long" ? "long runs" : "easy runs";
  return {
    kind: "effort_progression",
    title: "Faster paces: it's feeling easier",
    reason: `3 of your last 4 ${what} felt at least 2 points easier than they're meant to. Their paces move 3% faster for the next two weeks.`,
    changes,
    goal_impact: type === "quality" ? { label: "5K estimate", before_s: est, after_s: Math.round(est * (1 + step)) } : null,
    deviation_reason: null,
    dedupe_key: `effort_prog:${lastWorkoutId}`,
  };
}

// ─── Coach "options" (the tool the model picks from) ──────────────────────

export type OptionIntent = "easier" | "shorter" | "longer" | "harder" | "swap_walk" | "move_key" | "fit_time";
export function optionsFor(
  ctx: AdaptContext,
  date: string,
  intent: OptionIntent,
  extra: { minutes?: number; to_date?: string } = {},
): { label: string; changes: ProposedChange[] }[] {
  const day = ctx.days.get(date);
  if (!day) return [];
  const cands: { label: string; changes: ProposedChange[] }[] = [];
  const add = (label: string, changes: ProposedChange[]) => cands.push({ label, changes });
  const r = (patch: Partial<DaySpec>) => rebuild(day, patch, ctx.bctx);
  switch (intent) {
    case "easier":
      if (day.is_hard) {
        add(`Easy ${fmtMi(round05(day.distance_mi))} mi`, [{ local_date: date, after: r({ kind: "easy", distance_mi: Math.max(1, round05(day.distance_mi)), reps: null, work_mi: null, rep_mi: null }) }]);
        if (day.kind === "intervals" && (day.spec.reps ?? 0) > 3) add(`${(day.spec.reps ?? 4) - 2} reps instead of ${day.spec.reps}`, [{ local_date: date, after: r({ reps: (day.spec.reps ?? 4) - 2, distance_mi: null }) }]);
        if (day.kind === "tempo") add("Shorter tempo", [{ local_date: date, after: r({ work_mi: Math.max(0.5, round025((day.spec.work_mi ?? 1) * 0.75)) }) }]);
      }
      for (const f of [1.03, 1.05]) if (day.kind !== "walk") add(`Same run, ${Math.round((f - 1) * 100)}% gentler paces`, [{ local_date: date, after: r({ pace_factor: clamp((day.spec.pace_factor ?? 1) * f, 0.85, 1.15) }) }]);
      break;
    case "shorter":
      for (const f of [0.9, 0.75, 0.5]) if (day.kind === "easy" || day.kind === "long") add(`${fmtMi(Math.max(1, round05(day.distance_mi * f)))} mi`, [{ local_date: date, after: r({ distance_mi: Math.max(1, round05(day.distance_mi * f)) }) }]);
      if (day.kind === "intervals") add("Fewer reps", [{ local_date: date, after: r({ reps: Math.max(2, (day.spec.reps ?? 4) - 2), distance_mi: null }) }]);
      if (day.kind === "tempo") add("Shorter tempo", [{ local_date: date, after: r({ work_mi: Math.max(0.5, round025((day.spec.work_mi ?? 1) * 0.66)), distance_mi: Math.max(1, round05(day.distance_mi * 0.75)) }) }]);
      break;
    case "longer": {
      const limit = spikeLimit(date, historyFor(ctx, ctx.days));
      for (const f of [1.1, 1.2, 1.5]) {
        const d = Math.min(limit, round05(day.distance_mi * f));
        if (d > day.distance_mi && (day.kind === "easy" || day.kind === "long")) add(`${fmtMi(d)} mi`, [{ local_date: date, after: r({ distance_mi: d }) }]);
      }
      break;
    }
    case "harder":
      for (const f of [0.98, 0.97]) if (day.kind !== "walk") add(`${Math.round((1 - f) * 100)}% faster paces`, [{ local_date: date, after: r({ pace_factor: clamp((day.spec.pace_factor ?? 1) * f, 0.85, 1.15) }) }]);
      if (day.kind === "intervals") add("One more rep", [{ local_date: date, after: r({ reps: (day.spec.reps ?? 4) + 1, distance_mi: null }) }]);
      if (day.kind === "easy") add("Add strides", [{ local_date: date, after: r({ strides: true }) }]);
      break;
    case "swap_walk":
      if (day.kind !== "walk" && day.kind !== "race") add("Walk day", [{ local_date: date, after: buildDay({ kind: "walk" }, ctx.bctx, { phase: day.phase, week_index: day.week_index, flex: day.flex }) }]);
      for (let i = 1; i <= 3; i++) {
        const d2 = addDays(date, i);
        const other = ctx.days.get(d2);
        if (day.kind !== "walk" && other?.kind === "walk" && ctx.settings.walk_mode !== "fixed")
          add(`Walk today, run ${weekdayName(d2)}`, [
            { local_date: date, after: buildDay({ kind: "walk" }, ctx.bctx, { phase: day.phase, week_index: day.week_index }) },
            { local_date: d2, after: buildDay(day.spec, ctx.bctx, { phase: other.phase, week_index: other.week_index }) },
          ]);
      }
      break;
    case "move_key": {
      const targets = extra.to_date ? [extra.to_date] : dateRange(addDays(date, 1), addDays(date, 6));
      for (const d2 of targets) {
        const other = ctx.days.get(d2);
        if (!day.is_key || !other || other.is_key || d2 < ctx.today) continue;
        add(`Move to ${weekdayName(d2)}`, [
          { local_date: date, after: buildDay(other.kind === "walk" ? { kind: "walk" } : { kind: "easy", distance_mi: Math.max(1, other.distance_mi) }, ctx.bctx, { phase: day.phase, week_index: day.week_index }) },
          { local_date: d2, after: buildDay(day.spec, ctx.bctx, { phase: other.phase, week_index: other.week_index }) },
        ]);
      }
      break;
    }
    case "fit_time": {
      const m = extra.minutes ?? 30;
      const p = checkinProposal(ctx, { local_date: date, time_available_min: m }, 0);
      if (p) add(p.title, p.changes);
      break;
    }
  }
  return cands.filter((c) => validateChanges(ctx, c.changes).ok);
}

// ─── Rules table → validator ids + the coach model's rules text ───────────
//
// ONE table (audit #13): every rule the coach is told about names the
// validator checks that enforce it, and the rules text is generated from it,
// so the prompt can't promise a rule the code doesn't check (or forbid what
// the code allows). `run-plans-v2-check` asserts every `checks` id is in
// IMPLEMENTED_CHECKS.

export interface PlanRule {
  id: string;
  level: "hard" | "convention";
  /** S strong, M moderate, C convention (evidence grade). */
  evidence: "S" | "M" | "C";
  text: string;
  /** Validator rule codes (Violation.rule / Deviation.rule) that enforce it. */
  checks: string[];
}
/** Every rule code `violationsIn` / `deviationsIn` can emit. */
export const IMPLEMENTED_CHECKS = new Set([
  "spike_guard", "no_back_to_back_hard",
  "ramp", "ramp_30", "long_run_share", "long_run_minutes", "taper", "today_small_change",
  "hard_cap", "hard_next_to_long", "hard_count", "quality_cap", "easy_share",
]);

export const PLAN_RULES: PlanRule[] = [
  { id: "spike", level: "hard", evidence: "M", checks: ["spike_guard"], text: "Spike guard: no run more than 10% longer than the longest run of the past 30 days (planned runs before it count as done). A race is exempt; a retest is not." },
  { id: "b2b", level: "hard", evidence: "C", checks: ["no_back_to_back_hard"], text: "No two hard days in a row (tempo, intervals, race, calibration), whatever the week's size." },
  { id: "1", level: "convention", evidence: "M", checks: ["taper"], text: "Phases: base (>=4 wk) -> build -> peak (2-3 wk) -> taper. Pyramidal (more threshold) in build, polarized near the race. No date or 'just improve': rolling 3-up/1-down, retest every 6-8 weeks; with ONE hard session a week, weeks alternate tempo and intervals." },
  { id: "2", level: "convention", evidence: "M", checks: [], text: "Cutback every 4th week (3rd for age 50+ or new runners): volume -25%, keep one short quality session." },
  { id: "3", level: "convention", evidence: "S", checks: ["easy_share", "hard_count", "hard_cap"], text: "~80% of running time easy (Seiler 2010). Hard sessions/week = the smallest of: runs/week (1-3 -> 1, 4-5 -> 2, 6-7 -> 2, 3 if experienced), level (new 0 with strides, novice 1, intermediate 2, experienced 3) and volume (<8 mi/wk -> 1, <20 -> 2, else 3); cap 3; >=1 easy or walk day between hard days. With >=2 hard days and a shorter secondary goal, one is always intervals. You may propose a different count with a reason; the plan_patch lever hard_sessions changes it for the plan." },
  { id: "levels", level: "convention", evidence: "M", checks: [], text: "Levels come from history (Videbaek 2015), re-checked weekly: new < 8 weeks running; intermediate >= 26 weeks and (>= 150 lifetime mi or a 5 mi run) and >= 8 mi/week chronic; experienced >= 1 year, >= 20 mi/week and a 10 mi run. Upgrades need 2 checks in a row; no automatic downgrades." },
  { id: "4", level: "convention", evidence: "M", checks: ["quality_cap"], text: "Quality caps: threshold <=10% of weekly volume, VO2max intervals <=8% (4-6 reps of the longest rep that fits: 400m-1 mi), reps <=5%." },
  { id: "5", level: "convention", evidence: "M", checks: ["ramp", "ramp_30"], text: "Weekly progression by difficulty: 5/7.5/10/12% a week, capped at 1.5/2/2.5/3 mi; at least +1 mi/week under 10 mi/week; never >30% (Nielsen 2014); hold a week after any jump. Week 1 starts at chronic load (the tolerated weeks: max of 4-week mean, median, best 3 of 6) x 0.9/1.0/1.05/1.2." },
  { id: "6", level: "convention", evidence: "S", checks: ["long_run_share", "long_run_minutes"], text: "Long run first: 30% of the week (25% for mile/5K) and never below 70% of the longest run of the past 30 days; <=40% of the week; <=150 min (165 for a half at difficulty 4, 180 for a marathon)." },
  { id: "easy", level: "convention", evidence: "C", checks: [], text: "Easy runs >= max(1.5 mi, 20 min) when the week allows; the day after a hard session is a recovery run: the bottom of zone 2 (zone 2's floor − 2 up to its middle + 1)." },
  { id: "7", level: "convention", evidence: "C", checks: [], text: "Walk days count ~0.5x load per mile toward chronic load." },
  { id: "8", level: "convention", evidence: "M", checks: [], text: "ACWR: monitor only; warn above 1.5; never the sole reason." },
  { id: "9", level: "convention", evidence: "S", checks: ["taper"], text: "Taper: mile/5K 5-7 d, 10K 7-10 d, half 10-14 d, marathon 14-21 d; cut volume 41-60% progressively, keep intensity and frequency." },
  { id: "10", level: "convention", evidence: "C", checks: [], text: "Missed easy run: drop it, don't redistribute." },
  { id: "11", level: "convention", evidence: "C", checks: ["hard_next_to_long"], text: "Missed key workout: move it only if it keeps >=1 easy day each side and >=2 days before the next key session; otherwise drop." },
  { id: "12", level: "convention", evidence: "C", checks: [], text: "Missed long run: move within the week if rule 11 allows; else drop and keep the next long run at the previous length." },
  { id: "13", level: "convention", evidence: "M", checks: [], text: "Time off: <=5 d resume; 6-28 d week 1 at 50% easy only, week 2 at 75%; >4 wk restart at 33% and rebuild under rule 5." },
  { id: "14", level: "convention", evidence: "M", checks: [], text: "Max HR: observed max (highest clean 5-s HR in a hard effort, last 12 months) over Tanaka. Never 220 - age." },
  { id: "15", level: "convention", evidence: "M", checks: [], text: "Zones: LTHR (30-min test) if available, else HR reserve (Karvonen, measured resting HR), else %HRmax. Easy ceiling ~ <=89% LTHR ~ <=70% HRR ~ <=80% HRmax; zone 2 also has a floor (a walk is not zone 2). No monitor: talk test." },
  { id: "16", level: "convention", evidence: "M", checks: [], text: "HR scoring ignores the first 90 s of each rep and the first 5 min of a run; reps <2 min on pace only; long easy runs or heat: hold HR, let pace slow." },
  { id: "17", level: "convention", evidence: "M", checks: [], text: "Fitness estimate: steady segments >=3 min from full HR + pace samples, never split averages. Endurance paces (easy, long, threshold, race estimates) come from 5K-and-longer efforts; short all-out efforts (a mile) move interval pace 30% and stride/rep pace 60% of the way to their VDOT (at most +4 / +8)." },
  { id: "18", level: "convention", evidence: "C", checks: [], text: "Calibration only when history is thin: beginners a 1-mile time trial + an easy talk-test run; intermediate a 3K/5K; a 30-min LTHR test (built by time) only if they can already run 30 min. Tests are paced from current fitness, never the goal pace." },
  { id: "19", level: "convention", evidence: "M", checks: [], text: "Run/walk: beginners 1:00 run / 1:00-2:00 walk; walk when over the easy ceiling, run again when HR drops 10 bpm." },
  { id: "20", level: "convention", evidence: "M", checks: ["today_small_change"], text: "Pace updates: up after a race/test or 3+ sessions 3-5% faster at the same or lower HR; down after 2+ sessions >5% slow or after time off. Today's changes stay small (about +-10%); bigger changes target later days." },
  { id: "21", level: "convention", evidence: "M", checks: [], text: "Fatigue: 7-day HRV below baseline, or resting HR +5-7 bpm for 3+ days -> next hard session becomes easy." },
  { id: "22", level: "convention", evidence: "C", checks: [], text: "Calorie goal: 150 min/week moving (stretch 225+), volume over intensity, <=1 interval session/week. Never give diet or calorie-deficit advice; never adjust runs based on weight." },
  { id: "23", level: "convention", evidence: "M", checks: [], text: "Goal templates: mile/5K intervals + strides, long run <=25%; half threshold-focused with intervals for a shorter secondary goal; marathon volume + long runs + MP work." },
  { id: "24", level: "convention", evidence: "C", checks: [], text: "Grade = 40% completion, 40% time in target band, 20% consistency." },
  { id: "rpe", level: "convention", evidence: "M", checks: [], text: "Effort ratings (RPE 1-10, Foster 2001): rated >=2 harder than expected = a fatigue signal; repeatedly >=2 easier on one run type = a progression signal. Both may only lead to proposals." },
  { id: "goals", level: "convention", evidence: "C", checks: [], text: "The PRIMARY goal drives volume, long run and phases; the SECONDARY gets at most one compatible speed session a week inside the hard-session count (or strides when there is only 1 hard session). Estimates and checkpoints come from the tools (goals[].estimate)." },
  { id: "levers", level: "convention", evidence: "C", checks: [], text: "Plan-level changes go in plan_patch.levers (start_weekly_mi, growth_mi, hard_sessions, long_target_mi) or plan_patch.zone_refresh; they persist past the 14-28 day window and undo cleanly. Cite rule ids and evidence values from the context for every proposal." },
];
export const PLAN_RULE_IDS = new Set(PLAN_RULES.map((r) => r.id));

export const COACH_RULES_TEXT = `Mile A Day Run Plans: training rules (research-backed; S strong, M moderate, C convention). Cite rules by id.
HARD rules (code rejects any proposal that breaks them):
${PLAN_RULES.filter((r) => r.level === "hard").map((r) => `- [${r.id}] (${r.evidence}) ${r.text}`).join("\n")}
Conventions (you may deviate with a stated reason):
${PLAN_RULES.filter((r) => r.level === "convention").map((r) => `[${r.id}] (${r.evidence}) ${r.text}`).join("\n")}
Never state a number the tools didn't compute. Never give medical or dosing advice; pain and illness are the runner's call.`;

// ─── Flexible plans (Dec 2 2026, /p/mad-run-plans-flex-contract) ───────────

export const SCHEDULE_MODES = ["fixed", "flexible"] as const;
export type ScheduleMode = (typeof SCHEDULE_MODES)[number];
export const PATTERN_KINDS = ["rest", "busy", "no_hard"] as const;
export type PatternKind = (typeof PATTERN_KINDS)[number];
export const MAX_PATTERNS = 14;
export const MAX_DAY_NOTES = 30;
export const MAX_NOTE_CHARS = 120;
export const MAX_BUSY_DAYS = 5;
export interface SchedulePattern {
  id: string;
  weekday: number;
  kind: PatternKind;
  note: string | null;
  source: "user" | "coach";
  created_at: string;
}
export interface DayNote {
  local_date: string;
  kind: PatternKind;
  note: string | null;
}
export interface Schedule {
  mode: ScheduleMode;
  /** Fixed plans only (0 = Mon). Flexible stores []. */
  busy_days: number[];
  patterns: SchedulePattern[];
  day_notes: DayNote[];
}

/** The stored `run_plans.schedule` JSON, normalized: `{}` (old plans) = fixed, nothing set. Drops anything malformed. */
export function normalizeSchedule(raw: unknown): Schedule {
  const r = raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, any>) : {};
  const mode: ScheduleMode = r.mode === "flexible" ? "flexible" : "fixed";
  const wd = (x: unknown) => Number.isInteger(x) && (x as number) >= 0 && (x as number) <= 6;
  const busy = mode === "fixed" && Array.isArray(r.busy_days) ? [...new Set(r.busy_days.filter(wd) as number[])].sort((a, b) => a - b).slice(0, MAX_BUSY_DAYS) : [];
  const note = (x: unknown) => (typeof x === "string" && x.trim() ? x.trim().slice(0, MAX_NOTE_CHARS) : null);
  const patterns = (Array.isArray(r.patterns) ? r.patterns : [])
    .filter((p: any) => p && typeof p.id === "string" && wd(p.weekday) && PATTERN_KINDS.includes(p.kind))
    .slice(0, MAX_PATTERNS)
    .map((p: any) => ({ id: p.id, weekday: p.weekday, kind: p.kind, note: note(p.note), source: p.source === "coach" ? "coach" : "user", created_at: typeof p.created_at === "string" ? p.created_at : "" }) as SchedulePattern);
  const day_notes = (Array.isArray(r.day_notes) ? r.day_notes : [])
    .filter((n: any) => n && isIsoDate(n.local_date) && PATTERN_KINDS.includes(n.kind))
    .slice(0, MAX_DAY_NOTES)
    .map((n: any) => ({ local_date: n.local_date, kind: n.kind, note: note(n.note) }) as DayNote)
    .sort((a: DayNote, b: DayNote) => a.local_date.localeCompare(b.local_date));
  return { mode, busy_days: busy, patterns, day_notes };
}

/** Weekday sets the generator honours: `avoid` = no hard / long (busy days, busy + no_hard patterns), `busy` = easy ≤ 30 min, `rest` = walk. */
export function scheduleWeekdays(sch: Schedule | null | undefined): { avoid: Set<number>; busy: Set<number>; rest: Set<number> } {
  const avoid = new Set<number>(), busy = new Set<number>(), rest = new Set<number>();
  if (!sch) return { avoid, busy, rest };
  if (sch.mode === "fixed") for (const d of sch.busy_days) (avoid.add(d), busy.add(d));
  for (const p of sch.patterns) {
    if (p.kind === "rest") rest.add(p.weekday);
    else {
      avoid.add(p.weekday);
      if (p.kind === "busy") busy.add(p.weekday);
    }
  }
  return { avoid, busy, rest };
}

/** A busy day's easy run: 30 minutes at the easy pace, at least 1 mi (quarter miles). */
export function busyCapMi(p: Paces): number {
  return Math.max(MIN_RUN_MI, Math.floor((1800 / easyMid(p)) * 4) / 4);
}

/** What a date allows on a flexible plan: its day note, else its weekday's pattern (rest > busy > no_hard). */
export function constraintFor(sch: Schedule, date: string): PatternKind | null {
  const n = sch.day_notes.find((x) => x.local_date === date);
  if (n) return n.kind;
  const ks = sch.patterns.filter((p) => p.weekday === weekdayIndex(date)).map((p) => p.kind);
  return ks.includes("rest") ? "rest" : ks.includes("busy") ? "busy" : ks.includes("no_hard") ? "no_hard" : null;
}

// ── Rest bank (derived at read, never stored) ──

export interface RestBank {
  days: number;
  progress: number;
  cap: number;
  earn_per_run: number;
  rest_days_per_week: number;
  used_this_week: number;
  /** Additive: days this week with no run and nothing in the bank. */
  missed_this_week: number;
  text: string;
}
export const REST_BANK_MIN_MI = 0.5;
/**
 * R = 7 − runs/week; each run day (≥ 0.5 mi) earns max(R, 1)/runs rest days;
 * a day without one spends 1 (or is a missed day when the bank is empty).
 * Cap max(R, 1) + 2 (≤ 6), so 7/6/5/3 runs a week cap at 3/3/4/6; the bank
 * starts at min(cap, max(R, 1)). Today counts once it has a run.
 */
export function restBank(runsPerWeek: number, startDate: string, today: string, milesByDate: Map<string, number>): RestBank {
  const rpw = clamp(Math.round(runsPerWeek), 1, 7);
  const R = 7 - rpw;
  const earn = Math.max(R, 1);
  const rate = earn / rpw;
  const cap = Math.min(earn + 2, 6);
  let bal = Math.min(cap, earn);
  let used = 0, missed = 0;
  const monday = weekStart(today);
  const ran = (d: string) => (milesByDate.get(d) ?? 0) >= REST_BANK_MIN_MI;
  if (startDate < today) {
    for (const d of dateRange(startDate, addDays(today, -1))) {
      if (ran(d)) bal = Math.min(cap, bal + rate);
      else if (bal >= 1 - 1e-9) {
        bal = Math.max(0, bal - 1);
        if (d >= monday) used++;
      } else if (d >= monday) missed++;
    }
  }
  if (today >= startDate && ran(today)) bal = Math.min(cap, bal + rate);
  const days = Math.floor(bal + 1e-9);
  const progress = days >= cap ? 0 : clamp(Math.round((bal - days) * 100) / 100, 0, 0.99);
  const every = Number.isInteger(rpw / earn) ? `1 every ${rpw / earn} run day${rpw / earn === 1 ? "" : "s"}` : `${earn} every ${rpw} run days`;
  return {
    days,
    progress,
    cap,
    earn_per_run: Math.round(rate * 10000) / 10000,
    rest_days_per_week: R,
    used_this_week: used,
    missed_this_week: missed,
    text: `${days} rest day${days === 1 ? "" : "s"} banked (up to ${cap}). You earn ${every}.`,
  };
}

// ── Zone 2 balance (last 28 days up to yesterday) ──

export interface Zone2Balance {
  window_days: number;
  planned_min: number;
  done_min: number;
  short_min: number;
  short_mi: number;
  /** Additive (Dec 2 2026): this week's (Mon–Sun) planned zone 2 minutes, and done so far. */
  week_planned_min: number;
  week_done_min: number;
  text: string;
}
const steadyMinutes = (day: Day) => day.segments.filter((sg) => sg.kind === "steady").reduce((a, sg) => a + (sg.duration_s ?? (sg.distance_mi ?? 0) * (sg.target_pace_s ?? 600)), 0) / 60;
/**
 * Planned = the easy / long / recovery days' steady minutes at target pace
 * (plus easy miles a flex pick dropped and couldn't fit, `flex_carry_mi`);
 * done = each such day's zone 2 seconds from its grade (`time_in_zone_s[1]`),
 * else its runs' moving minutes.
 */
export function zone2Balance(today: string, days: Map<string, Day>, runs: ActualRun[], zone2SecondsByDate: Map<string, number | null>, easyPaceS: number): Zone2Balance {
  const WINDOW = 28;
  let planned = 0, done = 0;
  for (const d of dateRange(addDays(today, -WINDOW), addDays(today, -1))) {
    const day = days.get(d);
    if (!day) continue;
    if (day.flex_carry_mi) planned += (day.flex_carry_mi * easyPaceS) / 60;
    if (day.kind !== "easy" && day.kind !== "long") continue;
    planned += steadyMinutes(day);
    const rs = runs.filter((r) => r.local_date === d);
    if (!rs.length) continue;
    const z2 = zone2SecondsByDate.get(d);
    done += (z2 != null ? z2 : rs.reduce((a, r) => a + (r.moving_s ?? r.duration_s), 0)) / 60;
  }
  const p = Math.round(planned), dn = Math.round(done);
  const short = Math.max(0, p - dn);
  // This week, all of it (a new plan has no past window yet: "0 of 0 min"
  // read as no zone 2 planned at all, Dec 2 2026).
  let wp = 0, wd = 0;
  const monday = weekStart(today);
  for (const d of dateRange(monday, addDays(monday, 6))) {
    const day = days.get(d);
    if (!day || (day.kind !== "easy" && day.kind !== "long")) continue;
    wp += steadyMinutes(day);
    if (d > today) continue;
    const rs = runs.filter((r) => r.local_date === d);
    if (!rs.length) continue;
    const z2 = zone2SecondsByDate.get(d);
    wd += (z2 != null ? z2 : rs.reduce((a, r) => a + (r.moving_s ?? r.duration_s), 0)) / 60;
  }
  const wpm = Math.round(wp), wdm = Math.round(wd);
  return {
    window_days: WINDOW,
    planned_min: p,
    done_min: dn,
    short_min: short,
    short_mi: round1((short * 60) / Math.max(240, easyPaceS)),
    week_planned_min: wpm,
    week_done_min: wdm,
    text: `Zone 2 this week: ${wdm} of ${wpm} min.${short > 0 ? ` ${short} min behind over the last 4 weeks.` : ""}`,
  };
}

// ── Week budget (flexible plans) ──

export interface WeekBudgetItem {
  local_date: string;
  kind: DayKind;
  title: string;
  distance_mi: number;
  is_key: boolean;
  status: "left" | "done" | "dropped" | "rest";
}
export interface WeekBudget {
  monday: string;
  items: WeekBudgetItem[];
  miles_planned: number;
  miles_done: number;
  text: string;
}
export function weekBudget(today: string, days: Map<string, Day>, runs: ActualRun[]): WeekBudget {
  const monday = weekStart(today);
  const items: WeekBudgetItem[] = [];
  for (const d of dateRange(monday, addDays(monday, 6))) {
    const day = days.get(d);
    if (!day) continue;
    for (const x of day.flex_dropped ?? []) items.push({ local_date: x.local_date, kind: x.kind, title: x.title, distance_mi: x.distance_mi, is_key: x.is_key, status: "dropped" });
    if (day.kind === "walk") {
      if (day.flex_rest) items.push({ local_date: d, kind: "walk", title: "Rest day", distance_mi: 0, is_key: false, status: "rest" });
      continue;
    }
    const st = dayStatus(day, d, today, runs.filter((r) => r.local_date === d), 0);
    items.push({ local_date: d, kind: day.kind, title: day.title, distance_mi: day.distance_mi, is_key: day.is_key, status: st === "done" || st === "partial" ? "done" : st === "missed" ? "dropped" : "left" });
  }
  items.sort((a, b) => a.local_date.localeCompare(b.local_date));
  const live = items.filter((i) => i.status === "left" || i.status === "done");
  const planned = round1(live.reduce((a, i) => a + i.distance_mi, 0));
  // Only days the plan covers: runs before a new plan started aren't this plan's miles.
  const doneMi = round1(runs.filter((r) => r.local_date >= monday && r.local_date <= today && days.has(r.local_date)).reduce((a, r) => a + r.distance_mi, 0));
  const long = live.find((i) => i.kind === "long");
  const n = (k: DayKind) => live.filter((i) => i.kind === k).length;
  const strides = live.filter((i) => i.kind === "easy" && days.get(i.local_date)?.spec?.strides).length;
  const parts = [`This week: ${fmtMi(planned)} mi`];
  if (long) parts.push(`long ${fmtMi(long.distance_mi)} mi`);
  if (n("tempo")) parts.push(`${n("tempo")} tempo`);
  if (n("intervals")) parts.push(`${n("intervals")} intervals`);
  if (n("race")) parts.push(`${n("race")} race`);
  if (strides) parts.push(`${strides} strides day${strides === 1 ? "" : "s"}`);
  return { monday, items, miles_planned: planned, miles_done: doneMi, text: `${parts.join(" · ")}.` };
}

// ── Mid-run limits (served days, today onward) ──

export interface DayLimits {
  max_mi: number;
  hard_finish_ok: boolean;
  strides_ok: boolean;
}
export function dayLimits(date: string, days: Map<string, Day>, history: RunHistoryItem[]): DayLimits {
  const day = days.get(date);
  const hardFinish = !days.get(addDays(date, -1))?.is_hard && !days.get(addDays(date, 1))?.is_hard;
  return { max_mi: spikeLimit(date, history), hard_finish_ok: hardFinish, strides_ok: hardFinish || day?.kind === "easy" };
}
/** A plan's history for the spike guard as `validateChanges` sees it (actual before today + planned from today). */
export function planHistory(ctx: ValidationContext): RunHistoryItem[] {
  return historyFor(ctx, ctx.days);
}

export const AUDIBLE_KINDS = ["add_strides", "fast_finish", "go_longer", "cut_short"] as const;
const SEGMENT_KINDS: SegmentKind[] = ["warmup", "steady", "work", "recover", "cooldown", "walk"];
/**
 * The phone's final mid-run prescription (`segments_override`), checked: each
 * segment sane, total ≤ max(limits.max_mi, day) + 0.25, and new work only when
 * a hard finish is allowed (strides: `strides_ok`). Returns the field that failed.
 */
export function checkSegmentsOverride(day: Day, raw: unknown, limits: DayLimits, ctx: BuildContext): { ok: true; segments: Segment[]; distance_mi: number } | { ok: false; field: string } {
  if (!Array.isArray(raw) || raw.length < 1 || raw.length > 100) return { ok: false, field: "segments_override" };
  const num = (v: unknown) => (v == null ? null : Number.isFinite(Number(v)) ? Number(v) : NaN);
  const segs: Segment[] = [];
  for (const x of raw as any[]) {
    if (!x || typeof x !== "object" || !SEGMENT_KINDS.includes(x.kind)) return { ok: false, field: "kind" };
    const dist = num(x.distance_mi), dur = num(x.duration_s);
    if (Number.isNaN(dist) || Number.isNaN(dur)) return { ok: false, field: "distance_mi" };
    if (dist != null && !(dist > 0 && dist <= 30)) return { ok: false, field: "distance_mi" };
    if (dist == null && (dur == null || dur < 10 || dur > 7200)) return { ok: false, field: "duration_s" };
    const paces: (number | null)[] = [];
    for (const k of ["target_pace_s", "pace_low_s", "pace_high_s"]) {
      const v = num(x[k]);
      if (v != null && (Number.isNaN(v) || v < 120 || v > 2400)) return { ok: false, field: k };
      paces.push(v);
    }
    const hrN = (k: string) => { const v = num(x[k]); return v != null && v >= 40 && v <= 230 ? Math.round(v) : null; };
    const int = (k: string, hi: number) => { const v = num(x[k]); return v != null && Number.isInteger(v) && v >= 0 && v <= hi ? v : null; };
    const t = paces[0] != null ? Math.round(paces[0]) : null;
    segs.push({
      kind: x.kind,
      distance_mi: dist != null ? round2(dist) : null,
      duration_s: dist == null ? Math.round(dur!) : null,
      rep: int("rep", 100),
      reps: int("reps", 100),
      target_pace_s: t,
      pace_low_s: paces[1] != null ? Math.round(paces[1]) : t,
      pace_high_s: paces[2] != null ? Math.round(paces[2]) : t,
      speed_mph: t ? round1(3600 / t) : null,
      hr_low: hrN("hr_low"),
      hr_high: hrN("hr_high"),
      zone: int("zone", 5),
      score_by: ["pace", "hr", "pace_and_hr", "effort"].includes(x.score_by) ? x.score_by : null,
      feel: typeof x.feel === "string" ? x.feel.slice(0, 200) : "",
    });
  }
  const total = segDistance(segs, ctx);
  if (total > Math.max(limits.max_mi, day.distance_mi) + 0.25 + 1e-9) return { ok: false, field: "total" };
  const isStride = (s: Segment) => s.kind === "work" && s.duration_s != null && s.duration_s <= 30;
  const work = (ss: Segment[]) => ss.filter((s) => s.kind === "work");
  const added = work(segs).length - work(day.segments).length;
  if (added > 0) {
    const stridesAdded = work(segs).filter(isStride).length - work(day.segments).filter(isStride).length;
    const otherAdded = added - Math.max(0, stridesAdded);
    if (otherAdded > 0 && !limits.hard_finish_ok) return { ok: false, field: "hard_finish" };
    if (stridesAdded > 0 && !limits.strides_ok) return { ok: false, field: "strides" };
  }
  return { ok: true, segments: segs, distance_mi: total };
}

// ── Today's options (flexible plans) ──

export interface FlexReadiness {
  energy: number | null;
  soreness: number | null;
  time_available_min: number | null;
  fatigue: boolean;
  from_checkin: boolean;
}
export interface FlexChange {
  local_date: string;
  before_title: string | null;
  after: Day;
  /** Additive (Dec 5 2026): why this day changes, in plain words, for the confirm step. */
  why?: string;
}
export interface FlexOption {
  id: string;
  kind: "session" | "rest" | "own" | "extra" | "auto";
  label: string;
  reason: string;
  day: Day;
  changes: FlexChange[];
  dropped: { local_date: string; title: string; distance_mi: number; why?: string }[];
  /** Additive (Dec 5 2026): each Monday-week the option touches, planned miles before and after. */
  weeks?: { monday: string; before_mi: number; after_mi: number }[];
  warnings: string[];
  recommended: boolean;
  /** Additive: the code's score (top = recommended). */
  score: number;
  /** Additive: this option is what today holds now (the runner's pick, or the plan's day). */
  current: boolean;
  /** Additive: the session's estimated minutes (0 for rest). */
  minutes: number;
}
export interface FlexInput {
  /** The day the options are for (today … today + 6). */
  date: string;
  /** The plan as `validateChanges` sees it (today = the runner's real today). */
  vctx: ValidationContext;
  bctx: BuildContext;
  schedule: Schedule;
  runs: ActualRun[];
  readiness: FlexReadiness;
  bank: RestBank;
  zone2: Zone2Balance;
  /** The day the plan had for `date` before any flex pick (a pick's `before`); null = today's stored day. */
  original?: Day | null;
}
interface FlexItem {
  date: string;
  day: Day;
}
interface Arrangement {
  assign: Map<string, Day | null>;
  /** Slot date → the date its session came from. */
  from: Map<string, string>;
  dropped: FlexItem[];
  moved: number;
  longBesideHard: number;
}
const MAX_FLEX_ATTEMPTS = 12;
const KIND_WORD: Record<string, string> = { intervals: "intervals", tempo: "tempo", long: "the long run", race: "the race", calibration: "the time trial" };
const capFirst = (x: string) => x.charAt(0).toUpperCase() + x.slice(1);
const listWords = (xs: string[]) => (xs.length <= 1 ? xs.join("") : `${xs.slice(0, -1).join(", ")} and ${xs[xs.length - 1]}`);

/** Why a pick changes another day, in plain words (Dec 5 2026). */
function changeWhy(d: string, before: Day | null, after: Day, from: string | null, pick: string, kept: Set<FlexItem>): string {
  const wd = (x: string) => weekdayName(x);
  if (!isRun(after.kind)) return after.flex_rest ? "A rest day." : "Rest day on your schedule.";
  if (from && from !== d) {
    const head = from === pick ? `Was ${wd(pick)}'s run; your pick takes that day.` : `Moves from ${wd(from)} so the week still fits around your pick.`;
    return after.is_hard ? `${head} Hard days stay at least a day apart.` : head;
  }
  if (from === d && before) {
    if (Boolean(after.spec.recovery) !== Boolean(before.spec.recovery)) {
      return after.spec.recovery ? "Now the day after a hard run, so it's an easy recovery run." : "No longer the day after a hard run, so a normal easy run.";
    }
    if (after.distance_mi > before.distance_mi + 0.01) return "Picks up easy miles that no longer fit on another day.";
    return "Adjusted to fit around your pick.";
  }
  const moved = [...kept][0];
  return moved
    ? `Its run moved to make room; ${moved.day.title}'s miles go here as easy running, so the day keeps a run.`
    : "Its run moved to make room; an easy run keeps this day a run day.";
}

/**
 * A day's options on a flexible plan, pure. Worked from max(today, `date`'s
 * Monday) to the later of that Sunday and today + 6 (the next 7 days, Dec 5
 * 2026): slots = those days minus `date`, locked days
 * (`flex_locked`, the runner's picks), races and done days; items = the
 * unlocked, not-done run days in that range. Locked days stay put and count
 * as fixed neighbours (back-to-back hard, spike). Every option's day comes
 * back locked; when `date` is already locked, `auto` = the recommended
 * arrangement with the lock off. Each candidate for the day (each distinct
 * item, rest, an extra easy run when nothing is left, your own run) gets the
 * remaining items ARRANGED into the remaining days (a bounded permutation
 * search: ≤ 6 slots, so ≤ 720 assignments): no two hard days in a row
 * (yesterday and the day after Sunday included), each date's spike limit,
 * rest / busy / no_hard days honoured. Preferred: fewest days moved, then the
 * long run not beside a hard day. Items that don't fit are dropped (recovery,
 * easy, medium-long first; a key session only when nothing key-free works),
 * dropped easy miles go onto the remaining easy days under their caps, the
 * rest stays on the zone 2 balance. Every option offered passes
 * `validateChanges` as a whole change set; one that can't is not offered.
 */
export function flexOptions(input: FlexInput): FlexOption[] {
  const { date, vctx, bctx, schedule: sch, runs, readiness: rd, bank, zone2 } = input;
  const days = vctx.days;
  const monday = weekStart(date);
  const sunday = addDays(monday, 6);
  // Plan ahead (§9): the whole week from today on, not just `date` onward. And the NEXT 7 DAYS, not
  // just to Sunday (Dec 5 2026): stopping at Sunday treated Monday as untouchable, so a session pushed
  // to Sunday beside Monday's tempo was dropped instead of Monday's tempo moving a day. Next week's
  // days only make room: their sessions are never offered or pulled into this week, and this week's
  // never leave it (`arrangements`).
  const spanStart = vctx.today > monday ? vctx.today : monday;
  const spanEnd = addDays(vctx.today, 6) > sunday ? addDays(vctx.today, 6) : sunday;
  const span = dateRange(spanStart, spanEnd);
  const doneOn = (d: string, day: Day) => runs.filter((r) => r.local_date === d).reduce((a, r) => a + r.distance_mi, 0) >= day.distance_mi * DONE_FRACTION;
  // The runner's picks stay put (like a race); `date` itself is being decided again.
  const locked = new Set(span.filter((d) => d !== date && days.get(d)?.flex_locked));
  const done = new Set<string>();
  const allItems: FlexItem[] = [];
  for (const d of span) {
    const day = days.get(d);
    if (!day || locked.has(d)) continue;
    if (isRun(day.kind) && doneOn(d, day)) done.add(d);
    // An own run is a pick, not one of the week's sessions: it's never offered back.
    else if (isRun(day.kind) && !day.spec?.own_run) allItems.push({ date: d, day: day.flex_locked ? { ...day, flex_locked: undefined } : day });
  }
  // An own run REPLACED the plan's easy day (`own` consumes it), so that
  // session is in no slot any more. It stays the day's first option and the
  // recommendation (and what "Let the plan decide" puts back): without it a
  // one-of-a-kind day (Friday's recovery run, the last run of the week) made
  // the long run or a rest day "Suggested" after the pick (Dec 4 2026).
  // Only THIS week's sessions count as a twin: next week's are never offered.
  {
    const own = days.get(date);
    const orig = input.original;
    if (own?.spec?.own_run && !done.has(date) && orig && isRun(orig.kind) && !orig.is_key && !orig.spec?.own_run && !allItems.some((i) => i.date <= sunday && i.day.kind === orig.kind && i.day.title === orig.title)) {
      allItems.push({ date, day: { ...orig, flex_locked: undefined, flex_dropped: undefined, flex_carry_mi: undefined } });
      allItems.sort((x, y) => x.date.localeCompare(y.date));
    }
  }
  // A race stays on its date: neither moved nor replaced.
  const pinned = new Set(allItems.filter((i) => i.day.kind === "race" && !i.day.spec?.test).map((i) => i.date));
  const items = allItems.filter((i) => !pinned.has(i.date));
  // Only days the plan has (a span past its horizon has none to fill).
  const slots = span.filter((d) => d !== date && days.has(d) && !pinned.has(d) && !locked.has(d) && !done.has(d));
  const stored = days.get(date) ?? null;
  const meta = (d: Day | null) => ({ phase: d?.phase ?? "rolling", week_index: d?.week_index ?? 0, flex: false });
  const walkOn = (d: string) => buildDay({ kind: "walk" }, bctx, meta(days.get(d) ?? stored));
  const cap30 = busyCapMi(bctx.paces);
  const weekDays = dateRange(weekStart(date), sunday).map((d) => days.get(d)).filter((x): x is Day => !!x && isRun(x.kind));
  const weekLong = Math.max(0, ...weekDays.filter((x) => x.kind === "long").map((x) => x.distance_mi));
  const weekMiles = weekDays.reduce((a, x) => a + x.distance_mi, 0);
  const easyCapFor = (day: Day) => (weekLong > 0 ? round025(weekLong * (day.spec.medium_long ? MEDIUM_LONG_MAX : EASY_MAX)) : Infinity);
  const allows = (d: string, day: Day): boolean => {
    const c = constraintFor(sch, d);
    if (c === "rest") return false;
    if (c === "busy") return !day.is_key && !day.is_hard;
    if (c === "no_hard") return !day.is_hard && day.kind !== "long";
    return true;
  };
  /** An item placed on `d`: a busy day shrinks it to 30 min (no strides). */
  const fit = (d: string, day: Day): Day => {
    if (constraintFor(sch, d) === "busy" && (day.distance_mi > cap30 + 1e-9 || day.spec.strides)) {
      return { ...buildDay({ ...day.spec, distance_mi: Math.min(day.spec.distance_mi ?? day.distance_mi, cap30), strides: false, medium_long: null, note: null }, bctx, meta(day)), note: null };
    }
    return day;
  };
  const baseHist = [...vctx.actual.filter((r) => r.local_date < vctx.today)];
  for (const [d, day] of days) if (d >= vctx.today && day.kind !== "walk" && d !== date && !slots.includes(d)) baseHist.push({ local_date: d, distance_mi: day.distance_mi });
  const histWith = (todayDay: Day | null, assign: Map<string, Day | null>) => {
    const h = [...baseHist];
    if (todayDay && todayDay.kind !== "walk" && date >= vctx.today) h.push({ local_date: date, distance_mi: todayDay.distance_mi });
    for (const [d, x] of assign) if (x && x.kind !== "walk") h.push({ local_date: d, distance_mi: x.distance_mi });
    return h;
  };
  const isHardOn = (d: string, todayDay: Day | null, assign: Map<string, Day | null>): boolean => {
    if (d === date) return Boolean(todayDay?.is_hard);
    if (assign.has(d)) return Boolean(assign.get(d)?.is_hard);
    return Boolean(days.get(d)?.is_hard);
  };
  const kindOn = (d: string, todayDay: Day | null, assign: Map<string, Day | null>): Day | null => (d === date ? todayDay : assign.has(d) ? assign.get(d) ?? null : days.get(d) ?? null);

  /** Every valid arrangement of `its` into the slots, best first. */
  const arrangements = (its: FlexItem[], todayDay: Day | null, dropped: FlexItem[]): Arrangement[] => {
    if (its.length > slots.length) return [];
    const order = [...its].sort((a, b) => Number(b.day.is_key) - Number(a.day.is_key) || a.date.localeCompare(b.date));
    const out: Arrangement[] = [];
    const assign = new Map<string, Day | null>(slots.map((d) => [d, null]));
    const at = new Map<FlexItem, string>();
    const rec = (k: number) => {
      if (k === order.length) {
        const a = new Map(assign);
        const hist = histWith(todayDay, a);
        for (const [d, x] of a) if (x && x.kind !== "race" && x.distance_mi > spikeLimit(d, hist) + 1e-6) return;
        let moved = 0, lbh = 0;
        for (const it of order) if (at.get(it) !== it.date) moved++;
        for (const d of [date, ...slots]) {
          const x = kindOn(d, todayDay, a);
          if (x?.kind === "long" && (isHardOn(addDays(d, -1), todayDay, a) || isHardOn(addDays(d, 1), todayDay, a))) lbh++;
        }
        const from = new Map<string, string>();
        for (const it of order) from.set(at.get(it)!, it.date);
        out.push({ assign: a, from, dropped, moved, longBesideHard: lbh });
        return;
      }
      const it = order[k];
      for (const d of slots) {
        if (assign.get(d) || !allows(d, it.day)) continue;
        // This week's sessions stay in this week; next week's only shift inside next week to make room
        // (David, Dec 5 2026: get the time trial in on Sunday, move Monday's tempo, never pull next
        // week's runs into this one).
        if ((it.date <= sunday) !== (d <= sunday)) continue;
        const x = fit(d, it.day);
        if (x.is_hard && (isHardOn(addDays(d, -1), todayDay, assign) || isHardOn(addDays(d, 1), todayDay, assign))) continue;
        assign.set(d, x);
        at.set(it, d);
        rec(k + 1);
        assign.set(d, null);
        at.delete(it);
      }
    };
    rec(0);
    return out.sort((a, b) => a.moved - b.moved || a.longBesideHard - b.longBesideHard);
  };

  /** The best arrangements for the remaining items, dropping as few (and as little key) as possible. */
  const arrange = (remaining: FlexItem[], todayDay: Day | null): Arrangement[] => {
    const all = arrangements(remaining, todayDay, []);
    if (all.length) return all;
    const prio = (it: FlexItem) => (it.day.spec.recovery ? 0 : it.day.spec.medium_long ? 2 : 1);
    // Sessions only move inside their own week, so drop from the week that has more sessions than days.
    const thisWeek = (d: string) => d <= sunday;
    const over = (wk: boolean) => remaining.filter((i) => thisWeek(i.date) === wk).length > slots.filter((d) => thisWeek(d) === wk).length;
    const overThis = over(true), overNext = over(false);
    const crowded = (it: FlexItem) => (thisWeek(it.date) ? overThis : overNext);
    const nonKey = remaining.filter((i) => !i.day.is_key).sort((a, b) => Number(crowded(b)) - Number(crowded(a)) || prio(a) - prio(b) || b.date.localeCompare(a.date));
    const keys = remaining.filter((i) => i.day.is_key);
    for (let k = 1; k <= nonKey.length; k++) {
      const drop = nonKey.slice(0, k);
      const r = arrangements(remaining.filter((i) => !drop.includes(i)), todayDay, drop);
      if (r.length) return r;
    }
    for (let kk = 1; kk <= keys.length; kk++) {
      for (const kd of combinations(keys, kk)) {
        for (let k = 0; k <= nonKey.length; k++) {
          const drop = [...kd, ...nonKey.slice(0, k)];
          const r = arrangements(remaining.filter((i) => !drop.includes(i)), todayDay, drop);
          if (r.length) return r;
        }
      }
    }
    return [];
  };

  type Cand = { id: string; kind: FlexOption["kind"]; day: Day; consumes: FlexItem | null };
  const cands: Cand[] = [];
  const todayWord = date === vctx.today ? "today" : date === addDays(vctx.today, 1) ? "tomorrow" : weekdayName(date);
  const cToday = constraintFor(sch, date);
  const seen = new Set<string>();
  const storedItem = items.find((i) => i.date === date) ?? null;
  // The recommendation and the order are anchored on what the PLAN had for
  // today, not on a pick the runner already made (a pick used to become
  // "Suggested" and reshuffle the list, Dec 2 2026).
  const anchor = input.original ?? stored;
  const sameDay = (a: Day | null | undefined, b: Day | null | undefined) => Boolean(a && b && a.kind === b.kind && a.title === b.title);
  const anchorItem = items.find((i) => sameDay(i.day, anchor)) ?? storedItem;
  const ordered = anchorItem ? [anchorItem, ...items.filter((i) => i !== anchorItem)] : items;
  const slug = (x: string) => x.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "");
  for (const it of ordered) {
    // Only this week's sessions can be picked; next week's days are there to make room.
    if (it.date > sunday) continue;
    const key = `${it.day.kind}|${it.day.title}`;
    if (seen.has(key)) continue;
    seen.add(key);
    if (!allows(date, it.day)) continue;
    const d = fit(date, it.day);
    if (d.is_hard && ((!slots.includes(addDays(date, -1)) && days.get(addDays(date, -1))?.is_hard) || (!slots.includes(addDays(date, 1)) && days.get(addDays(date, 1))?.is_hard))) continue;
    // Stable across picks: a session's id is what it is, not the date it sits on.
    cands.push({ id: `session:${it.day.kind}:${slug(it.day.title)}`, kind: "session", day: d, consumes: it });
  }
  if (bank.days >= 1 || slots.length + 1 > items.length) cands.push({ id: "rest", kind: "rest", day: { ...walkOn(date), flex_rest: true, title: "Rest day", subtitle: "From your rest bank" }, consumes: null });
  const easyItems = items.filter((i) => i.day.kind === "easy");
  const easyShare = easyItems.length ? round025(easyItems.reduce((a, i) => a + i.day.distance_mi, 0) / easyItems.length) : 2;
  const todayLimit = spikeLimit(date, histWith(null, new Map()));
  if (!items.length) {
    const mi = Math.max(MIN_RUN_MI, Math.min(cToday === "busy" ? cap30 : easyShare, Math.floor(todayLimit * 4) / 4));
    cands.push({ id: "extra", kind: "extra", day: buildDay({ kind: "easy", distance_mi: mi }, bctx, meta(stored)), consumes: null });
  }
  {
    const base = stored && isRun(stored.kind) ? stored.distance_mi : easyShare;
    const mi = Math.max(MIN_RUN_MI, Math.min(round025(base), Math.floor(todayLimit * 4) / 4));
    const consumes = storedItem && !storedItem.day.is_key ? storedItem : null;
    cands.push({ id: "own", kind: "own", day: buildDay({ kind: "easy", distance_mi: mi, own_run: true }, bctx, meta(stored)), consumes });
  }

  const good = rd.energy != null && rd.energy - (rd.soreness ?? 0) >= 4 && !rd.fatigue;
  const tired = (rd.soreness != null && rd.soreness >= 6) || (rd.energy != null && rd.energy <= 3) || rd.fatigue;
  const keyKinds = items.filter((i) => i.day.is_key);
  const constrainedSlot = slots.find((d) => constraintFor(sch, d) != null);

  const build = (c: Cand): FlexOption | null => {
    const remaining = items.filter((i) => i !== c.consumes);
    const arrs = arrange(remaining, c.day);
    for (const arr of arrs.slice(0, MAX_FLEX_ATTEMPTS)) {
      const assign = new Map(arr.assign);
      // A run day never becomes a walk because its session moved or didn't fit (Dec 4 2026: picking
      // Saturday's recovery run dropped the time trial and turned Sunday, a run day on a 7-run plan,
      // into a walk, losing its miles). It gets an easy run instead: a dropped session's miles first
      // (largest first), else what was planned there, under the easy cap and the spike limit. Only an
      // explicit rest pick or a rest-constraint day leaves a run day without a run.
      const pool = [...arr.dropped].sort((a, b) => b.day.distance_mi - a.day.distance_mi);
      const kept = new Set<FlexItem>();
      for (const d of slots) {
        if (assign.get(d)) continue;
        const before = days.get(d);
        if (!before || !isRun(before.kind) || constraintFor(sch, d) === "rest") continue;
        const take = pool[0];
        const cap = Math.min(weekLong > 0 ? round025(weekLong * EASY_MAX) : Infinity, spikeLimit(d, histWith(c.day, assign)));
        const mi = Math.floor(Math.min(take ? take.day.distance_mi : before.distance_mi, cap) * 4 + 1e-9) / 4;
        if (mi < MIN_RUN_MI) continue;
        const easy = fit(d, buildDay({ kind: "easy", distance_mi: mi }, bctx, meta(before)));
        if (!allows(d, easy)) continue;
        assign.set(d, easy);
        if (take) (kept.add(take), pool.shift());
      }
      // Easy days take the recovery role when they follow a hard day (and lose it when they don't).
      for (const [d, x] of assign) {
        if (!x || x.kind !== "easy" || x.spec.own_run) continue;
        const want = isHardOn(addDays(d, -1), c.day, assign);
        // Only a day that moved, or whose day-before changed hardness, is re-labelled: a day the pick
        // didn't touch is never shown as changed (Dec 5 2026, next 7 days).
        if (arr.from.get(d) === d && want === Boolean(days.get(addDays(d, -1))?.is_hard)) continue;
        if (Boolean(x.spec.recovery) !== want) assign.set(d, buildDay({ ...x.spec, recovery: want ? true : null, note: null }, bctx, meta(x)));
      }
      // Dropped easy miles: onto the remaining easy days, each under its cap and spike limit.
      let carry = round025(arr.dropped.filter((i) => !i.day.is_key && !kept.has(i)).reduce((a, i) => a + i.day.distance_mi, 0));
      for (const d of slots) {
        if (carry < 0.25) break;
        const x = assign.get(d);
        if (!x || x.kind !== "easy" || x.spec.own_run || constraintFor(sch, d) === "busy") continue;
        const room = Math.min(easyCapFor(x) - x.distance_mi, spikeLimit(d, histWith(c.day, assign)) - x.distance_mi);
        const add = Math.floor(Math.min(room, carry) * 4 + 1e-9) / 4;
        if (add < 0.25) continue;
        assign.set(d, buildDay({ ...x.spec, distance_mi: round2((x.spec.distance_mi ?? x.distance_mi) + add), note: null }, bctx, meta(x)));
        carry = round025(carry - add);
      }
      const changes: FlexChange[] = [];
      for (const d of slots) {
        const before = days.get(d) ?? null;
        const after = assign.get(d) ?? (before && before.kind === "walk" ? before : walkOn(d));
        if (before && before.kind === after.kind && before.title === after.title && Math.abs(before.distance_mi - after.distance_mi) < 0.005) continue;
        changes.push({ local_date: d, before_title: before?.title ?? null, after });
      }
      // Why each other day changes (the confirm step shows it; nothing applies until the runner says yes).
      for (const ch of changes) ch.why = changeWhy(ch.local_date, days.get(ch.local_date) ?? null, ch.after, arr.from.get(ch.local_date) ?? null, date, kept);
      const dropped = arr.dropped.map((i) => ({
        local_date: i.date,
        title: i.day.title,
        distance_mi: i.day.distance_mi,
        why: i.day.is_hard
          ? "No safe day left for it in the next 7 days: two hard days never go back to back."
          : "No day left for it in the next 7 days.",
      }));
      const touched = new Map<string, Day>([[date, c.day], ...changes.map((x): [string, Day] => [x.local_date, x.after])]);
      const weeks = [...new Set([...touched.keys()].map(weekStart))].sort().map((mon) => {
        const ds = dateRange(mon, addDays(mon, 6));
        const mi = (pick: (d: string) => Day | null | undefined) => round2(ds.reduce((a, d) => { const x = pick(d); return a + (x && isRun(x.kind) ? x.distance_mi : 0); }, 0));
        return { monday: mon, before_mi: mi((d) => days.get(d)), after_mi: mi((d) => touched.get(d) ?? days.get(d)) };
      });
      // Every pick locks its date (§9).
      let today: Day = { ...c.day, flex_locked: true };
      if (arr.dropped.length || carry >= 0.25) {
        today = {
          ...today,
          ...(arr.dropped.length ? { flex_dropped: arr.dropped.map((i) => ({ local_date: i.date, kind: i.day.kind, title: i.day.title, distance_mi: i.day.distance_mi, is_key: i.day.is_key })) } : {}),
          ...(carry >= 0.25 ? { flex_carry_mi: carry } : {}),
        };
      }
      const v = validateChanges(vctx, [{ local_date: date, after: today }, ...changes.map((x) => ({ local_date: x.local_date, after: x.after }))]);
      if (!v.ok) continue;
      // Score (code). Top = recommended.
      const warnings: string[] = [];
      const why: string[] = [];
      let score = 0;
      const isKeyToday = c.day.is_key;
      const easyLike = !c.day.is_hard && c.day.kind !== "long";
      const mins = Math.round(c.day.est_duration_s / 60);
      if (c.kind === "session" && c.consumes && sameDay(c.consumes.day, anchor)) (score += 2, why.push(`It's what the plan had for ${todayWord}.`));
      if (c.kind === "rest" && anchor?.kind === "walk" && !anchor.flex_rest) (score += 2, why.push(`The plan has ${todayWord} as a walk day.`));
      const enoughTime = rd.time_available_min == null || mins <= rd.time_available_min;
      if (good && enoughTime && isKeyToday) (score += 2, why.push(rd.soreness != null && rd.soreness <= 2 ? "High energy and no soreness: a good day for it." : "Plenty of energy: a good day for it."));
      if (tired) {
        if (isKeyToday) (score -= 4, why.push("You're tired or sore: not a day for a hard session."));
        if (easyLike && c.kind !== "own") (score += 2, why.push(c.kind === "rest" ? "A day off suits how you feel." : "An easy day suits how you feel."));
        if (c.kind === "rest" && rd.fatigue) (score += 3, why.push("Your recovery signals are low: a rest day helps most."));
      }
      if (c.kind !== "rest" && rd.time_available_min != null && mins > rd.time_available_min) {
        score -= 5;
        warnings.push(`Needs about ${mins} min; you have ${rd.time_available_min}.`);
      }
      const droppedKeys = arr.dropped.filter((i) => i.day.is_key);
      if (droppedKeys.length) {
        score -= 3;
        for (const k of droppedKeys) warnings.push(`${capFirst(KIND_WORD[k.day.kind] ?? k.day.title)} doesn't fit in the next 7 days.`);
      }
      if (carry >= 0.25) warnings.push(`${fmtMi(carry)} mi of easy running doesn't fit in the next 7 days; it stays on your zone 2 balance.`);
      // Cramming: three or more key sessions on consecutive days (legal, but the week is squeezed).
      const seq = [date, ...slots].sort();
      let runLen = 0;
      let cram: string[] = [];
      for (const d of seq) {
        const x = kindOn(d, c.day, assign);
        if (x && x.is_key) {
          runLen++;
          if (runLen >= 3) cram = seq.filter((q) => q <= d && q > addDays(d, -runLen));
        } else runLen = 0;
      }
      if (cram.length >= 3) {
        score -= 2;
        const words = cram.map((d) => KIND_WORD[kindOn(d, c.day, assign)!.kind] ?? kindOn(d, c.day, assign)!.title);
        warnings.push(`${capFirst(listWords(words))} would all land ${weekdayName(cram[0])}–${weekdayName(cram[cram.length - 1])}.`);
      }
      if (isKeyToday && constrainedSlot && !droppedKeys.length && keyKinds.length >= 2) why.push(`${weekdayName(constrainedSlot)} is ${constraintFor(sch, constrainedSlot) === "rest" ? "a rest day" : "busy"}: ${todayWord} keeps the week possible.`);
      const label = c.kind === "session" ? `${c.day.title} ${/^[A-Z]/.test(todayWord) ? `on ${todayWord}` : todayWord}` : c.kind === "rest" ? `Rest day${bank.days >= 1 ? " (from your bank)" : ""}` : c.kind === "extra" ? `${c.day.title} (extra)` : "Your own run";
      if (c.kind === "rest" && bank.days < 1) warnings.push("Your rest bank is empty: this counts as a missed day.");
      if (c.kind === "own") why.push("Run what you like, easy effort; 1 mi or more completes it.");
      return {
        id: c.id,
        kind: c.kind,
        label,
        reason: why.join(" ") || (c.kind === "rest" ? "Take the day off; the week's sessions still fit." : "The rest of the week still fits."),
        day: today,
        changes,
        dropped,
        weeks,
        warnings,
        recommended: false,
        score,
        current: c.kind === "rest" ? Boolean(stored?.flex_rest) : c.kind === "own" ? Boolean(stored?.spec?.own_run) : sameDay(c.day, stored) && !stored?.spec?.own_run,
        minutes: c.kind === "rest" ? 0 : mins,
      };
    }
    return null;
  };
  const opts = cands.map(build).filter((o): o is FlexOption => o != null);
  // The only option that keeps every key session: +3.
  const keeps = opts.filter((o) => !(o.day.flex_dropped ?? []).some((x) => x.is_key));
  if (keyKinds.length && keeps.length === 1) {
    keeps[0].score += 3;
    keeps[0].reason = `${keeps[0].reason} It's the only choice that keeps every key session in the next 7 days.`.trim();
  }
  if (!opts.length) return [];
  let top = opts[0];
  for (const o of opts) if (o.score > top.score) top = o;
  top.recommended = true;
  // Make-up: zone 2 time owed, a good day, and an easy top pick → the same day a little longer.
  if (zone2.short_mi > 0 && good && (top.kind === "session" || top.kind === "extra") && top.day.kind === "easy" && !top.day.spec.own_run) {
    const cap = constraintFor(sch, date) === "busy" ? cap30 : easyCapFor(top.day);
    const hist = histWith(top.day, new Map(top.changes.map((x) => [x.local_date, x.after])));
    const room = Math.min(zone2.short_mi, cap - top.day.distance_mi, spikeLimit(date, hist) - top.day.distance_mi, weekMiles * 0.1);
    const add = Math.floor(room * 4 + 1e-9) / 4;
    if (add >= 0.25) {
      const grown = { ...buildDay({ ...top.day.spec, distance_mi: round2((top.day.spec.distance_mi ?? top.day.distance_mi) + add), note: null }, bctx, meta(top.day)), ...(top.day.flex_dropped ? { flex_dropped: top.day.flex_dropped } : {}), ...(top.day.flex_carry_mi ? { flex_carry_mi: top.day.flex_carry_mi } : {}), flex_locked: true };
      const v = validateChanges(vctx, [{ local_date: date, after: grown }, ...top.changes.map((x) => ({ local_date: x.local_date, after: x.after }))]);
      if (v.ok) {
        const base = grown.title.replace(/ \+ strides$/, "");
        opts.splice(opts.indexOf(top) + 1, 0, {
          ...top,
          id: `makeup:${date}`,
          label: `${base} (+${fmtMi(add)} make-up)${grown.spec.strides ? " + strides" : ""}`,
          reason: `You're ${fmtMi(zone2.short_mi)} mi short on zone 2 this month and it's a good day: ${fmtMi(add)} mi more, easy.`,
          day: grown,
          recommended: false,
          score: top.score - 0.5,
        });
      }
    }
  }
  // `date` is the runner's pick: "Let the plan decide" = the recommended arrangement, unlocked.
  if (stored?.flex_locked) {
    opts.push({
      ...top,
      id: "auto",
      kind: "auto",
      label: "Let the plan decide",
      reason: `The plan chooses: ${top.day.title}. It can move again when you plan another day.`,
      day: { ...top.day, flex_locked: false },
      recommended: false,
      score: top.score - 1,
      current: false,
    });
  }
  return opts;
}
