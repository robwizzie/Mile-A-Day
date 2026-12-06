/**
 * Year in Miles check.
 *
 * `GET /users/:id/year-in-review` (yearInReviewService) is a year of numbers a
 * person screenshots and posts. Everything in it fails SILENTLY when wrong: a
 * duplicate Strava copy counted into the total, a covered day drawn as a mile,
 * a hype from December 31 landing in the wrong year, a blocked person named as
 * "your biggest fan", a solo lobby counted as a buddy walk. So every figure is
 * pinned against one seeded year, on the seeded users' own rows only (CI
 * shares one database across scripts).
 *
 * The year is LAST calendar year (finished everywhere), plus the running year
 * for the admin preview and the "opens on January 1" gate.
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/year-in-review-check.mjs
 */
import { PostgresService } from "../dist/services/DbService.js";
import {
  buildHeatMap,
  clearYearInReviewCache,
  getYearInReview,
  getYearInReviewYears,
  personaFor,
  YearInReviewRequestError,
} from "../dist/services/yearInReviewService.js";
import { saveFlameyLook, saveFlameyName } from "../dist/services/flameyService.js";

const db = PostgresService.getInstance();

const NY = -300; // January in New York
// "Now" on the seeded users' own clock, so the year never disagrees with theirs.
const LOCAL_NOW = new Date(Date.now() + NY * 60_000);
const THIS = LOCAL_NOW.getUTCFullYear();
const Y = THIS - 1;
const day = (m, d, y = Y) => `${y}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
const A = "yir-a"; // the subject
const B = "yir-b"; // A's friend and walking buddy
const C = "yir-c"; // brought in by A
const D = "yir-d"; // nudged by A, not a friend
const E = "yir-e"; // blocked: must never be named
const ADMIN = "yir-admin"; // previews the running year
const NEW = "yir-new"; // two days of history: no review
const ALL = [A, B, C, D, E, ADMIN, NEW];
const BADGES = ["yir-legend", "yir-rare", "yir-common", "yir-old"];

let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures++;
  console.log(
    `${ok ? "ok  " : "FAIL"}  ${label} → ${JSON.stringify(actual)}${ok ? "" : ` (expected ${JSON.stringify(expected)})`}`,
  );
}

async function cleanup() {
  const q = (sql, p = [ALL]) => db.query(sql, p).catch((e) => console.warn(`cleanup: ${e.message}`));
  await q(`DELETE FROM flamey_change_log WHERE user_id = ANY($1)`);
  await q(`DELETE FROM streak_pauses WHERE user_id = ANY($1)`);
  await q(`DELETE FROM h2h_matchups WHERE user_id = ANY($1) OR rival_id = ANY($1)`);
  await q(`DELETE FROM competition_users WHERE user_id = ANY($1)`);
  await q(`DELETE FROM competitions WHERE owner = ANY($1)`);
  await q(`DELETE FROM hype_log WHERE sender_id = ANY($1) OR target_id = ANY($1)`);
  await q(`DELETE FROM friend_nudge_log WHERE sender_id = ANY($1) OR target_id = ANY($1)`);
  await q(`DELETE FROM in_app_notifications WHERE user_id = ANY($1)`);
  await q(`DELETE FROM referrals WHERE referrer_id = ANY($1) OR referee_id = ANY($1)`);
  await q(`DELETE FROM posts WHERE user_id = ANY($1)`);
  await q(`DELETE FROM buddy_session_participants WHERE user_id = ANY($1)`);
  await q(`DELETE FROM buddy_sessions WHERE host_user_id = ANY($1)`);
  await q(`DELETE FROM user_badges WHERE user_id = ANY($1)`);
  await q(`DELETE FROM badges WHERE badge_id = ANY($1)`, [BADGES]);
  await q(`DELETE FROM workout_routes WHERE workout_id IN (SELECT workout_id FROM workouts WHERE user_id = ANY($1))`);
  await q(`DELETE FROM workout_splits WHERE workout_id IN (SELECT workout_id FROM workouts WHERE user_id = ANY($1))`);
  await q(`DELETE FROM streak_coverage WHERE user_id = ANY($1)`);
  await q(`DELETE FROM user_blocks WHERE blocker_id = ANY($1) OR blocked_id = ANY($1)`);
  await q(`DELETE FROM friendships WHERE user_id = ANY($1) OR friend_id = ANY($1)`);
  await q(`DELETE FROM workouts WHERE user_id = ANY($1)`);
  await q(`DELETE FROM notification_settings WHERE user_id = ANY($1)`);
  await q(`DELETE FROM users WHERE user_id = ANY($1)`);
}

async function user(id, { role = "user", first = null } = {}) {
  await db.query(
    `INSERT INTO users (user_id, username, first_name, apple_sub, email, created_at, goal_miles, role)
     VALUES ($1, $2, $3, $4, $5, NOW() - INTERVAL '120 days', 1.0, $6)`,
    [id, id, first ?? id, id, `${id}@example.com`, role],
  );
  await db.query(
    `INSERT INTO notification_settings (user_id, timezone_offset_minutes) VALUES ($1, $2)`,
    [id, NY],
  );
}

let w = 0;
// Ends at `endHourUtc` on its local day; 15 minutes long.
async function workout(userId, date, distance, { type = "walking", endHourUtc = 18, excluded = false, ghost = null } = {}) {
  const id = `yir-w-${++w}`;
  await db.query(
    `INSERT INTO workouts (workout_id, user_id, distance, local_date, date, timezone_offset,
                           workout_type, device_end_date, calories, total_duration, created_at, source,
                           exclusion_reason, ghost_margin_seconds)
     VALUES ($1, $2, $3, $4::date, $4::date, $5, $6,
             ($4 || 'T00:00:00Z')::timestamptz + ($7 || ' hours')::interval,
             100, 900, NOW(), 'ci', $8, $9)`,
    [id, userId, distance, date, NY, type, String(endHourUtc), excluded ? "duplicate_source" : null, ghost],
  );
  return id;
}

const split = (workoutId, n, pace, distance = 1.0) =>
  db.query(
    `INSERT INTO workout_splits (workout_id, split_number, split_duration, split_distance, split_pace)
     VALUES ($1, $2, $3, $4, $3)`,
    [workoutId, n, pace, distance],
  );

const hype = (from, to, at, postId = null) =>
  db.query(
    `INSERT INTO hype_log (sender_id, target_id, created_at, context_type, context_id)
     VALUES ($1, $2, $3::timestamptz, $4, $5)`,
    [from, to, at, postId ? "post" : null, postId],
  );

// A nudge as it survives: the recipient's inbox row, sender in `data`. (The
// rate-limit logs are pruned after 7 days, so a year can't be read from them.)
const nudge = (from, to, at, type = "friend_nudge") =>
  db.query(
    `INSERT INTO in_app_notifications (user_id, title, body, type, data, created_at)
     VALUES ($2, 'nudge', 'nudge', $4, jsonb_build_object('user_id', $1::text), $3::timestamptz)`,
    [from, to, at, type],
  );

async function buddySession(date, others, { activity = "walking" } = {}) {
  const rows = await db.query(
    `INSERT INTO buddy_sessions (join_code, host_user_id, mode, activity_type, status, origin, local_date)
     VALUES ($1, $2, 'together', $3, 'completed', 'invite', $4::date) RETURNING id`,
    [`Y${Math.random().toString(36).slice(2, 9).toUpperCase()}`, A, activity, date],
  );
  const id = rows[0].id;
  for (const [uid, status] of [[A, "finished"], ...others]) {
    await db.query(
      `INSERT INTO buddy_session_participants (session_id, user_id, status, final_distance_miles)
       VALUES ($1, $2, $3, 1.5)`,
      [id, uid, status],
    );
  }
}

const duel = (date, rival, resolved = true) =>
  db.query(
    `INSERT INTO h2h_matchups (local_date, user_id, rival_id, mutual, resolved_at)
     VALUES ($1::date, $2, $3, TRUE, CASE WHEN $4 THEN NOW() ELSE NULL END)`,
    [date, A, rival, resolved],
  );

async function competition(end, { winner = null, placement = null, status = "accepted", ended = true } = {}) {
  const rows = await db.query(
    `INSERT INTO competitions (competition_name, start_date, end_date, workouts, type, options, ended, winner, owner)
     VALUES ('yir', $1::date - 7, $1::date, '[]'::jsonb, 'streaks', '{}'::jsonb, $2, $3, $4) RETURNING id`,
    [end, ended, winner, A],
  );
  await db.query(
    `INSERT INTO competition_users (competition_id, user_id, invite_status, placement) VALUES ($1, $2, $3, $4)`,
    [rows[0].id, A, status, placement],
  );
}

// A straight line of `n` points ~110 m apart heading east from (lat, lng).
const line = (lat, lng, n) => Array.from({ length: n }, (_, i) => [lat, +(lng + i * 0.001).toFixed(5)]);

async function seed() {
  for (const id of [A, B, C, D, E, NEW]) await user(id, { first: id === B ? "Bea" : null });
  await user(ADMIN, { role: "admin" });
  await db.query(`UPDATE users SET flamey_name = 'Sparky' WHERE user_id = $1`, [A]);

  // December 31 of the year before: not this year's mile, but the streak it
  // starts runs into January.
  await workout(A, day(12, 31, Y - 1), 1.0);
  // Three June days the year before: with December 31, enough to be a year.
  for (let d = 1; d <= 3; d++) await workout(A, day(6, d, Y - 1), 2.0);
  // January 1–10: ten walking miles (the streak). 11th missed. 12th covered.
  for (let d = 1; d <= 10; d++) await workout(A, day(1, d), 1.0);
  await db.query(
    `INSERT INTO streak_coverage (user_id, local_date, kind) VALUES ($1, $2::date, 'streak_save')`,
    [A, day(1, 12)],
  );
  // February 1–3: runs with splits, and an excluded Strava twin that is faster.
  const routed = [];
  for (let d = 1; d <= 3; d++) {
    const id = await workout(A, day(2, d), 2.0, { type: "running" });
    await split(id, 1, 520);
    await split(id, 2, 500 + d);
    routed.push(id);
  }
  const twin = await workout(A, day(2, 2), 2.0, { type: "running", excluded: true });
  await split(twin, 1, 300);
  // March 1: the year's best mile, a ghost win, and a vehicle-fast partial.
  const march = await workout(A, day(3, 1), 3.1, { type: "running", ghost: 12 });
  await split(march, 1, 450);
  await split(march, 2, 200, 0.3);
  // 0.5 mi on March 2: a workout, not an active day.
  await workout(A, day(3, 2), 0.5);

  // Routes: the three February runs share a street; 15 cells in all.
  for (const id of routed) {
    const route = line(40.0, -75.0, 45); // every third point → 15 cells
    await db.query(
      `INSERT INTO workout_routes (workout_id, route, point_count) VALUES ($1, $2::jsonb, $3)`,
      [id, JSON.stringify(route), route.length],
    );
  }

  await db.query(`INSERT INTO friendships (user_id, friend_id, status, created_at) VALUES ($1, $2, 'accepted', $3::timestamptz), ($2, $1, 'accepted', $3::timestamptz)`, [A, B, `${day(2, 1)}T12:00:00Z`]);
  await db.query(`INSERT INTO user_blocks (blocker_id, blocked_id) VALUES ($1, $2)`, [A, E]);

  // Hypes: 3 to Bea, 5 to the blocked E, one to self, and one at 03:00 UTC on
  // January 1 — still December 31 in New York, so last year's.
  for (let i = 0; i < 3; i++) await hype(A, B, `${day(4, 1 + i)}T15:00:00Z`);
  for (let i = 0; i < 5; i++) await hype(A, E, `${day(5, 1 + i)}T15:00:00Z`);
  await hype(A, A, `${day(4, 9)}T15:00:00Z`);
  await hype(A, B, `${day(1, 1)}T03:00:00Z`);
  await hype(B, A, `${day(6, 1)}T15:00:00Z`);
  await hype(E, A, `${day(6, 2)}T15:00:00Z`);
  await hype(E, A, `${day(6, 3)}T15:00:00Z`);

  // Nudges: Bea walked two hours after hers; D's is not a friend's.
  await workout(B, day(7, 4), 1.0, { endHourUtc: 20 });
  await nudge(A, B, `${day(7, 4)}T18:00:00Z`);
  await nudge(A, B, `${day(7, 9)}T18:00:00Z`);
  await workout(D, day(7, 4), 1.0, { endHourUtc: 20 });
  await nudge(A, D, `${day(7, 4)}T18:00:00Z`);
  await nudge(B, A, `${day(7, 5)}T18:00:00Z`);
  // Months old (long gone from the 7-day logs), a competition nudge, and a
  // different kind of "nudge" that is not one.
  await nudge(A, B, `${day(1, 20)}T18:00:00Z`);
  await nudge(A, B, `${day(9, 2)}T18:00:00Z`, "competition_nudge");
  await nudge(B, A, `${day(9, 3)}T18:00:00Z`, "competition_nudge");
  await nudge(A, B, `${day(9, 4)}T18:00:00Z`, "weekly_challenge_nudge");

  // Injury mode: ten days in April (resumed on the 11th), and one that ended
  // the year before. B never paused.
  await db.query(
    `INSERT INTO streak_pauses (user_id, started_on, resumed_on, frozen_streak) VALUES
       ($1, $2::date, $3::date, 10), ($1, $4::date, $5::date, 99)`,
    [A, day(4, 1), day(4, 11), day(8, 1, Y - 1), day(9, 1, Y - 1)],
  );
  await workout(D, day(4, 3), 1.0);
  // Duels: a win, a loss and a 0–0 tie with Bea, a win over D (the excluded
  // twin does not score), one against the blocked E, one still open.
  await duel(day(3, 1), B);
  await duel(day(7, 4), B);
  await duel(day(1, 11), B);
  await duel(day(2, 2), D);
  await duel(day(2, 1), E);
  await duel(day(11, 1), B, false);
  // Competitions: won one, second in one, one last year, an invite never
  // answered, one still running.
  await competition(day(3, 10), { winner: A, placement: 1 });
  await competition(day(4, 10), { winner: B, placement: 2 });
  await competition(day(5, 10), { winner: B, placement: 5 });
  await competition(day(3, 10, Y - 1), { winner: A, placement: 1 });
  await competition(day(6, 10), { winner: B, status: "pending" });
  await competition(day(6, 20), { ended: false });

  await db.query(
    `INSERT INTO referrals (referee_id, referrer_id, created_at) VALUES ($1, $2, $3::timestamptz)`,
    [C, A, `${day(8, 1)}T12:00:00Z`],
  );

  // Photos: two real ones (one hyped), a deleted one, an auto card.
  const post = async (name, date, { auto = false, deleted = false } = {}) =>
    (
      await db.query(
        `INSERT INTO posts (user_id, media_url, local_date, is_auto, deleted_at)
         VALUES ($1, $2, $3::date, $4, CASE WHEN $5 THEN NOW() ELSE NULL END) RETURNING post_id`,
        [A, auto ? "" : `/uploads/posts/${name}.jpg`, date, auto, deleted],
      )
    )[0].post_id;
  await post("yir-plain", day(9, 1));
  const hyped = await post("yir-hyped", day(9, 2));
  await post("yir-gone", day(9, 3), { deleted: true });
  await post("yir-auto", day(9, 4), { auto: true });
  await hype(B, A, `${day(9, 2)}T20:00:00Z`, hyped);

  // Buddy: a walk and a run with Bea, a lobby A walked alone, one with only E.
  await buddySession(day(10, 1), [[B, "finished"]]);
  await buddySession(day(10, 2), [[B, "finished"]], { activity: "running" });
  await buddySession(day(10, 3), [[B, "left"]]);
  await buddySession(day(10, 4), [[E, "finished"]]);

  // Medals: three this year, one from before.
  await db.query(
    `INSERT INTO badges (badge_id, category, name, description, icon, rarity) VALUES
       ('yir-legend', 'streak', 'Legend', 'x', 'x', 'legendary'),
       ('yir-rare', 'miles', 'Rare', 'x', 'x', 'rare'),
       ('yir-common', 'miles', 'Common', 'x', 'x', 'common'),
       ('yir-old', 'miles', 'Old', 'x', 'x', 'legendary')`,
  );
  for (const [badge, at] of [
    ["yir-legend", `${day(3, 1)}T12:00:00Z`],
    ["yir-rare", `${day(3, 2)}T12:00:00Z`],
    ["yir-common", `${day(3, 3)}T12:00:00Z`],
    ["yir-old", `${day(6, 1, Y - 1)}T12:00:00Z`],
  ]) {
    await db.query(`INSERT INTO user_badges (user_id, badge_id, earned_at) VALUES ($1, $2, $3::timestamptz)`, [A, badge, at]);
  }
  await db.query(`INSERT INTO user_badges (user_id, badge_id, earned_at) VALUES ($1, 'yir-common', NOW())`, [B]);

  // The admin's running year: the last five days (those of them in THIS year).
  for (const d of RECENT) await workout(ADMIN, d, 1.0, { endHourUtc: 6 });
  for (let d = 1; d <= 5; d++) await workout(ADMIN, day(1, d), 1.0);
  // Two days: not a year.
  await workout(NEW, day(5, 1), 1.0);
  await workout(NEW, day(5, 2), 1.0);
}

// The five local days ending today; early in January some are last year's.
const RECENT = Array.from({ length: 5 }, (_, i) => new Date(LOCAL_NOW.getTime() - i * 86_400_000).toISOString().slice(0, 10));
const RUNNING_DAYS = RECENT.filter((d) => d.startsWith(String(THIS))).length;
const RUNNING_OK = RUNNING_DAYS >= 3;

const codeOf = async (fn) => {
  try {
    await fn();
    return "no error";
  } catch (e) {
    return e instanceof YearInReviewRequestError ? `${e.status}:${e.code}` : `other: ${e.message}`;
  }
};

try {
  await cleanup();
  await seed();
  // Ghost races: March 1 was won by 12 s against an 8:00 ghost; a February
  // run beat the BLOCKED E's ghost by 3 s; March 2 lost to Bea's by 5 s.
  const ghostRace = (date, margin, target, friend = null) =>
    db.query(
      `UPDATE workouts SET ghost_margin_seconds = $2, ghost_target_seconds = $3, ghost_friend_user_id = $4
        WHERE user_id = $5 AND local_date = $1::date AND exclusion_reason IS NULL`,
      [date, margin, target, friend, A],
    );
  await ghostRace(day(3, 1), 12, 480);
  await ghostRace(day(2, 1), 3, 520, E);
  await ghostRace(day(3, 2), -5, 600, B);
  clearYearInReviewCache();

  const r = await getYearInReview(A, String(Y));

  // ── Shape ────────────────────────────────────────────────────────────
  check("year, complete, available", [r.year, r.is_complete, r.available], [Y, true, true]);

  // ── Miles ────────────────────────────────────────────────────────────
  check("total = counted miles of this year only (no twin, no Dec 31)", r.miles.total, 19.6);
  check("ran / walked", [r.miles.ran, r.miles.walked], [9.1, 10.5]);
  check("workouts, runs, walks", [r.miles.workouts, r.miles.runs, r.miles.walks], [15, 4, 11]);
  check("biggest day, and what it was made of", r.miles.biggest_day, { date: day(3, 1), miles: 3.1, workouts: 1, duration_seconds: 900, ran: 3.1, walked: 0 });
  check("longest workout carries its calories", r.miles.longest_workout.calories, 100);
  check("longest single workout", [r.miles.longest_workout.miles, r.miles.longest_workout.date, r.miles.longest_workout.workout_type], [3.1, day(3, 1), "running"]);
  check("best month is January", r.miles.best_month, { month: 1, miles: 10 });
  check("by_month Jan/Feb/Mar", r.miles.by_month.slice(0, 4), [10, 6, 3.6, 0]);

  check("best seven days in a row (the first of equals)", r.miles.best_week, { start_date: day(1, 1), end_date: day(1, 7), miles: 7, days: 7 });
  const dow = (m, d) => new Date(Date.UTC(Y, m - 1, d)).getUTCDay();
  const wantMiles = new Array(7).fill(0);
  const wantDays = new Array(7).fill(0);
  for (const [m, d, mi] of [...Array.from({ length: 10 }, (_, i) => [1, i + 1, 1]), [2, 1, 2], [2, 2, 2], [2, 3, 2], [3, 1, 3.1], [3, 2, 0.5]]) {
    wantMiles[dow(m, d)] = Math.round((wantMiles[dow(m, d)] + mi) * 100) / 100;
    wantDays[dow(m, d)]++;
  }
  check("miles by day of the week, Sunday first", r.weekdays.miles, wantMiles);
  check("days out by day of the week", r.weekdays.days, wantDays);
  check("favourite day is the one with the most miles", r.weekdays.top, wantMiles.indexOf(Math.max(...wantMiles)));

  // ── Compete, rank, last year ─────────────────────────────────────────
  check("competitions finished this year as a member: entered, won, podiums",
    [r.compete.competitions, r.compete.competition_wins, r.compete.podiums], [3, 1, 2]);
  check("duels: re-scored from miles, blocked and open ones left out", r.compete.duels, { won: 2, lost: 1, tied: 1 });
  check("rival is whoever was duelled most", [r.compete.rival.user_id, r.compete.rival.won, r.compete.rival.lost, r.compete.rival.tied], [B, 1, 1, 1]);
  check("rank among friends by miles (self included)", [r.friends_rank.rank, r.friends_rank.of], [1, 2]);
  const listed = (x) => x.friends_rank.friends.map((f) => [f.user_id, f.rank, f.is_me]);
  check("friends in order of miles, own row marked", listed(r), [[A, 1, true], [B, 2, false]]);
  check("a friend on the list is a person, a place and their miles", Object.keys(r.friends_rank.friends[1]).sort(), ["first_name", "is_me", "miles", "profile_image_url", "rank", "user_id", "username"]);
  check("own row carries the year's total; a listed friend's is theirs and lower", [r.friends_rank.friends[0].miles === r.miles.total, r.friends_rank.friends[1].miles > 0 && r.friends_rank.friends[1].miles < r.miles.total], [true, true]);
  // A friend with no miles this year, and a friend who went private: both are
  // counted in `of` as before, neither is on the list.
  await db.query(`INSERT INTO friendships (user_id, friend_id, status, created_at) VALUES ($1, $2, 'accepted', $3::timestamptz), ($2, $1, 'accepted', $3::timestamptz)`, [A, C, `${day(1, 1, Y - 1)}T12:00:00Z`]);
  await db.query(`UPDATE notification_settings SET workout_visibility = 'private' WHERE user_id = $1`, [B]);
  clearYearInReviewCache();
  const hidden = await getYearInReview(A, String(Y));
  check("a private friend and a friend with no miles are left off the list", [listed(hidden), hidden.friends_rank.rank, hidden.friends_rank.of], [[[A, 1, true]], 1, 3]);
  await db.query(`UPDATE notification_settings SET workout_visibility = 'friends' WHERE user_id = $1`, [B]);
  await db.query(`DELETE FROM friendships WHERE (user_id = $1 AND friend_id = $2) OR (user_id = $2 AND friend_id = $1)`, [A, C]);
  clearYearInReviewCache();
  check("last year, when it was a year", r.previous, { year: Y - 1, miles: 7, miles_to_date: 7, active_days: 4, workouts: 4 });
  check("no friends, no rank; no last year, no comparison", [(await getYearInReview(ADMIN, String(Y))).friends_rank, (await getYearInReview(ADMIN, String(Y))).previous], [null, null]);

  check("injury mode: this year's pause only, its days, the streak that waited, the day back",
    r.comeback, { pauses: 1, days: 10, frozen_streak: 10, first_day: day(4, 1), back_on: day(4, 11), still_paused: false, miles: 0, days_moved: 0 });
  check("never paused: no comeback block at all", (await getYearInReview(ADMIN, String(Y))).comeback, null);

  // ── Streak + calendar ────────────────────────────────────────────────
  check("longest streak is the in-year part of a run that began in December",
    [r.streak.days, r.streak.start_date, r.streak.end_date, r.streak.began_before_year, r.streak.full_length],
    [10, day(1, 1), day(1, 10), true, 11]);
  check("active days: 0.5 mi is not one", r.calendar.active_days, 14);
  check("calendar length", r.calendar.days.length, r.calendar.days_in_year);
  check("Jan 1 done, Jan 11 missed, Jan 12 covered", [r.calendar.days[0], r.calendar.days[10], r.calendar.days[11]], ["1", "0", "2"]);
  check("no day left as 'not yet' in a finished year", r.calendar.days.includes("."), false);
  const march1 = Math.round((Date.UTC(Y, 2, 1) - Date.UTC(Y, 0, 1)) / 86400000);
  check("kinds: one per day, and only r/w/b/.", [r.calendar.kinds.length, /^[rwb.]+$/.test(r.calendar.kinds)], [r.calendar.days_in_year, true]);
  check("kinds: Jan 1 walked, Jan 11 nothing, Mar 1 ran", [r.calendar.kinds[0], r.calendar.kinds[10], r.calendar.kinds[march1]], ["w", ".", "r"]);
  check("covered days, streaks saved, tokens", [r.calendar.covered_days, r.calendar.streaks_saved, r.calendar.tokens_used], [1, 1, 1]);

  // ── Fastest mile ─────────────────────────────────────────────────────
  check("fastest mile: the excluded twin and the 0.3 mi partial never win",
    [r.fastest_mile.pace_seconds, r.fastest_mile.date, r.fastest_mile.workout_type], [450, day(3, 1), "running"]);
  check("best per month", r.fastest_mile.by_month.slice(0, 4), [null, 501, 450, null]);
  check("first month with a mile", r.fastest_mile.first_month, { month: 2, pace_seconds: 501 });

  // ── Clock ────────────────────────────────────────────────────────────
  // Ends 18:00 UTC = 13:00 in New York, started 12:45.
  check("start hour is LOCAL and the start, not the end", [r.clock.peak_hour, r.clock.hours[12], r.clock.workouts], [12, 15, 15]);
  check("persona", r.clock.persona, "lunch_breaker");
  const hoursAt = (h, n = 10) => Array.from({ length: 24 }, (_, i) => (i === h ? n : 0));
  check("personaFor: 6 AM", personaFor(hoursAt(6), 0.2), "early_bird");
  check("personaFor: 5 PM", personaFor(hoursAt(17), 0.2), "golden_hour");
  check("personaFor: 11 PM and 2 AM are both the night", [personaFor(hoursAt(23), 0), personaFor(hoursAt(2), 0)], ["night_owl", "night_owl"]);
  check("personaFor: weekends win", personaFor(hoursAt(6), 0.6), "weekend_warrior");
  check("personaFor: an even spread is a wildcard", personaFor(new Array(24).fill(1), 0.28), "wildcard");

  // ── Medals ───────────────────────────────────────────────────────────
  check("medals earned this year only", [r.medals.earned, r.medals.by_rarity], [3, { common: 1, rare: 1, legendary: 1 }]);
  check("rarest first", r.medals.rarest.map((m) => m.badge_id), ["yir-legend", "yir-rare", "yir-common"]);
  check("owner share is a fraction", r.medals.rarest.every((m) => m.owner_share > 0 && m.owner_share <= 1), true);

  // ── Crew ─────────────────────────────────────────────────────────────
  check("hypes sent: no self-hype, none from before local January 1", r.crew.hypes_sent, 8);
  check("hypes received", r.crew.hypes_received, 4);
  check("most hyped is Bea, never the blocked account", [r.crew.top_hyped.user_id, r.crew.top_hyped.count, r.crew.top_hyped.first_name], [B, 3, "Bea"]);
  check("biggest fan is Bea, never the blocked account", [r.crew.top_fan.user_id, r.crew.top_fan.count], [B, 2]);
  check("the people hyped, most first, never the blocked account", r.crew.hyped.map((p) => [p.user_id, p.count]), [[B, 3]]);
  check("the people who hyped back", r.crew.fans.map((p) => [p.user_id, p.count]), [[B, 2]]);
  check("different people hyped / who hyped", [r.crew.people_hyped, r.crew.people_who_hyped], [2, 2]);
  check("the day with the most hypes sent (first of equals)", r.crew.biggest_day, { date: day(4, 1), count: 1 });
  check("friends made, brought in", [r.crew.friends_made, r.crew.brought_in, r.crew.brought_in_all_time], [1, 1, 1]);
  check("a person is four fields, no email", Object.keys(r.crew.top_hyped).sort(), ["count", "first_name", "profile_image_url", "user_id", "username"]);

  // ── Nudges ───────────────────────────────────────────────────────────
  check("nudges sent / received", [r.nudges.sent, r.nudges.received], [5, 2]);
  check("landed counts friends only", r.nudges.landed, 1);
  check("most nudged", [r.nudges.top_nudged.user_id, r.nudges.top_nudged.count], [B, 4]);
  check("nudged most: friends only (D is not one)", r.nudges.top_nudged_list.map((n) => [n.user_id, n.count]), [[B, 4]]);
  check("nudged the user most", r.nudges.top_nudgers.map((n) => [n.user_id, n.count]), [[B, 2]]);

  // ── Flamey ───────────────────────────────────────────────────────────
  check("Flamey's name", r.flamey.name, "Sparky");
  check("no changes logged for a year before the log existed", [r.flamey.outfit_changes, r.flamey.name_changes], [0, 0]);

  // ── Photos ───────────────────────────────────────────────────────────
  check("photos: deleted and auto cards are not photos", r.photos.count, 2);
  check("most hyped first", r.photos.top.map((p) => [p.media_url, p.hypes]), [["/uploads/posts/yir-hyped.jpg", 1], ["/uploads/posts/yir-plain.jpg", 0]]);

  // ── Buddy ────────────────────────────────────────────────────────────
  check("buddy: a solo lobby and a blocked-only walk don't count", [r.buddy.total, r.buddy.walks, r.buddy.runs, r.buddy.miles_together], [2, 1, 1, 3]);
  check("top buddy", r.buddy.top.map((b) => [b.user_id, b.count]), [[B, 2]]);

  // ── Map ──────────────────────────────────────────────────────────────
  check("map: routes, places, cells", [r.map.routes, r.map.places, r.map.cells.length], [3, 1, 15]);
  check("a street run three times is full heat", r.map.cells[0][2], 1);
  check("map: every cell says how much of it was runs", [r.map.run_share.length, r.map.run_share[0], r.map.run_routes, r.map.walk_routes], [15, 1, 3, 0]);
  check(
    "map: the focus window has room and holds the hottest cell",
    r.map.focus.max_lat - r.map.focus.min_lat >= 0.016 &&
      r.map.focus.max_lng - r.map.focus.min_lng >= 0.016 &&
      r.map.cells[0][0] >= r.map.focus.min_lat && r.map.cells[0][0] <= r.map.focus.max_lat &&
      r.map.cells[0][1] >= r.map.focus.min_lng && r.map.cells[0][1] <= r.map.focus.max_lng,
    true,
  );
  check("buildHeatMap: too little to draw", buildHeatMap([{ lat: 40, lng: -75, visits: 1 }], 1), null);
  const far = buildHeatMap(
    [...line(40, -75, 20).map(([lat, lng]) => ({ lat, lng, visits: 5 })), ...line(34, -118, 20).map(([lat, lng]) => ({ lat, lng, visits: 1 }))],
    10,
  );
  check("buildHeatMap: a trip is a second place, not on the home map", [far.places, far.cells.length, far.bounds.max_lat], [2, 20, 40]);

  // ── Wins ─────────────────────────────────────────────────────────────
  check("ghost wins", r.wins.ghost_wins, 2);
  check("ghost: wins, best margin and its day", [r.ghost.wins, r.ghost.best_margin_seconds, r.ghost.best_date, r.ghost.friend_wins], [2, 12, day(3, 1), 1]);
  check("ghost races, newest first: a loss to a friend's ghost, a solo win, a win over a ghost whose owner is blocked (unnamed)",
    r.ghost.races.map((g) => [g.date, g.seconds, g.ghost_seconds, g.margin_seconds, g.won, g.friend_ghost, g.friend?.user_id ?? null]),
    [[day(3, 2), 605, 600, -5, false, true, B], [day(3, 1), 468, 480, 12, true, false, null], [day(2, 1), 517, 520, 3, true, true, null]]);
  check("a race carries its workout", [r.ghost.races[1].workout_type, r.ghost.races[1].workout_miles], ["running", 3.1]);

  // ── Gates ────────────────────────────────────────────────────────────
  check("two days is not a year", [(await getYearInReview(NEW, String(Y))).available, (await getYearInReview(NEW, String(Y))).miles], [false, null]);
  check("the running year is closed to its owner", await codeOf(() => getYearInReview(A, String(THIS))), "403:year_not_ready");
  check("a future year", await codeOf(() => getYearInReview(A, String(THIS + 1))), "400:invalid_year");
  check("not a year", await codeOf(() => getYearInReview(A, "20x6")), "400:invalid_year");
  check("unknown user", await getYearInReview("yir-nobody", String(Y)), null);
  check("default year is last year", (await getYearInReview(A)).year, Y);

  const years = await getYearInReviewYears(A);
  check("years: last year listed, the running one is not", years.years.map((y) => [y.year, y.is_complete]), [[Y, true], [Y - 1, true]]);
  check("years: featured only in January", years.featured_year, LOCAL_NOW.getUTCMonth() === 0 ? Y : null);
  check("years: nothing to list for two days", (await getYearInReviewYears(NEW)).years, []);
  const adminYears = await getYearInReviewYears(ADMIN);
  check("years: an admin also sees the running year", adminYears.years.map((y) => y.year), RUNNING_OK ? [THIS, Y] : [Y]);
  check(
    "years: outside January an admin's Dashboard features the running year",
    adminYears.featured_year,
    LOCAL_NOW.getUTCMonth() === 0 ? Y : RUNNING_OK ? THIS : null,
  );

  // ── Admin preview + the change log ───────────────────────────────────
  await saveFlameyLook(ADMIN, { head: null });
  await saveFlameyLook(ADMIN, { head: null }); // same look: not a change
  await saveFlameyLook(ADMIN, null);
  await saveFlameyName(ADMIN, "Blaze");
  await saveFlameyName(ADMIN, "Blaze");
  clearYearInReviewCache();
  const p = await getYearInReview(ADMIN, String(THIS));
  check("admin previews the running year", [p.year, p.is_complete, p.available], [THIS, false, RUNNING_OK]);
  if (RUNNING_OK) {
    check("the running year counts only its own days", p.calendar.active_days, RUNNING_DAYS);
    check("days after today are 'not yet'", p.calendar.days.slice(p.calendar.days_elapsed).replace(/\./g, ""), "");
    check("only REAL outfit and name changes are logged", [p.flamey.outfit_changes, p.flamey.name_changes], [2, 1]);
  }
  check("saving for an unknown user is still false", [await saveFlameyLook("yir-nobody", null), await saveFlameyName("yir-nobody", "x")], [false, false]);

  process.env.YEAR_IN_REVIEW_DISABLED = "true";
  check("kill switch", [await codeOf(() => getYearInReview(A, String(Y))), (await getYearInReviewYears(A)).years], ["404:year_in_review_off", []]);
  delete process.env.YEAR_IN_REVIEW_DISABLED;
} finally {
  await cleanup();
  await db.close();
}

if (failures) {
  console.error(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log("\nyear-in-review check passed");
process.exit(0);
