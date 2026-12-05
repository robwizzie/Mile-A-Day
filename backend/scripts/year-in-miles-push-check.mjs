/**
 * Year in Miles push check.
 *
 * The January 1 "Your Year in Miles is here" push (yearInMilesPushService).
 * It fires once a year, so a mistake is found by nobody for twelve months: an
 * hour predicate off by one, a missing claim that rings a phone every hour
 * for a week, a missing device gate that hands a shipped build a banner that
 * opens nothing. So the hour arithmetic is pinned against seeded timezone
 * offsets at ONE fixed instant.
 *
 * The instant is the most recent January 1 that is over everywhere, at
 * 15:30 UTC: 10:30 in New York (UTC-5), 07:30 in Los Angeles (UTC-8). Every
 * assertion is on seeded users' own rows (CI shares one database).
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/year-in-miles-push-check.mjs
 */
import { PostgresService } from "../dist/services/DbService.js";
import {
  inYearInMilesWindow,
  sendYearInMilesPushes,
  yearInMilesCandidates,
  yearInMilesCopy,
} from "../dist/services/yearInMilesPushService.js";
import { clearYearInReviewCache, getYearInReview } from "../dist/services/yearInReviewService.js";
import { CLIENT_FEATURES } from "../dist/services/clientFeatures.js";
import { isCapExempt, selectPushTokens } from "../dist/services/pushNotificationService.js";

const db = PostgresService.getInstance();

const HOUR = 3600_000;
const DAY = 86_400_000;

// The newest January 1 whose launch window (plus a day) is behind us.
const now = new Date();
let jan = now.getUTCFullYear();
if (now.getTime() < Date.parse(`${jan}-01-12T00:00:00Z`)) jan -= 1;
const AT = new Date(`${jan}-01-01T15:30:00Z`);
const Y = jan - 1; // the year the push announces

const NY = -300;
const LA = -480;
const FEATURE = CLIENT_FEATURES.yearInMilesV1;

const A = "ymp-a"; // NY, the subject
const A10 = "ymp-a10"; // NY, daily reminder at 10 → push moves to 11:00
const B = "ymp-b"; // LA
const OLD = "ymp-old"; // NY, a shipped build: device WITHOUT year_in_miles_v1
const MIX = "ymp-mix"; // NY, one new phone + one old iPad
const OFF = "ymp-off"; // NY, recap switch off
const IDLE = "ymp-idle"; // NY, two active days: not a year worth a story
const QUIET = "ymp-quiet"; // NY, quiet hours over 10 AM
const LATE = "ymp-late"; // NY, no capable device until after the window
const ALL = [A, A10, B, OLD, MIX, OFF, IDLE, QUIET, LATE];

let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures++;
  console.log(
    `${ok ? "ok  " : "FAIL"}  ${label} → ${JSON.stringify(actual)}${ok ? "" : ` (expected ${JSON.stringify(expected)})`}`,
  );
}

async function cleanup() {
  const q = (sql) => db.query(sql, [ALL]).catch((e) => console.warn(`cleanup: ${e.message}`));
  await q(`DELETE FROM in_app_notifications WHERE user_id = ANY($1)`);
  await q(`DELETE FROM notification_log WHERE user_id = ANY($1)`);
  await q(`DELETE FROM pending_notifications WHERE user_id = ANY($1)`);
  await q(`DELETE FROM year_in_miles_push_log WHERE user_id = ANY($1)`);
  await q(`DELETE FROM device_tokens WHERE user_id = ANY($1)`);
  await q(`DELETE FROM workouts WHERE user_id = ANY($1)`);
  await q(`DELETE FROM notification_settings WHERE user_id = ANY($1)`);
  await q(`DELETE FROM users WHERE user_id = ANY($1)`);
}

let w = 0;
async function walk(userId, day, offset) {
  await db.query(
    `INSERT INTO workouts (workout_id, user_id, distance, local_date, date, timezone_offset,
                           workout_type, device_end_date, calories, total_duration, created_at, source,
                           source_bundle_id)
     VALUES ($1, $2, 1.2, $3::date, $3::date, $4, 'walking', $3::date + INTERVAL '18 hours', 100, 900, NOW(), 'ci',
             'com.apple.health')`,
    [`ymp-w-${++w}`, userId, day, offset],
  );
}

async function device(id, token, features) {
  await db.query(
    `INSERT INTO device_tokens (user_id, device_token, environment, client_features)
     VALUES ($1, $2, 'sandbox', $3::text[])`,
    [id, token, features],
  );
}

async function user(id, { tz = NY, recap = true, reminderHour = 18, features = [FEATURE], days = 5, quiet = null }) {
  await db.query(
    `INSERT INTO users (user_id, username, first_name, apple_sub, email, created_at, goal_miles)
     VALUES ($1, $2, $3, $4, $5, make_date($6::int, 1, 1), 1.0)`,
    [id, id, id, id, `${id}@example.com`, Y - 1],
  );
  await db.query(
    `INSERT INTO notification_settings (user_id, timezone_offset_minutes, weekly_recap_enabled,
                                        daily_reminder_hour, quiet_hours_start, quiet_hours_end)
     VALUES ($1, $2, $3, $4, $5, $6)`,
    [id, tz, recap, reminderHour, quiet?.[0] ?? null, quiet?.[1] ?? null],
  );
  if (features) await device(id, `ymp-token-${id}`, features);
  for (let i = 0; i < days; i++) await walk(id, `${Y}-03-${String(10 + i).padStart(2, "0")}`, tz);
}

const inbox = (id) =>
  db.query(`SELECT title, body, data FROM in_app_notifications WHERE user_id = $1 AND type = 'year_in_miles'`, [id]);
