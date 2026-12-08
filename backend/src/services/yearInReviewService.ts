import { PostgresService } from "./DbService.js";
import { countedWorkoutSql, MAX_PLAUSIBLE_MILE_SECONDS } from "./mileTime.js";
import { pbSplitFilterSql } from "./weeklyChallengeService.js";
import {
  computeStreakEras,
  fetchDoneDaysBetween,
  userTodaySql,
} from "./streakFeatureCore.js";
import { userOffsetMinutesSql } from "./dailyResetTime.js";
import { getBlockedIds } from "./moderationService.js";
import { OWNER_NOT_PRIVATE_SQL } from "./visibilityService.js";
import { isPlusActive } from "./plusService.js";
import { perfectMonths } from "./monthlyFlames.js";
import { clientOwnedItemIds, ownedFlameyItemIds } from "./flameyCatalog.js";
import { servedFlameyLook, type FlameyLook } from "./flameyService.js";

const db = PostgresService.getInstance();

/**
 * Year in Miles: the user's year in review, served by
 * `GET /users/:id/year-in-review?year=YYYY` (self-only).
 *
 * THE YEAR is the calendar year of the user's own days: workouts count by
 * their own `local_date`, and timestamped things (hypes, nudges, medals) by
 * the user's current offset. Every mile is a COUNTED mile (`countedWorkoutSql`).
 *
 * Each block is gated on its own evidence and served `null` when there is not
 * enough to say something true: the app drops that slide silently, so nobody
 * is shown a zero. A year is served to its owner only once it is over in
 * their timezone (admins may preview the running year).
 */

/** The first year the app has data worth a review for. */
export const YEAR_IN_REVIEW_FIRST_YEAR = 2020;
/** Below this many active days there is no story to tell. */
export const YEAR_IN_REVIEW_MIN_ACTIVE_DAYS = 3;
/** The clock slide needs this many workouts before it names a type. */
export const YEAR_IN_REVIEW_MIN_CLOCK_WORKOUTS = 5;
/** The map needs this many routes and cells before it is a picture. */
const MAP_MIN_ROUTES = 3;
const MAP_MIN_CELLS = 12;
/** Cells sent to the phone (it draws each as one dot). */
const MAP_MAX_CELLS = 1500;
/** Grid: 0.001° ≈ 110 m of latitude. */
const MAP_CELL_DEG = 0.001;
/** The window drawn around home turf, in degrees either side (≈ 13 km). */
const MAP_HALF_SPAN_DEG = 0.12;
/** Coarse bucket that counts as one "place" (≈ 28 km). */
const MAP_PLACE_DEG = 0.25;
/** People on each nudge leaderboard. */
const NUDGE_BOARD_MAX = 5;
/** Friends on the friends list (the user's own row is always added). */
const FRIENDS_LIST_MAX = 20;
/** Ghost races sent to the phone, newest first. */
const GHOST_RACES_MAX = 30;

/**
 * A year of nudges, as the INBOX rows they left (recipient = `user_id`,
 * sender = `data.user_id`). `friend_nudge_log` / `nudge_log` are rate-limit
 * tables pruned after 7 days (`cleanupNotificationLogs`), so they only ever
 * hold the last week. Must stay textually in step with the partial index
 * `idx_in_app_notifications_nudge_sender`.
 */
const NUDGE_ROWS = `i.type IN ('friend_nudge', 'competition_nudge')`;

export function yearInReviewDisabled(): boolean {
  const v = process.env.YEAR_IN_REVIEW_DISABLED;
  return v === "true" || v === "1";
}

export class YearInReviewRequestError extends Error {
  constructor(
    public code: string,
    message: string,
    public status = 400,
  ) {
    super(message);
  }
}

export type YearPersona =
  | "early_bird"
  | "lunch_breaker"
  | "golden_hour"
  | "night_owl"
  | "weekend_warrior"
  | "wildcard";

export interface YearPerson {
  user_id: string;
  username: string | null;
  first_name: string | null;
  profile_image_url: string | null;
}

export interface YearInReview {
  year: number;
  /** The year is over in the user's timezone. */
  is_complete: boolean;
  /** False = not enough of a year to tell; every block below is then null. */
  available: boolean;
  unit_note: "miles";
  first_name: string | null;
  member_since: string | null;
  miles: {
    total: number;
    ran: number;
    walked: number;
    workouts: number;
    runs: number;
    walks: number;
    total_duration_seconds: number;
    longest_workout_miles: number;
    /** The single longest counted workout (additive; older apps read the number above). */
    longest_workout: {
      miles: number;
      date: string;
      workout_type: string;
      duration_seconds: number;
      calories: number;
    } | null;
    /** `workouts`…`walked` are additive: what that day was made of. */
    biggest_day: {
      date: string;
      miles: number;
      workouts: number;
      duration_seconds: number;
      ran: number;
      walked: number;
    } | null;
    best_month: { month: number; miles: number } | null;
    /** The best seven days in a row (any seven, not a calendar week). */
    best_week: { start_date: string; end_date: string; miles: number; days: number } | null;
    /** January → December. */
    by_month: number[];
  } | null;
  streak: {
    days: number;
    start_date: string;
    end_date: string;
    /** The run started before January 1 (its in-year part is `days`). */
    began_before_year: boolean;
    full_length: number;
    is_current: boolean;
  } | null;
  calendar: {
    /** One char per day of the year: 1 goal met, 2 covered by a token, 0 missed, . not yet. */
    days: string;
    /**
     * What the user did each day, one char per day like `days`: r ran, w walked,
     * b both, . no workout. Every counted workout of the day, whether or not the
     * goal was met; a client colours a done day by it. Absent on older servers.
     */
    kinds: string;
    days_in_year: number;
    days_elapsed: number;
    active_days: number;
    covered_days: number;
    streaks_saved: number;
    tokens_used: number;
    /** Times the user spent their own mile to save a friend's streak. */
    assists_given: number;
  } | null;
  fastest_mile: {
    pace_seconds: number;
    date: string;
    workout_type: string;
    /** Best mile per month, January → December; null = none that month. */
    by_month: (number | null)[];
    /** The first month of the year with a real mile, and its best. */
    first_month: { month: number; pace_seconds: number } | null;
  } | null;
  clock: {
    persona: YearPersona;
    /** Workout STARTS per local hour, 0 → 23. */
    hours: number[];
    peak_hour: number;
    weekend_share: number;
    workouts: number;
  } | null;
  medals: {
    earned: number;
    by_rarity: { common: number; rare: number; legendary: number };
    rarest: {
      badge_id: string;
      name: string;
      description: string;
      icon: string;
      rarity: string;
      category: string;
      earned_on: string;
      /** Share of all members who hold it, 0–1. */
      owner_share: number;
    }[];
  } | null;
  crew: {
    hypes_sent: number;
    hypes_received: number;
    top_hyped: (YearPerson & { count: number }) | null;
    top_fan: (YearPerson & { count: number }) | null;
    /** Up to five each, most first (`top_hyped`/`top_fan` are their first rows). */
    hyped: (YearPerson & { count: number })[];
    fans: (YearPerson & { count: number })[];
    /** Different people hyped / who hyped the user. */
    people_hyped: number;
    people_who_hyped: number;
    /** The local day the user sent the most hypes. */
    biggest_day: { date: string; count: number } | null;
    friends_made: number;
    brought_in: number;
    brought_in_all_time: number;
  } | null;
  nudges: {
    sent: number;
    received: number;
    /** Nudges after which that friend logged a workout within the day. */
    landed: number;
    top_nudged: (YearPerson & { count: number }) | null;
    /**
     * Additive. Up to five each, most first: the friends the user nudged most
     * (`top_nudged` is its first row) and the friends who nudged the user
     * most. Current friends only, never a blocked account.
     */
    top_nudged_list: (YearPerson & { count: number })[];
    top_nudgers: (YearPerson & { count: number })[];
  } | null;
  flamey: {
    name: string | null;
    look: FlameyLook | null;
    closet_items: number;
    unlocked_this_year: number;
    saved_outfits: number;
    outfit_changes: number;
    name_changes: number;
  } | null;
  photos: {
    count: number;
    top: {
      post_id: string;
      media_url: string;
      date: string;
      caption: string | null;
      hypes: number;
    }[];
  } | null;
  buddy: {
    total: number;
    walks: number;
    runs: number;
    miles_together: number;
    top: (YearPerson & { count: number; miles: number })[];
  } | null;
  map: {
    /** `[lat, lng, heat]`, heat 0–1, hottest first. Home turf only. */
    cells: [number, number, number][];
    cell_degrees: number;
    bounds: { min_lat: number; max_lat: number; min_lng: number; max_lng: number };
    routes: number;
    /** Distinct ~28 km areas with a route this year. */
    places: number;
    /** Aligned with `cells`: the share (0–1) of its workouts that were runs. */
    run_share: number[];
    /** Routes on the map by kind (`routes` = both, everywhere). */
    run_routes: number;
    walk_routes: number;
    /** Where most of it happened: the window a map should open on. */
    focus: { min_lat: number; max_lat: number; min_lng: number; max_lng: number };
  } | null;
  /** Sunday → Saturday. `days` = days of that weekday with a counted workout. */
  weekdays: { miles: number[]; days: number[]; top: number } | null;
  /** Competitions finished this year and resolved Head-to-Head duels. Null without either. */
  compete: {
    competitions: number;
    competition_wins: number;
    /** Finished first, second or third. */
    podiums: number;
    duels: { won: number; lost: number; tied: number };
    /** Whoever the user duelled most. */
    rival: (YearPerson & { won: number; lost: number; tied: number }) | null;
  } | null;
  /** Place by counted miles among the user and their friends. Null with no friends. */
  friends_rank: {
    rank: number;
    of: number;
    /**
     * Additive. The user and their friends in order of counted miles, each
     * with their place and their `miles` for the year (the owner asked for
     * the totals on the slide). Left out, not shown as zero: a friend whose
     * workouts are private, and a friend with no miles this year. `rank` is
     * the place among everyone counted in `of`, so places can skip. Capped at
     * `FRIENDS_LIST_MAX` friends plus the user's own row (`is_me`).
     */
    friends: (YearPerson & { rank: number; is_me: boolean; miles: number })[];
  } | null;
  /** The year before, when it was a year at all. */
  previous: {
    year: number;
    miles: number;
    /** Its miles up to the same day of the year (= `miles` for a finished year). */
    miles_to_date: number;
    active_days: number;
    workouts: number;
  } | null;
  /**
   * Injury mode this year (`streak_pauses`). Null for anyone who never paused:
   * the story then says nothing about it at all.
   */
  comeback: {
    pauses: number;
    /** Paused days inside the year. */
    days: number;
    /** The streak that was kept waiting (the longest, with several pauses). */
    frozen_streak: number;
    first_day: string;
    /** The latest day the user came back, when they have. */
    back_on: string | null;
    /** A pause is still open (never true for a finished year). */
    still_paused: boolean;
    /** Counted miles logged, and days with any, while paused. */
    miles: number;
    days_moved: number;
  } | null;
  wins: { ghost_wins: number; competition_wins: number };
  /**
   * Ghost races WON (the only ones recorded: `ghost_margin_seconds` is written
   * on a win and nothing else). Null without one.
   */
  ghost: {
    wins: number;
    best_margin_seconds: number;
    best_date: string;
    /** Wins against a FRIEND's ghost rather than the user's own. */
    friend_wins: number;
    /**
     * Additive. The year's finished races that have a ghost time, newest
     * first (capped). A race the app recorded as lost is here too, with
     * `won: false`; `wins` above stays the count of wins.
     */
    races: {
      date: string;
      workout_type: string;
      /** The whole workout the race was part of (the race itself is one mile). */
      workout_miles: number;
      /** The user's mile and the ghost's, in seconds. */
      seconds: number;
      ghost_seconds: number;
      /** Signed: positive = won by. */
      margin_seconds: number;
      won: boolean;
      /** The ghost was a friend's mile. */
      friend_ghost: boolean;
      /** That friend, while they are still a friend, not blocked and not private. */
      friend: YearPerson | null;
    }[];
  } | null;
}