const claims = async (id) =>
  (await db.query(`SELECT 1 FROM year_in_miles_push_log WHERE user_id = $1 AND year = $2`, [id, Y])).length;
const due = async (at) => {
  const ids = new Set((await yearInMilesCandidates(at)).map((c) => c.user_id));
  return ALL.filter((id) => ids.has(id));
};

try {
  await cleanup();
  clearYearInReviewCache();
  await user(A, {});
  await user(A10, { reminderHour: 10 });
  await user(B, { tz: LA });
  await user(OLD, { features: ["weekly_recap_v1"] });
  await user(MIX, {});
  await device(MIX, "ymp-token-mix-old", []);
  await user(OFF, { recap: false });
  await user(IDLE, { days: 2 });
  await user(QUIET, { quiet: [9, 12] });
  await user(LATE, { features: null });

  // ── Who is due, by the local clock ───────────────────────────────────
  check("NY 10:30 on Jan 1: the capable, opted-in, active NY users", await due(AT), [A, MIX, QUIET]);
  check("the year announced is the one that just ended", (await yearInMilesCandidates(AT)).find((c) => c.user_id === A)?.year, Y);
  check("an hour later: the 10 AM-reminder user's turn (11:00)", await due(new Date(AT.getTime() + HOUR)), [A10]);
  check("three hours later: Los Angeles", await due(new Date(AT.getTime() + 3 * HOUR)), [B]);
  check("Dec 31, same hour: nobody", await due(new Date(AT.getTime() - DAY)), []);
  check("Jan 7 still in the window", (await due(new Date(AT.getTime() + 6 * DAY))).includes(A), true);
  check("Jan 8 is past it", await due(new Date(AT.getTime() + 7 * DAY)), []);

  // ── The copy ─────────────────────────────────────────────────────────
  const review = await getYearInReview(A, String(Y));
  const copy = yearInMilesCopy(review);
  check("title names the year", copy.title, `Your ${Y} Year in Miles is here 🔥`);
  check("body leads with the year's miles and streak", copy.body, "6 miles, a 5-day streak and more. Tap to watch your year.");
  check("no numbers, no claims", yearInMilesCopy({ year: Y, miles: null, streak: null }).body, "Tap to watch your year.");
  check("thousands are grouped", yearInMilesCopy({ year: Y, miles: { total: 1234.4 }, streak: { days: 1 } }).body, "1,234 miles and more. Tap to watch your year.");

  // ── The send ─────────────────────────────────────────────────────────
  check("sent at NY 10:30", await sendYearInMilesPushes(AT), 2);
  const rowA = await inbox(A);
  check("A: one inbox row", rowA.length, 1);
  check("A: it opens the year", [rowA[0]?.title, rowA[0]?.data?.year], [copy.title, String(Y)]);
  check("MIX: one row for two devices", (await inbox(MIX)).length, 1);
  check(
    "MIX: only the capable device is rung",
    (await selectPushTokens(MIX, { feature: FEATURE, supported: true })).map((t) => t.device_token),
    ["ymp-token-ymp-mix"],
  );
  check("claimed once each", [await claims(A), await claims(MIX)], [1, 1]);
  check("quiet hours: skipped, and NOT claimed", [(await inbox(QUIET)).length, await claims(QUIET)], [0, 0]);
  for (const id of [A10, B, OLD, OFF, IDLE, LATE]) {
    check(`${id} got nothing at NY 10:30`, (await inbox(id)).length, 0);
  }

  check("same hour again: nothing more", await sendYearInMilesPushes(AT), 0);
  check("next day, same hour: still once for A", [await sendYearInMilesPushes(new Date(AT.getTime() + DAY)), (await inbox(A)).length], [0, 1]);

  await db.query(`UPDATE notification_settings SET quiet_hours_start = NULL, quiet_hours_end = NULL WHERE user_id = $1`, [QUIET]);
  check("quiet user is caught on Jan 3", [await sendYearInMilesPushes(new Date(AT.getTime() + 2 * DAY)), (await inbox(QUIET)).length], [1, 1]);

  process.env.YEAR_IN_REVIEW_DISABLED = "true";
  check("kill switch: LA's turn sends nothing", await sendYearInMilesPushes(new Date(AT.getTime() + 3 * HOUR)), 0);
  delete process.env.YEAR_IN_REVIEW_DISABLED;
  check("switch off again: LA gets it", [await sendYearInMilesPushes(new Date(AT.getTime() + 3 * HOUR)), (await inbox(B)).length], [1, 1]);

  await device(LATE, "ymp-token-late", [FEATURE]);
  check("a device registered after the window gets nothing", await sendYearInMilesPushes(new Date(AT.getTime() + 7 * DAY)), 0);
  check("…and nothing at all in July", await sendYearInMilesPushes(new Date(`${jan}-07-01T14:30:00Z`)), 0);

  // ── Config ───────────────────────────────────────────────────────────
  check("year_in_miles is cap-exempt (once a year, about your own account)", isCapExempt("year_in_miles"), true);
  check(
    "the cron's cheap gate covers every zone's Jan 1–7 and nothing else",
    [`${jan - 1}-12-31T11:00:00Z`, `${jan}-01-01T15:30:00Z`, `${jan}-01-08T09:00:00Z`, `${jan}-01-09T00:00:00Z`, `${jan - 1}-12-30T23:00:00Z`, `${jan}-06-01T00:00:00Z`].map((t) => inYearInMilesWindow(new Date(t))),
    [true, true, true, false, false, false],
  );
} finally {
  await cleanup();
  await db.close();
}

if (failures) {
  console.error(`\n${failures} check(s) failed`);
  process.exit(1);
}
console.log("\nyear-in-miles-push check passed");
process.exit(0);