export interface YearInReviewYears {
  /** Years with a review the user may open, newest first. */
  years: { year: number; miles: number; active_days: number; is_complete: boolean }[];
  /** The year whose review is new (January only): show the launch tile for it. */
  featured_year: number | null;
}

const r2 = (n: number) => Math.round(n * 100) / 100;
const pad = (n: number) => String(n).padStart(2, "0");
const isLeap = (y: number) => (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;
const dayOfYear = (ymd: string) => {
  const [y, m, d] = ymd.split("-").map((n) => parseInt(n, 10));
  return Math.round((Date.UTC(y, m - 1, d) - Date.UTC(y, 0, 1)) / 86_400_000);
};
const daysBetween = (a: string, b: string) =>
  Math.round((Date.parse(`${b}T00:00:00Z`) - Date.parse(`${a}T00:00:00Z`)) / 86_400_000);

interface UserBase {
  today: string;
  off: number;
  role: string | null;
  member_since: string | null;
  first_name: string | null;
  flamey_look: unknown;
  flamey_name: string | null;
}

async function loadBase(userId: string): Promise<UserBase | null> {
  const rows = await db.query<UserBase>(
    `SELECT to_char(${userTodaySql("u")}, 'YYYY-MM-DD') AS today,
            (${userOffsetMinutesSql("u.user_id")})::int AS off,
            u.role, u.first_name, u.flamey_look, u.flamey_name,
            to_char(u.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD') AS member_since
       FROM users u WHERE u.user_id = $1`,
    [userId],
  );
  return rows[0] ?? null;
}

/**
 * Which type a year of start times makes. Every outcome is a compliment:
 * there is no "inconsistent" — a spread-out year is a Wildcard.
 */
export function personaFor(hours: number[], weekendShare: number): YearPersona {
  const total = hours.reduce((a, b) => a + b, 0);
  if (total === 0) return "wildcard";
  // Two of seven days is 29% by chance; half the year's workouts is a habit.
  if (weekendShare >= 0.5) return "weekend_warrior";
  const span = (from: number, to: number) => {
    let n = 0;
    for (let h = from; h !== to; h = (h + 1) % 24) n += hours[h];
    return n / total;
  };
  const windows: [YearPersona, number][] = [
    ["early_bird", span(4, 10)],
    ["lunch_breaker", span(10, 15)],
    ["golden_hour", span(15, 20)],
    ["night_owl", span(20, 4)],
  ];
  windows.sort((a, b) => b[1] - a[1]);
  return windows[0][1] >= 0.4 ? windows[0][0] : "wildcard";
}

type Cell = { lat: number; lng: number; visits: number; runs?: number };
/** The focus window is never tighter than this either side (≈ 900 m). */
const MAP_MIN_FOCUS_DEG = 0.008;

/**
 * Home turf from a year of route cells: the busiest ~28 km area, a window
 * around its centre, heat on a log scale so one daily loop doesn't wash out
 * every street walked once.
 */
export function buildHeatMap(
  cells: Cell[],
  routes: number,
  kinds: { runs: number; walks: number } = { runs: 0, walks: 0 },
): YearInReview["map"] {
  if (routes < MAP_MIN_ROUTES || cells.length < MAP_MIN_CELLS) return null;
  const placeKey = (c: Cell) =>
    `${Math.floor(c.lat / MAP_PLACE_DEG)}:${Math.floor(c.lng / MAP_PLACE_DEG)}`;
  const places = new Map<string, number>();
  for (const c of cells) places.set(placeKey(c), (places.get(placeKey(c)) ?? 0) + c.visits);
  let home = "";
  let best = -1;
  for (const [k, v] of places) {
    if (v > best) {
      best = v;
      home = k;
    }
  }
  let wLat = 0;
  let wLng = 0;
  let w = 0;
  for (const c of cells) {
    if (placeKey(c) !== home) continue;
    wLat += c.lat * c.visits;
    wLng += c.lng * c.visits;
    w += c.visits;
  }
  const cLat = wLat / w;
  const cLng = wLng / w;
  // A degree of longitude shrinks with latitude: widen the window to match.
  const lngSpan = MAP_HALF_SPAN_DEG / Math.max(0.2, Math.cos((cLat * Math.PI) / 180));
  const near = cells
    .filter((c) => Math.abs(c.lat - cLat) <= MAP_HALF_SPAN_DEG && Math.abs(c.lng - cLng) <= lngSpan)
    .sort((a, b) => b.visits - a.visits)
    .slice(0, MAP_MAX_CELLS);
  if (near.length < MAP_MIN_CELLS) return null;
  const top = Math.log(1 + near[0].visits);
  let minLat = 90;
  let maxLat = -90;
  let minLng = 180;
  let maxLng = -180;
  for (const c of near) {
    minLat = Math.min(minLat, c.lat);
    maxLat = Math.max(maxLat, c.lat);
    minLng = Math.min(minLng, c.lng);
    maxLng = Math.max(maxLng, c.lng);
  }
  // Focus: the visit-weighted middle ± 2.5 standard deviations, never
  // tighter than MAP_MIN_FOCUS_DEG (a straight out-and-back still gets a map). One long outing must not zoom the map out until the daily
  // loop is a speck.
  let fw = 0;
  let mLat = 0;
  let mLng = 0;
  for (const c of near) {
    fw += c.visits;
    mLat += c.lat * c.visits;
    mLng += c.lng * c.visits;
  }
  mLat /= fw;
  mLng /= fw;
  let vLat = 0;
  let vLng = 0;
  for (const c of near) {
    vLat += c.visits * (c.lat - mLat) ** 2;
    vLng += c.visits * (c.lng - mLng) ** 2;
  }
  const hLat = Math.max(MAP_MIN_FOCUS_DEG, 2.5 * Math.sqrt(vLat / fw));
  const hLng = Math.max(
    MAP_MIN_FOCUS_DEG / Math.max(0.2, Math.cos((mLat * Math.PI) / 180)),
    2.5 * Math.sqrt(vLng / fw),
  );
  const r5 = (n: number) => Math.round(n * 1e5) / 1e5;
  return {
    cells: near.map((c) => [
      c.lat,
      c.lng,
      Math.round((Math.log(1 + c.visits) / top) * 100) / 100,
    ]),
    cell_degrees: MAP_CELL_DEG,
    bounds: { min_lat: minLat, max_lat: maxLat, min_lng: minLng, max_lng: maxLng },
    routes,
    places: places.size,
    run_share: near.map((c) => Math.round((Math.min(c.runs ?? 0, c.visits) / c.visits) * 100) / 100),
    run_routes: kinds.runs,
    walk_routes: kinds.walks,
    focus: {
      min_lat: r5(mLat - hLat),
      max_lat: r5(mLat + hLat),
      min_lng: r5(mLng - hLng),
      max_lng: r5(mLng + hLng),
    },
  };
}

// ─── Cache ──────────────────────────────────────────────────────────────
// A review is ~20 reads. A finished year never changes except by an edit to
// old workouts, so it holds for hours; the running year (admin preview) for
// minutes.
const cache = new Map<string, { at: number; ttl: number; value: YearInReview }>();
const CACHE_MAX = 500;
const TTL_COMPLETE_MS = 6 * 3600_000;
const TTL_RUNNING_MS = 5 * 60_000;

export function clearYearInReviewCache(): void {
  cache.clear();
}

function parseYear(raw: string | undefined, today: string): number {
  const thisYear = parseInt(today.slice(0, 4), 10);
  if (raw === undefined) return thisYear - 1;
  if (!/^\d{4}$/.test(raw)) {
    throw new YearInReviewRequestError("invalid_year", "year must be a four-digit year");
  }
  const year = parseInt(raw, 10);
  if (year < YEAR_IN_REVIEW_FIRST_YEAR || year > thisYear) {
    throw new YearInReviewRequestError("invalid_year", "year is out of range");
  }
  return year;
}

/** Years the user has a review for; the running year only for admins. */
export async function getYearInReviewYears(userId: string): Promise<YearInReviewYears | null> {
  const base = await loadBase(userId);
  if (!base) return null;
  if (yearInReviewDisabled()) return { years: [], featured_year: null };
  const rows = await db.query<{ y: number; miles: number; days: number }>(
    `SELECT EXTRACT(YEAR FROM w.local_date)::int AS y,
            COALESCE(SUM(w.distance), 0)::float AS miles,
            COUNT(DISTINCT w.local_date)::int AS days
       FROM workouts w
      WHERE w.user_id = $1 AND w.local_date <= $2::date
        AND ${countedWorkoutSql("w")}
      GROUP BY 1 ORDER BY 1 DESC`,
    [userId, base.today],
  );
  const thisYear = parseInt(base.today.slice(0, 4), 10);
  const admin = base.role === "admin";
  const years = rows
    .filter((r) => r.y >= YEAR_IN_REVIEW_FIRST_YEAR && r.days >= YEAR_IN_REVIEW_MIN_ACTIVE_DAYS)
    .map((r) => ({
      year: Number(r.y),
      miles: r2(Number(r.miles)),
      active_days: Number(r.days),
      is_complete: Number(r.y) < thisYear,
    }))
    .filter((y) => y.is_complete || admin);
  // January is launch month: last year's review is the new one.
  const january = base.today.slice(5, 7) === "01";
  const featured = years.find((y) => y.year === thisYear - 1);
  // Outside January an admin is shown the RUNNING year on the Dashboard too,
  // so the launch tile can be tested before launch. Nobody else has that year
  // in `years` at all.
  const preview = admin ? years.find((y) => y.year === thisYear) : undefined;
  return {
    years,
    featured_year: january ? (featured?.year ?? null) : (preview?.year ?? null),
  };
}

export async function getYearInReview(
  userId: string,
  rawYear?: string,
): Promise<YearInReview | null> {
  const base = await loadBase(userId);
  if (!base) return null;
  if (yearInReviewDisabled()) {
    throw new YearInReviewRequestError("year_in_review_off", "Year in Miles is unavailable", 404);
  }
  const year = parseYear(rawYear, base.today);
  const Y0 = `${year}-01-01`;
  const Y1 = `${year}-12-31`;
  const isComplete = base.today > Y1;
  if (!isComplete && base.role !== "admin") {
    throw new YearInReviewRequestError(
      "year_not_ready",
      "This year's review opens on January 1",
      403,
    );
  }

  const key = `${userId}:${year}`;
  const hit = cache.get(key);
  if (hit && Date.now() - hit.at < hit.ttl) return hit.value;

  const value = await build(userId, base, year, Y0, Y1, isComplete);
  if (cache.size >= CACHE_MAX) cache.delete(cache.keys().next().value as string);
  cache.set(key, { at: Date.now(), ttl: isComplete ? TTL_COMPLETE_MS : TTL_RUNNING_MS, value });
  return value;
}

async function build(
  userId: string,
  base: UserBase,
  year: number,
  Y0: string,
  Y1: string,
  isComplete: boolean,
): Promise<YearInReview> {
  const upTo = isComplete ? Y1 : base.today;
  // The year's edges as instants, for timestamped tables: local midnight of
  // January 1 is that many minutes BEFORE the UTC one for an offset east.
  const edge = (ymd: string) =>
    new Date(Date.parse(`${ymd}T00:00:00Z`) - base.off * 60_000).toISOString();
  const T0 = edge(Y0);
  const T1 = edge(`${year + 1}-01-01`);
  const counted = countedWorkoutSql("w");
  const inYear = `w.user_id = $1 AND w.local_date BETWEEN $2::date AND $3::date AND ${counted}`;

  const empty: YearInReview = {
    year,
    is_complete: isComplete,
    available: false,
    unit_note: "miles",
    first_name: base.first_name,
    member_since: base.member_since,
    miles: null,
    streak: null,
    calendar: null,
    fastest_mile: null,
    clock: null,
    medals: null,
    crew: null,
    nudges: null,
    flamey: null,
    photos: null,
    buddy: null,
    map: null,
    weekdays: null,
    compete: null,
    friends_rank: null,
    previous: null,
    comeback: null,
    wins: { ghost_wins: 0, competition_wins: 0 },
    ghost: null,
  };

  const [doneDays, dayRows] = await Promise.all([
    fetchDoneDaysBetween(userId, Y0, upTo),
    db.query<{ d: string; miles: number; n: number; secs: number; ran: number }>(
      `SELECT to_char(w.local_date, 'YYYY-MM-DD') AS d, SUM(w.distance)::float AS miles,
              COUNT(*)::int AS n, COALESCE(SUM(w.total_duration), 0)::float AS secs,
              COALESCE(SUM(w.distance) FILTER (WHERE w.workout_type = 'running'), 0)::float AS ran
         FROM workouts w WHERE ${inYear} GROUP BY 1`,
      [userId, Y0, upTo],
    ),
  ]);
  if (doneDays.length < YEAR_IN_REVIEW_MIN_ACTIVE_DAYS) return empty;

  const blocked = await getBlockedIds(userId);
  const PERSON = `u.user_id, u.username, u.first_name, u.profile_image_url`;
  const person = (r: YearPerson): YearPerson => ({
    user_id: r.user_id,
    username: r.username ?? null,
    first_name: r.first_name ?? null,
    profile_image_url: r.profile_image_url ?? null,
  });

  const [
    totals,
    coverage,
    assists,
    eras,
    splits,
    clockRows,
    medalRows,
    memberCount,
    hypeTotals,
    topHyped,
    topFan,
    social,
    nudgeRows,
    nudgesReceived,
    flameyBadges,
    plus,
    perfect,
    outfits,
    flameyChanges,
    photoCount,
    photoRows,
    buddyRows,
    buddyTop,
    mapRows,
    mapRoutes,
    wins,
  ] = await Promise.all([
    db.query<{
      total: number;
      ran: number;
      walked: number;
      workouts: number;
      runs: number;
      secs: number;
      longest: number;
    }>(
      `SELECT COALESCE(SUM(w.distance), 0)::float AS total,
              COALESCE(SUM(w.distance) FILTER (WHERE w.workout_type = 'running'), 0)::float AS ran,
              COALESCE(SUM(w.distance) FILTER (WHERE w.workout_type <> 'running'), 0)::float AS walked,
              COUNT(*)::int AS workouts,
              (COUNT(*) FILTER (WHERE w.workout_type = 'running'))::int AS runs,
              COALESCE(SUM(w.total_duration), 0)::float AS secs,
              COALESCE(MAX(w.distance), 0)::float AS longest
         FROM workouts w WHERE ${inYear}`,
      [userId, Y0, upTo],
    ),
    db.query<{ d: string; kind: string }>(
      `SELECT to_char(local_date, 'YYYY-MM-DD') AS d, kind FROM streak_coverage
        WHERE user_id = $1 AND local_date BETWEEN $2::date AND $3::date`,
      [userId, Y0, upTo],
    ),
    db.query<{ n: number }>(
      `SELECT COUNT(*)::int AS n FROM streak_coverage
        WHERE source_user = $1 AND user_id <> $1
          AND local_date BETWEEN $2::date AND $3::date`,
      [userId, Y0, upTo],
    ),
    computeStreakEras(userId, upTo),
    db.query<{ m: number; pace: number; d: string; workout_type: string }>(
      `SELECT DISTINCT ON (EXTRACT(MONTH FROM w.local_date))
              EXTRACT(MONTH FROM w.local_date)::int AS m,
              ws.split_pace::float AS pace,
              to_char(w.local_date, 'YYYY-MM-DD') AS d,
              w.workout_type
         FROM workout_splits ws
         JOIN workouts w ON w.workout_id = ws.workout_id
        WHERE w.user_id = $1 AND w.local_date BETWEEN $2::date AND $3::date
          AND ${pbSplitFilterSql("w", "ws")}
          AND ws.split_pace <= ${MAX_PLAUSIBLE_MILE_SECONDS}
        ORDER BY EXTRACT(MONTH FROM w.local_date), ws.split_pace ASC, w.local_date ASC`,
      [userId, Y0, upTo],
    ),
    // A workout's START in its own local time: its end, shifted by its own
    // offset, less how long it ran. `AT TIME ZONE 'UTC'` first, so the hour
    // never depends on the session's timezone.
    db.query<{ h: number; n: number; weekend: number }>(
      `SELECT EXTRACT(HOUR FROM (w.device_end_date AT TIME ZONE 'UTC')
                + w.timezone_offset * INTERVAL '1 minute'
                - w.total_duration * INTERVAL '1 second')::int AS h,
              COUNT(*)::int AS n,
              (COUNT(*) FILTER (WHERE EXTRACT(DOW FROM w.local_date) IN (0, 6)))::int AS weekend
         FROM workouts w WHERE ${inYear} GROUP BY 1`,
      [userId, Y0, upTo],
    ),
    db.query<{
      badge_id: string;
      name: string;
      description: string;
      icon: string;
      rarity: string;
      category: string;
      earned_on: string;
      holders: number;
    }>(
      `WITH mine AS (
         SELECT ub.badge_id, ub.earned_at FROM user_badges ub
          WHERE ub.user_id = $1 AND ub.earned_at >= $2::timestamptz AND ub.earned_at < $3::timestamptz
       ), holders AS (
         SELECT x.badge_id, COUNT(*)::int AS n FROM user_badges x
          WHERE x.badge_id IN (SELECT badge_id FROM mine) GROUP BY 1
       )
       SELECT b.badge_id, b.name, b.description, b.icon, b.rarity, b.category,
              to_char(m.earned_at + $4::int * INTERVAL '1 minute', 'YYYY-MM-DD') AS earned_on,
              COALESCE(h.n, 1)::int AS holders
         FROM mine m
         JOIN badges b ON b.badge_id = m.badge_id
         LEFT JOIN holders h ON h.badge_id = m.badge_id`,
      [userId, T0, T1, base.off],
    ),
    db.query<{ n: number }>(`SELECT COUNT(*)::int AS n FROM users`),
    db.query<{ sent: number; received: number; people: number; hypers: number; day: string | null; day_n: number | null }>(
      `SELECT (SELECT COUNT(DISTINCT h.target_id) FROM hype_log h
                WHERE h.sender_id = $1 AND h.target_id <> $1
                  AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz)::int AS people,
              (SELECT COUNT(DISTINCT h.sender_id) FROM hype_log h
                WHERE h.target_id = $1 AND h.sender_id <> $1
                  AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz)::int AS hypers,
              b.d AS day, b.n AS day_n,
              (SELECT COUNT(*) FROM hype_log h
                WHERE h.sender_id = $1 AND h.target_id <> $1
                  AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz)::int AS sent,
              (SELECT COUNT(*) FROM hype_log h
                WHERE h.target_id = $1 AND h.sender_id <> $1
                  AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz)::int AS received
         FROM (SELECT 1) one
         LEFT JOIN LATERAL (
           SELECT to_char(h.created_at + $4::int * INTERVAL '1 minute', 'YYYY-MM-DD') AS d, COUNT(*)::int AS n
             FROM hype_log h
            WHERE h.sender_id = $1 AND h.target_id <> $1
              AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz
            GROUP BY 1 ORDER BY n DESC, d LIMIT 1) b ON TRUE`,
      [userId, T0, T1, base.off],
    ),
    db.query<YearPerson & { n: number }>(
      `SELECT ${PERSON}, COUNT(*)::int AS n
         FROM hype_log h JOIN users u ON u.user_id = h.target_id
        WHERE h.sender_id = $1 AND h.target_id <> $1
          AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz
          AND NOT (u.user_id = ANY($4::text[]))
        GROUP BY ${PERSON} ORDER BY n DESC, u.user_id LIMIT 5`,
      [userId, T0, T1, blocked],
    ),
    db.query<YearPerson & { n: number }>(
      `SELECT ${PERSON}, COUNT(*)::int AS n
         FROM hype_log h JOIN users u ON u.user_id = h.sender_id
        WHERE h.target_id = $1 AND h.sender_id <> $1
          AND h.created_at >= $2::timestamptz AND h.created_at < $3::timestamptz
          AND NOT (u.user_id = ANY($4::text[]))
        GROUP BY ${PERSON} ORDER BY n DESC, u.user_id LIMIT 5`,
      [userId, T0, T1, blocked],
    ),
    db.query<{ friends: number; brought: number; brought_all: number }>(
      `SELECT (SELECT COUNT(DISTINCT CASE WHEN f.user_id = $1 THEN f.friend_id ELSE f.user_id END)
                 FROM friendships f
                WHERE (f.user_id = $1 OR f.friend_id = $1) AND f.status = 'accepted'
                  AND f.created_at >= $2::timestamptz AND f.created_at < $3::timestamptz)::int AS friends,
              (SELECT COUNT(*) FROM referrals r
                WHERE r.referrer_id = $1
                  AND r.created_at >= $2::timestamptz AND r.created_at < $3::timestamptz)::int AS brought,
              (SELECT COUNT(*) FROM referrals r
                WHERE r.referrer_id = $1 AND r.created_at < $3::timestamptz)::int AS brought_all`,
      [userId, T0, T1],
    ),
    // "Landed" = that friend finished a counted workout within 18 hours of
    // the nudge. Only for people who are still friends and not blocked: the
    // count is about people the user can see today.
    db.query<YearPerson & { sent: number; landed: number; visible: boolean }>(
      `WITH n AS (
         SELECT i.user_id AS target_id, i.created_at FROM in_app_notifications i
          WHERE ${NUDGE_ROWS} AND i.data->>'user_id' = $1
            AND i.created_at >= $2::timestamptz AND i.created_at < $3::timestamptz
       )
       SELECT ${PERSON},
              COUNT(*)::int AS sent,
              (COUNT(*) FILTER (WHERE EXISTS (
                 SELECT 1 FROM workouts w
                  WHERE w.user_id = n.target_id
                    AND w.device_end_date > n.created_at
                    AND w.device_end_date < n.created_at + INTERVAL '18 hours'
                    AND ${counted})))::int AS landed,
              (NOT (u.user_id = ANY($4::text[])) AND EXISTS (
                 SELECT 1 FROM friendships f
                  WHERE f.status = 'accepted'
                    AND ((f.user_id = $1 AND f.friend_id = u.user_id)
                      OR (f.friend_id = $1 AND f.user_id = u.user_id)))) AS visible
         FROM n JOIN users u ON u.user_id = n.target_id
        WHERE n.target_id <> $1
        GROUP BY ${PERSON}
        ORDER BY sent DESC, u.user_id`,
      [userId, T0, T1, blocked],
    ),
    db.query<{ n: number }>(
      `SELECT COUNT(*)::int AS n FROM in_app_notifications i
        WHERE ${NUDGE_ROWS} AND i.user_id = $1
          AND COALESCE(i.data->>'user_id', '') <> $1
          AND i.created_at >= $2::timestamptz AND i.created_at < $3::timestamptz`,
      [userId, T0, T1],
    ),
    db.query<{ badge_id: string; before: boolean }>(
      `SELECT badge_id, (earned_at < $2::timestamptz) AS before FROM user_badges
        WHERE user_id = $1 AND earned_at < $3::timestamptz`,
      [userId, T0, T1],
    ),
    isPlusActive(userId),
    perfectMonths(userId),
    db.query<{ n: number }>(
      `SELECT COUNT(*)::int AS n FROM flamey_outfits WHERE user_id = $1`,
      [userId],
    ),
    db
      .query<{ kind: string; n: number }>(
        `SELECT kind, COUNT(*)::int AS n FROM flamey_change_log
          WHERE user_id = $1 AND created_at >= $2::timestamptz AND created_at < $3::timestamptz
          GROUP BY 1`,
        [userId, T0, T1],
      )
      .catch(() => [] as { kind: string; n: number }[]),
    db.query<{ n: number }>(
      `SELECT COUNT(*)::int AS n FROM posts p
        WHERE p.user_id = $1 AND p.deleted_at IS NULL AND p.is_auto IS NOT TRUE
          AND p.media_url <> '' AND p.local_date BETWEEN $2::date AND $3::date`,
      [userId, Y0, upTo],
    ),
    db.query<{ post_id: string; media_url: string; d: string; caption: string | null; hypes: number }>(
      `SELECT p.post_id, p.media_url, to_char(p.local_date, 'YYYY-MM-DD') AS d, p.caption,
              (SELECT COUNT(*) FROM hype_log h
                WHERE h.target_id = $1 AND h.context_type = 'post'
                  AND h.context_id = p.post_id::text AND h.sender_id <> $1)::int AS hypes
         FROM posts p
        WHERE p.user_id = $1 AND p.deleted_at IS NULL AND p.is_auto IS NOT TRUE
          AND p.media_url <> '' AND p.local_date BETWEEN $2::date AND $3::date
        ORDER BY hypes DESC, p.created_at DESC LIMIT 6`,
      [userId, Y0, upTo],
    ),
    // The archive's rule (`getBuddyHistory`): the session completed, the
    // viewer finished it, and someone else did too.
    db.query<{ act: string | null; miles: number }>(
      `SELECT COALESCE(me.activity_type, s.activity_type) AS act,
              COALESCE(me.final_distance_miles, me.distance_miles)::float AS miles
         FROM buddy_session_participants me
         JOIN buddy_sessions s ON s.id = me.session_id
        WHERE me.user_id = $1 AND me.status = 'finished' AND me.hidden_at IS NULL
          AND s.status = 'completed'
          AND s.local_date BETWEEN $2::date AND $3::date
          AND EXISTS (
            SELECT 1 FROM buddy_session_participants o
             WHERE o.session_id = s.id AND o.user_id <> $1 AND o.status = 'finished'
               AND NOT (o.user_id = ANY($4::text[])))`,
      [userId, Y0, upTo, blocked],
    ),
    db.query<YearPerson & { n: number; miles: number }>(
      `SELECT ${PERSON}, COUNT(*)::int AS n,
              ROUND(SUM(COALESCE(me.final_distance_miles, me.distance_miles))::numeric, 2)::float AS miles
         FROM buddy_session_participants me
         JOIN buddy_sessions s ON s.id = me.session_id
         JOIN buddy_session_participants them
           ON them.session_id = me.session_id AND them.user_id <> me.user_id
         JOIN users u ON u.user_id = them.user_id
        WHERE me.user_id = $1 AND me.status = 'finished' AND me.hidden_at IS NULL
          AND them.status = 'finished' AND s.status = 'completed'
          AND s.local_date BETWEEN $2::date AND $3::date
          AND NOT (u.user_id = ANY($4::text[]))
          AND EXISTS (
            SELECT 1 FROM friendships f
             WHERE f.user_id = $1 AND f.friend_id = u.user_id AND f.status = 'accepted')
        GROUP BY ${PERSON}
        ORDER BY n DESC, miles DESC, u.user_id LIMIT 3`,
      [userId, Y0, upTo, blocked],
    ),
    // Every third point of each route, snapped to a ~110 m grid; a cell's
    // heat is how many DIFFERENT workouts crossed it. Stealth workouts have
    // no route row, so they are never here.
    db.query<{ lat: number; lng: number; visits: number; runs: number }>(
      `SELECT round((e.pt->>0)::numeric, 3)::float AS lat,
              round((e.pt->>1)::numeric, 3)::float AS lng,
              COUNT(DISTINCT w.workout_id)::int AS visits,
              (COUNT(DISTINCT w.workout_id) FILTER (WHERE w.workout_type = 'running'))::int AS runs
         FROM workouts w
         JOIN workout_routes r ON r.workout_id = w.workout_id
         CROSS JOIN LATERAL jsonb_array_elements(r.route) WITH ORDINALITY AS e(pt, i)
        WHERE ${inYear} AND e.i % 3 = 1
        GROUP BY 1, 2
        ORDER BY visits DESC
        LIMIT 8000`,
      [userId, Y0, upTo],
    ),
    db.query<{ n: number; runs: number }>(
      `SELECT COUNT(*)::int AS n,
              (COUNT(*) FILTER (WHERE w.workout_type = 'running'))::int AS runs
         FROM workouts w
         JOIN workout_routes r ON r.workout_id = w.workout_id
        WHERE ${inYear}`,
      [userId, Y0, upTo],
    ),
    db.query<{ ghost: number; comps: number }>(
      `SELECT (SELECT COUNT(*) FROM workouts w
                WHERE ${inYear} AND w.ghost_margin_seconds > 0)::int AS ghost,
              (SELECT COUNT(*) FROM competitions c
                WHERE c.winner = $1 AND c.ended
                  AND c.end_date BETWEEN $2::date AND $3::date)::int AS comps`,
      [userId, Y0, upTo],
    ),
  ]);

  // ── Miles ─────────────────────────────────────────────────────────────
  const t = totals[0];
  const byMonth = new Array<number>(12).fill(0);
  const ghostRows = await db.query<{ wins: number; friend_wins: number; best: number; d: string | null }>(
    `SELECT COUNT(*)::int AS wins,
            (COUNT(*) FILTER (WHERE w.ghost_friend_user_id IS NOT NULL))::int AS friend_wins,
            COALESCE(MAX(w.ghost_margin_seconds), 0)::float AS best,
            (SELECT to_char(b.local_date, 'YYYY-MM-DD') FROM workouts b
              WHERE b.user_id = $1 AND b.local_date BETWEEN $2::date AND $3::date
                AND ${countedWorkoutSql("b")} AND b.ghost_margin_seconds > 0
              ORDER BY b.ghost_margin_seconds DESC, b.local_date LIMIT 1) AS d
       FROM workouts w
      WHERE ${inYear} AND w.ghost_margin_seconds > 0`,
    [userId, Y0, upTo],
  );
  const longestRows = await db.query<{ miles: number; d: string; workout_type: string; secs: number; cal: number }>(
    `SELECT w.distance::float AS miles, to_char(w.local_date, 'YYYY-MM-DD') AS d,
            w.workout_type, COALESCE(w.total_duration, 0)::float AS secs,
            COALESCE(w.calories, 0)::float AS cal
       FROM workouts w
      WHERE ${inYear}
      ORDER BY w.distance DESC, w.local_date LIMIT 1`,
    [userId, Y0, upTo],
  );
  // ── Compete, rank, last year ──────────────────────────────────────────
  const P0 = `${year - 1}-01-01`;
  const P1 = `${year - 1}-12-31`;
  const sameDay = upTo.slice(5) === "02-29" ? "02-28" : upTo.slice(5);
  const pauseRows = await db.query<{
    n: number; days: number; frozen: number; first_day: string | null; back_on: string | null;
    active: boolean | null; miles: number; days_moved: number;
  }>(
    `WITH p AS (
       SELECT GREATEST(started_on, $2::date) AS s,
              LEAST(COALESCE(resumed_on, $3::date + 1), $3::date + 1) AS e,
              frozen_streak, resumed_on
         FROM streak_pauses
        WHERE user_id = $1 AND started_on <= $3::date
          AND COALESCE(resumed_on, $3::date + 1) > $2::date
     )
     SELECT COUNT(*)::int AS n,
            COALESCE(SUM(e - s), 0)::int AS days,
            COALESCE(MAX(frozen_streak), 0)::int AS frozen,
            to_char(MIN(s), 'YYYY-MM-DD') AS first_day,
            to_char(MAX(resumed_on) FILTER (WHERE resumed_on <= $3::date), 'YYYY-MM-DD') AS back_on,
            BOOL_OR(resumed_on IS NULL) AS active,
            (SELECT COALESCE(SUM(w.distance), 0)::float FROM workouts w
              WHERE ${inYear} AND EXISTS (SELECT 1 FROM p WHERE w.local_date >= p.s AND w.local_date < p.e)) AS miles,
            (SELECT COUNT(DISTINCT w.local_date)::int FROM workouts w
              WHERE ${inYear} AND EXISTS (SELECT 1 FROM p WHERE w.local_date >= p.s AND w.local_date < p.e)) AS days_moved
       FROM p`,
    [userId, Y0, upTo],
  );
  const pz = pauseRows[0];
  const comeback: YearInReview["comeback"] =
    pz && Number(pz.n) > 0 && Number(pz.days) > 0 && pz.first_day
      ? {
          pauses: Number(pz.n),
          days: Number(pz.days),
          frozen_streak: Number(pz.frozen),
          first_day: pz.first_day,
          back_on: pz.back_on ?? null,
          still_paused: pz.active === true && !isComplete,
          miles: r2(Number(pz.miles)),
          days_moved: Number(pz.days_moved),
        }
      : null;
  const friendOfViewer = (col: string) => `EXISTS (
                 SELECT 1 FROM friendships f
                  WHERE f.status = 'accepted'
                    AND ((f.user_id = $1 AND f.friend_id = ${col})
                      OR (f.friend_id = $1 AND f.user_id = ${col})))`;
  const [
    compRows,
    duelRows,
    rankRows,
    prevTotals,
    prevDone,
    friendRows,
    nudgerRows,
    raceRows,
  ] = await Promise.all([
    db.query<{ n: number; wins: number; podiums: number }>(
      `SELECT COUNT(*)::int AS n,
              (COUNT(*) FILTER (WHERE c.winner = $1))::int AS wins,
              (COUNT(*) FILTER (WHERE c.winner = $1 OR cu.placement BETWEEN 1 AND 3))::int AS podiums
         FROM competition_users cu
         JOIN competitions c ON c.id = cu.competition_id
        WHERE cu.user_id = $1 AND cu.invite_status = 'accepted' AND c.ended
          AND c.end_date BETWEEN $2::date AND $3::date`,
      [userId, Y0, upTo],
    ),
    // Scored the way the Head-to-Head history scores them (`getMatchupHistory`):
    // miles re-derived at 2 decimals, a blocked rival's duels hidden whole.
    db.query<YearPerson & { won: number; lost: number; tied: number }>(
      `WITH d AS (
         SELECT m.rival_id,
                ROUND(COALESCE((SELECT SUM(w.distance) FROM workouts w
                                 WHERE w.user_id = m.user_id AND w.local_date = m.local_date
                                   AND w.deleted_at IS NULL AND w.exclusion_reason IS NULL), 0)::numeric, 2) AS mine,
                ROUND(COALESCE((SELECT SUM(w.distance) FROM workouts w
                                 WHERE w.user_id = m.rival_id AND w.local_date = m.local_date
                                   AND w.deleted_at IS NULL AND w.exclusion_reason IS NULL), 0)::numeric, 2) AS theirs
           FROM h2h_matchups m
          WHERE m.user_id = $1 AND m.resolved_at IS NOT NULL
            AND m.local_date BETWEEN $2::date AND $3::date
            AND NOT (m.rival_id = ANY($4::text[]))
       )
       SELECT ${PERSON},
              (COUNT(*) FILTER (WHERE d.mine > d.theirs))::int AS won,
              (COUNT(*) FILTER (WHERE d.mine < d.theirs))::int AS lost,
              (COUNT(*) FILTER (WHERE d.mine = d.theirs))::int AS tied
         FROM d JOIN users u ON u.user_id = d.rival_id
        GROUP BY ${PERSON}
        ORDER BY COUNT(*) DESC, u.user_id`,
      [userId, Y0, upTo, blocked],
    ),
    db.query<{ of: number; rank: number }>(
      `WITH crew AS (
         SELECT $1::text AS user_id
         UNION
         SELECT CASE WHEN f.user_id = $1 THEN f.friend_id ELSE f.user_id END
           FROM friendships f
          WHERE (f.user_id = $1 OR f.friend_id = $1) AND f.status = 'accepted'
       ), totals AS (
         SELECT c.user_id,
                COALESCE((SELECT SUM(w.distance) FROM workouts w
                           WHERE w.user_id = c.user_id
                             AND w.local_date BETWEEN $2::date AND $3::date
                             AND ${counted}), 0) AS miles
           FROM crew c
          WHERE NOT (c.user_id = ANY($4::text[]))
       )
       SELECT (SELECT COUNT(*) FROM totals)::int AS of,
              (SELECT COUNT(*) + 1 FROM totals t
                WHERE t.miles > (SELECT miles FROM totals WHERE user_id = $1))::int AS rank`,
      [userId, Y0, upTo, blocked],
    ),
    db.query<{ total: number; to_date: number; workouts: number }>(
      `SELECT COALESCE(SUM(w.distance), 0)::float AS total,
              COALESCE(SUM(w.distance) FILTER (WHERE w.local_date <= $4::date), 0)::float AS to_date,
              COUNT(*)::int AS workouts
         FROM workouts w
        WHERE w.user_id = $1 AND w.local_date BETWEEN $2::date AND $3::date AND ${counted}`,
      [userId, P0, P1, `${year - 1}-${sameDay}`],
    ),
    year - 1 >= YEAR_IN_REVIEW_FIRST_YEAR ? fetchDoneDaysBetween(userId, P0, P1) : Promise.resolve([]),
    // The same crew and totals as the rank above, so a place here is the
    // place there. A total leaves the query only for a listed friend: never
    // for one who is private, blocked or has no miles.
    db.query<YearPerson & { rank: number; is_me: boolean; miles: number }>(
      `WITH crew AS (
         SELECT $1::text AS user_id
         UNION
         SELECT CASE WHEN f.user_id = $1 THEN f.friend_id ELSE f.user_id END
           FROM friendships f
          WHERE (f.user_id = $1 OR f.friend_id = $1) AND f.status = 'accepted'
       ), totals AS (
         SELECT c.user_id,
                COALESCE((SELECT SUM(w.distance) FROM workouts w
                           WHERE w.user_id = c.user_id
                             AND w.local_date BETWEEN $2::date AND $3::date
                             AND ${counted}), 0) AS miles
           FROM crew c
          WHERE NOT (c.user_id = ANY($4::text[]))
       ), ranked AS (
         SELECT t.user_id, t.miles, (RANK() OVER (ORDER BY t.miles DESC))::int AS rank
           FROM totals t
       ), vis AS (
         SELECT r.user_id, r.rank, r.miles, ROW_NUMBER() OVER (ORDER BY r.rank, r.user_id) AS rn
           FROM ranked r
          WHERE r.user_id <> $1 AND r.miles > 0 AND ${OWNER_NOT_PRIVATE_SQL("r.user_id")}
       )
       SELECT ${PERSON}, x.rank, x.miles::float AS miles, (u.user_id = $1) AS is_me
         FROM (SELECT v.user_id, v.rank, v.miles FROM vis v WHERE v.rn <= $5::int
               UNION ALL
               SELECT r.user_id, r.rank, r.miles FROM ranked r WHERE r.user_id = $1) x
         JOIN users u ON u.user_id = x.user_id
        ORDER BY x.rank, (u.user_id = $1) DESC, u.user_id`,
      [userId, Y0, upTo, blocked, FRIENDS_LIST_MAX],
    ),
    db.query<YearPerson & { n: number }>(
      `SELECT ${PERSON}, COUNT(*)::int AS n
         FROM in_app_notifications i
         JOIN users u ON u.user_id = i.data->>'user_id'
        WHERE ${NUDGE_ROWS} AND i.user_id = $1 AND u.user_id <> $1
          AND i.created_at >= $2::timestamptz AND i.created_at < $3::timestamptz
          AND NOT (u.user_id = ANY($4::text[]))
          AND ${friendOfViewer("u.user_id")}
        GROUP BY ${PERSON}
        ORDER BY n DESC, u.user_id LIMIT ${NUDGE_BOARD_MAX}`,
      [userId, T0, T1, blocked],
    ),
    // The friend is joined only while they may still be named (a friend, not
    // blocked, not gone private): the race stays, as "a friend's ghost", when they may not.
    db.query<
      Partial<YearPerson> & {
        d: string;
        workout_type: string;
        miles: number;
        margin: number;
        target: number;
        friend_ghost: boolean;
      }
    >(
      `SELECT ${PERSON},
              to_char(w.local_date, 'YYYY-MM-DD') AS d, w.workout_type,
              w.distance::float AS miles,
              w.ghost_margin_seconds::float AS margin,
              w.ghost_target_seconds::float AS target,
              (w.ghost_friend_user_id IS NOT NULL
                AND w.ghost_friend_user_id <> $1) AS friend_ghost
         FROM workouts w
         LEFT JOIN users u
           ON u.user_id = w.ghost_friend_user_id AND u.user_id <> $1
          AND NOT (u.user_id = ANY($4::text[]))
          AND ${friendOfViewer("u.user_id")}
          AND ${OWNER_NOT_PRIVATE_SQL("u.user_id")}
        WHERE ${inYear}
          AND w.ghost_margin_seconds IS NOT NULL
          AND w.ghost_target_seconds > 0
          AND w.ghost_target_seconds - w.ghost_margin_seconds > 0
        ORDER BY w.local_date DESC, w.device_end_date DESC, w.workout_id
        LIMIT ${GHOST_RACES_MAX}`,
      [userId, Y0, upTo, blocked],
    ),
  ]);
  const duels = duelRows.reduce(
    (a, r) => ({ won: a.won + Number(r.won), lost: a.lost + Number(r.lost), tied: a.tied + Number(r.tied) }),
    { won: 0, lost: 0, tied: 0 },
  );
  const comps = Number(compRows[0]?.n ?? 0);
  const compete: YearInReview["compete"] =
    comps + duels.won + duels.lost + duels.tied > 0
      ? {
          competitions: comps,
          competition_wins: Number(compRows[0]?.wins ?? 0),
          podiums: Number(compRows[0]?.podiums ?? 0),
          duels,
          rival: duelRows[0]
            ? {
                ...person(duelRows[0]),
                won: Number(duelRows[0].won),
                lost: Number(duelRows[0].lost),
                tied: Number(duelRows[0].tied),
              }
            : null,
        }
      : null;
  const friendsRank: YearInReview["friends_rank"] =
    Number(rankRows[0]?.of ?? 0) >= 2
      ? {
          rank: Number(rankRows[0].rank),
          of: Number(rankRows[0].of),
          friends: friendRows.map((f) => ({
            ...person(f),
            rank: Number(f.rank),
            is_me: f.is_me === true,
            miles: r2(Number(f.miles)),
          })),
        }
      : null;
  const previous: YearInReview["previous"] =
    prevDone.length >= YEAR_IN_REVIEW_MIN_ACTIVE_DAYS
      ? {
          year: year - 1,
          miles: r2(Number(prevTotals[0]?.total ?? 0)),
          miles_to_date: r2(Number(prevTotals[0]?.to_date ?? 0)),
          active_days: prevDone.length,
          workouts: Number(prevTotals[0]?.workouts ?? 0),
        }
      : null;

  // ── Best seven days, and the days of the week ─────────────────────────
  const byDay = new Map(dayRows.map((r) => [dayOfYear(r.d), Number(r.miles)]));
  const ymdOf = (i: number) => new Date(Date.UTC(year, 0, 1 + i)).toISOString().slice(0, 10);
  let bestWeek: NonNullable<YearInReview["miles"]>["best_week"] = null;
  const lastDay = dayOfYear(upTo);
  for (let start = 0; start + 6 <= lastDay; start++) {
    let sum = 0;
    let days = 0;
    for (let i = start; i < start + 7; i++) {
      const m = byDay.get(i);
      if (m) {
        sum += m;
        days++;
      }
    }
    if (sum > 0 && (!bestWeek || r2(sum) > bestWeek.miles)) {
      bestWeek = { start_date: ymdOf(start), end_date: ymdOf(start + 6), miles: r2(sum), days };
    }
  }
  const weekdayMiles = new Array<number>(7).fill(0);
  const weekdayDays = new Array<number>(7).fill(0);
  for (const [i, m] of byDay) {
    const dow = new Date(Date.UTC(year, 0, 1 + i)).getUTCDay();
    weekdayMiles[dow] += m;
    weekdayDays[dow]++;
  }
  const weekdays: YearInReview["weekdays"] = {
    miles: weekdayMiles.map(r2),
    days: weekdayDays,
    top: weekdayMiles.indexOf(Math.max(...weekdayMiles)),
  };

  let biggest: (typeof dayRows)[number] | null = null;
  for (const row of dayRows) {
    const miles = Number(row.miles);
    byMonth[parseInt(row.d.slice(5, 7), 10) - 1] += miles;
    if (!biggest || miles > Number(biggest.miles)) biggest = row;
  }
  let bestMonth: { month: number; miles: number } | null = null;
  byMonth.forEach((miles, i) => {
    if (miles > 0 && (!bestMonth || miles > bestMonth.miles)) bestMonth = { month: i + 1, miles: r2(miles) };
  });
  const miles: YearInReview["miles"] = {
    total: r2(Number(t.total)),
    ran: r2(Number(t.ran)),
    walked: r2(Number(t.walked)),
    workouts: Number(t.workouts),
    runs: Number(t.runs),
    walks: Number(t.workouts) - Number(t.runs),
    total_duration_seconds: Math.round(Number(t.secs)),
    longest_workout_miles: r2(Number(t.longest)),
    longest_workout: longestRows[0]
      ? {
          miles: r2(Number(longestRows[0].miles)),
          date: longestRows[0].d,
          workout_type: longestRows[0].workout_type,
          duration_seconds: Math.round(Number(longestRows[0].secs ?? 0)),
          calories: Math.round(Number(longestRows[0].cal ?? 0)),
        }
      : null,
    biggest_day: biggest
      ? {
          date: biggest.d,
          miles: r2(Number(biggest.miles)),
          workouts: Number(biggest.n),
          duration_seconds: Math.round(Number(biggest.secs)),
          ran: r2(Number(biggest.ran)),
          walked: r2(Number(biggest.miles) - Number(biggest.ran)),
        }
      : null,
    best_month: bestMonth,
    best_week: bestWeek,
    by_month: byMonth.map(r2),
  };

  // ── Calendar ──────────────────────────────────────────────────────────
  const daysInYear = isLeap(year) ? 366 : 365;
  const elapsed = dayOfYear(upTo) + 1;
  const marks = new Array<string>(daysInYear).fill("0");
  for (let i = elapsed; i < daysInYear; i++) marks[i] = ".";
  for (const d of doneDays) marks[dayOfYear(d)] = "1";
  let coveredDays = 0;
  for (const c of coverage) {
    const i = dayOfYear(c.d);
    if (marks[i] === "0") {
      marks[i] = "2";
      coveredDays++;
    }
  }
  const kinds = new Array<string>(daysInYear).fill(".");
  for (const r of dayRows) {
    const ran = Number(r.ran);
    const walked = Number(r.miles) - ran;
    kinds[dayOfYear(r.d)] = ran > 0.005 ? (walked > 0.005 ? "b" : "r") : "w";
  }
  const calendar: YearInReview["calendar"] = {
    days: marks.join(""),
    kinds: kinds.join(""),
    days_in_year: daysInYear,
    days_elapsed: elapsed,
    active_days: doneDays.length,
    covered_days: coveredDays,
    streaks_saved: coverage.filter((c) => c.kind !== "double_down_recover").length,
    tokens_used: coverage.length,
    assists_given: Number(assists[0]?.n ?? 0),
  };

  // ── Longest streak inside the year ────────────────────────────────────
  let streak: YearInReview["streak"] = null;
  for (const era of eras.eras) {
    if (era.end_date < Y0) continue;
    const start = era.start_date < Y0 ? Y0 : era.start_date;
    const days = Math.min(era.length, daysBetween(start, era.end_date) + 1);
    if (days > 0 && (!streak || days > streak.days)) {
      streak = {
        days,
        start_date: start,
        end_date: era.end_date,
        began_before_year: era.start_date < Y0,
        full_length: era.length,
        is_current: era.is_current && !isComplete,
      };
    }
  }

  // ── Fastest mile ──────────────────────────────────────────────────────
  let fastest: YearInReview["fastest_mile"] = null;
  if (splits.length) {
    const perMonth = new Array<number | null>(12).fill(null);
    for (const s of splits) perMonth[Number(s.m) - 1] = Math.round(Number(s.pace));
    const best = splits.reduce((a, b) => (Number(b.pace) < Number(a.pace) ? b : a));
    const first = splits.reduce((a, b) => (Number(b.m) < Number(a.m) ? b : a));
    fastest = {
      pace_seconds: Math.round(Number(best.pace)),
      date: best.d,
      workout_type: best.workout_type,
      by_month: perMonth,
      first_month:
        Number(first.m) !== Number(best.m)
          ? { month: Number(first.m), pace_seconds: Math.round(Number(first.pace)) }
          : null,
    };
  }

  // ── Clock ─────────────────────────────────────────────────────────────
  let clock: YearInReview["clock"] = null;
  if (Number(t.workouts) >= YEAR_IN_REVIEW_MIN_CLOCK_WORKOUTS) {
    const hours = new Array<number>(24).fill(0);
    let weekend = 0;
    for (const row of clockRows) {
      const h = ((Number(row.h) % 24) + 24) % 24;
      hours[h] += Number(row.n);
      weekend += Number(row.weekend);
    }
    const total = hours.reduce((a, b) => a + b, 0);
    const share = total ? weekend / total : 0;
    clock = {
      persona: personaFor(hours, share),
      hours,
      peak_hour: hours.indexOf(Math.max(...hours)),
      weekend_share: r2(share),
      workouts: total,
    };
  }

  // ── Medals ────────────────────────────────────────────────────────────
  let medals: YearInReview["medals"] = null;
  if (medalRows.length) {
    const members = Math.max(1, Number(memberCount[0]?.n ?? 1));
    const tier: Record<string, number> = { legendary: 0, rare: 1, common: 2 };
    const sorted = [...medalRows].sort(
      (a, b) =>
        (tier[a.rarity] ?? 3) - (tier[b.rarity] ?? 3) ||
        Number(a.holders) - Number(b.holders) ||
        a.badge_id.localeCompare(b.badge_id),
    );
    const count = (r: string) => medalRows.filter((m) => m.rarity === r).length;
    medals = {
      earned: medalRows.length,
      by_rarity: { common: count("common"), rare: count("rare"), legendary: count("legendary") },
      rarest: sorted.slice(0, 3).map((m) => ({
        badge_id: m.badge_id,
        name: m.name,
        description: m.description,
        icon: m.icon,
        rarity: m.rarity,
        category: m.category,
        earned_on: m.earned_on,
        owner_share: Math.min(1, Math.round((Number(m.holders) / members) * 1000) / 1000),
      })),
    };
  }

  // ── Crew ──────────────────────────────────────────────────────────────
  const withCount = (rows: (YearPerson & { n: number })[]) =>
    rows[0] ? { ...person(rows[0]), count: Number(rows[0].n) } : null;
  const sent = Number(hypeTotals[0]?.sent ?? 0);
  const received = Number(hypeTotals[0]?.received ?? 0);
  const s = social[0];
  const crew: YearInReview["crew"] =
    sent + received + Number(s?.brought_all ?? 0) + Number(s?.friends ?? 0) > 0
      ? {
          hypes_sent: sent,
          hypes_received: received,
          top_hyped: withCount(topHyped),
          top_fan: withCount(topFan),
          hyped: topHyped.map((r) => ({ ...person(r), count: Number(r.n) })),
          fans: topFan.map((r) => ({ ...person(r), count: Number(r.n) })),
          people_hyped: Number(hypeTotals[0]?.people ?? 0),
          people_who_hyped: Number(hypeTotals[0]?.hypers ?? 0),
          biggest_day: hypeTotals[0]?.day
            ? { date: hypeTotals[0].day, count: Number(hypeTotals[0].day_n ?? 0) }
            : null,
          friends_made: Number(s?.friends ?? 0),
          brought_in: Number(s?.brought ?? 0),
          brought_in_all_time: Number(s?.brought_all ?? 0),
        }
      : null;

  // ── Nudges ────────────────────────────────────────────────────────────
  let nudges: YearInReview["nudges"] = null;
  const nudgesSent = nudgeRows.reduce((a, r) => a + Number(r.sent), 0);
  if (nudgesSent > 0) {
    const visible = nudgeRows.filter((r) => r.visible);
    nudges = {
      sent: nudgesSent,
      received: Number(nudgesReceived[0]?.n ?? 0),
      landed: visible.reduce((a, r) => a + Number(r.landed), 0),
      top_nudged: visible[0] ? { ...person(visible[0]), count: Number(visible[0].sent) } : null,
      top_nudged_list: visible
        .slice(0, NUDGE_BOARD_MAX)
        .map((r) => ({ ...person(r), count: Number(r.sent) })),
      top_nudgers: nudgerRows.map((r) => ({ ...person(r), count: Number(r.n) })),
    };
  }

  // ── Flamey ────────────────────────────────────────────────────────────
  // Owned at the year's end vs owned going in: the same catalog rule with the
  // badges and perfect months of each moment.
  const monthsThrough = (y: number) =>
    new Set([...perfect].filter(([, first]) => first <= y).map(([m]) => m));
  const ownedEnd = ownedFlameyItemIds(
    flameyBadges.map((b) => b.badge_id),
    userId,
    plus,
    monthsThrough(year),
  );
  const ownedStart = ownedFlameyItemIds(
    flameyBadges.filter((b) => b.before).map((b) => b.badge_id),
    userId,
    plus,
    monthsThrough(year - 1),
  );
  const closetEnd = clientOwnedItemIds(ownedEnd);
  const closetStart = new Set(clientOwnedItemIds(ownedStart));
  const changes = (kind: string) => Number(flameyChanges.find((c) => c.kind === kind)?.n ?? 0);
  const flamey: YearInReview["flamey"] = {
    name: base.flamey_name ?? null,
    look: servedFlameyLook(base.flamey_look, ownedEnd),
    closet_items: closetEnd.length,
    unlocked_this_year: closetEnd.filter((id) => !closetStart.has(id)).length,
    saved_outfits: Number(outfits[0]?.n ?? 0),
    outfit_changes: changes("look"),
    name_changes: changes("name"),
  };

  // ── Photos ────────────────────────────────────────────────────────────
  const photos: YearInReview["photos"] =
    Number(photoCount[0]?.n ?? 0) > 0
      ? {
          count: Number(photoCount[0].n),
          top: photoRows.map((p) => ({
            post_id: p.post_id,
            media_url: p.media_url,
            date: p.d,
            caption: p.caption ?? null,
            hypes: Number(p.hypes),
          })),
        }
      : null;

  // ── Buddy walks and runs ──────────────────────────────────────────────
  let buddy: YearInReview["buddy"] = null;
  if (buddyRows.length) {
    const runs = buddyRows.filter((b) => (b.act ?? "").toLowerCase().startsWith("run")).length;
    buddy = {
      total: buddyRows.length,
      walks: buddyRows.length - runs,
      runs,
      miles_together: r2(buddyRows.reduce((a, b) => a + Number(b.miles ?? 0), 0)),
      top: buddyTop.map((b) => ({ ...person(b), count: Number(b.n), miles: Number(b.miles) })),
    };
  }

  return {
    ...empty,
    available: true,
    miles,
    streak,
    calendar,
    fastest_mile: fastest,
    clock,
    medals,
    crew,
    nudges,
    flamey,
    photos,
    buddy,
    map: buildHeatMap(
      mapRows.map((c) => ({
        lat: Number(c.lat),
        lng: Number(c.lng),
        visits: Number(c.visits),
        runs: Number(c.runs),
      })),
      Number(mapRoutes[0]?.n ?? 0),
      {
        runs: Number(mapRoutes[0]?.runs ?? 0),
        walks: Number(mapRoutes[0]?.n ?? 0) - Number(mapRoutes[0]?.runs ?? 0),
      },
    ),
    weekdays,
    compete,
    friends_rank: friendsRank,
    previous,
    comeback,
    ghost:
      Number(ghostRows[0]?.wins ?? 0) > 0 && ghostRows[0].d
        ? {
            wins: Number(ghostRows[0].wins),
            best_margin_seconds: Math.round(Number(ghostRows[0].best)),
            best_date: ghostRows[0].d,
            friend_wins: Number(ghostRows[0].friend_wins),
            races: raceRows.map((g) => ({
              date: g.d,
              workout_type: g.workout_type,
              workout_miles: r2(Number(g.miles)),
              seconds: Math.round(Number(g.target)) - Math.round(Number(g.margin)),
              ghost_seconds: Math.round(Number(g.target)),
              margin_seconds: Math.round(Number(g.margin)),
              won: Number(g.margin) > 0,
              friend_ghost: g.friend_ghost === true,
              friend: g.user_id ? person(g as YearPerson) : null,
            })),
          }
        : null,
    wins: {
      ghost_wins: Number(wins[0]?.ghost ?? 0),
      competition_wins: Number(wins[0]?.comps ?? 0),
    },
  };
}
