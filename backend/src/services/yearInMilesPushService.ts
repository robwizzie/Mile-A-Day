import { PostgresService } from "./DbService.js";
import { countedWorkoutSql } from "./mileTime.js";
import { userOffsetMinutesOrNullSql } from "./dailyResetTime.js";
import { CLIENT_FEATURES } from "./clientFeatures.js";
import { getNotificationPreferences } from "./notificationSettingsService.js";
import { hourInWindow, localHourFor, sendPush } from "./pushNotificationService.js";
import {
  getYearInReview,
  yearInReviewDisabled,
  YEAR_IN_REVIEW_MIN_ACTIVE_DAYS,
  type YearInReview,
} from "./yearInReviewService.js";

const db = PostgresService.getInstance();

/**
 * The January 1 push: "Your Year in Miles is here".
 *
 * One per user per year, on the morning of January 1 in the user's OWN zone.
 * It announces the year that just ended and opens it (`data.year`).
 */

/** The local hour it goes out. Mid-morning: awake, and New Year's Day is slow. */
export const YEAR_IN_MILES_LOCAL_HOUR = 10;
/** …moved here when the daily reminder already owns 10:00 (one push an hour). */
export const YEAR_IN_MILES_ALT_HOUR = 11;
/**
 * Days of January the push may still go out on. Someone in quiet hours at
 * 10 AM on the 1st, or whose phone registered a day late, gets it at the same
 * hour on a later day rather than never; past this it would be old news.
 */
export const YEAR_IN_MILES_LAST_DAY = 7;

export interface YearInMilesCandidate {
  user_id: string;
  year: number;
}

/**
 * True when `at` could be inside ANY timezone's January 1–7 (UTC-12…UTC+14).
 * Lets the hourly cron return without a query for the other 51 weeks.
 */
export function inYearInMilesWindow(at: Date = new Date()): boolean {
  const m = at.getUTCMonth();
  const d = at.getUTCDate();
  return (m === 11 && d === 31) || (m === 0 && d <= YEAR_IN_MILES_LAST_DAY + 1);
}

/**
 * Who is due the push at `at`.
 *
 * Local date January 1–7 at 10:00 (11:00 when the daily reminder is set to
 * 10), for users:
 *  - with the recap switch on (`weekly_recap_enabled`, NULL = on): the one
 *    "recaps of your own activity" setting, so there is a way to turn it off;
 *  - holding a device that declares `year_in_miles_v1` (the only devices it
 *    is sent to: an older build has nothing to open);
 *  - with enough of a year to tell (`YEAR_IN_REVIEW_MIN_ACTIVE_DAYS` days
 *    with a COUNTED workout in the year that just ended);
 *  - not already claimed for that year in `year_in_miles_push_log`.
 *
 * `at` is injectable so the check can pin the hour arithmetic against seeded
 * offsets (pattern: `weeklyRecapCandidates`).
 */
export async function yearInMilesCandidates(
  at: Date = new Date(),
): Promise<YearInMilesCandidate[]> {
  return db.query<YearInMilesCandidate>(
    `WITH base AS (
			SELECT
				u.user_id,
				${userOffsetMinutesOrNullSql("u.user_id")} AS tz_offset,
				COALESCE(ns.daily_reminder_enabled, TRUE) AS reminder_on,
				COALESCE(ns.daily_reminder_hour, 18) AS reminder_hour
			FROM users u
			LEFT JOIN notification_settings ns ON ns.user_id = u.user_id
			WHERE COALESCE(ns.weekly_recap_enabled, TRUE) = TRUE
				AND EXISTS (
					SELECT 1 FROM device_tokens dt
					WHERE dt.user_id = u.user_id
						AND $4::text = ANY(COALESCE(dt.client_features, '{}'::text[]))
				)
		),
		local AS (
			SELECT b.*,
				(($1::timestamptz AT TIME ZONE 'UTC') + (b.tz_offset || ' minutes')::interval) AS local_now
			FROM base b
			WHERE b.tz_offset IS NOT NULL
		),
		due AS (
			SELECT l.user_id, (EXTRACT(YEAR FROM l.local_now)::int - 1) AS year
			FROM local l
			WHERE EXTRACT(MONTH FROM l.local_now) = 1
				AND EXTRACT(DAY FROM l.local_now) <= $5::int
				AND EXTRACT(HOUR FROM l.local_now) =
					CASE WHEN l.reminder_on AND l.reminder_hour = $2::int THEN $3::int ELSE $2::int END
		)
		SELECT d.user_id, d.year
		FROM due d
		WHERE NOT EXISTS (
				SELECT 1 FROM year_in_miles_push_log l
				WHERE l.user_id = d.user_id AND l.year = d.year
			)
			AND (
				SELECT COUNT(DISTINCT w.local_date) FROM workouts w
				WHERE w.user_id = d.user_id
					AND w.local_date BETWEEN make_date(d.year, 1, 1) AND make_date(d.year, 12, 31)
					AND ${countedWorkoutSql("w")}
			) >= $6::int`,
    [
      at.toISOString(),
      YEAR_IN_MILES_LOCAL_HOUR,
      YEAR_IN_MILES_ALT_HOUR,
      CLIENT_FEATURES.yearInMilesV1,
      YEAR_IN_MILES_LAST_DAY,
      YEAR_IN_REVIEW_MIN_ACTIVE_DAYS,
    ],
  );
}

/** Title + body from the year's numbers. Factual; no health claims. */
export function yearInMilesCopy(
  review: Pick<YearInReview, "year" | "miles" | "streak">,
): { title: string; body: string } {
  const title = `Your ${review.year} Year in Miles is here 🔥`;
  const parts: string[] = [];
  const miles = Math.round(review.miles?.total ?? 0);
  if (miles >= 1) parts.push(`${miles.toLocaleString("en-US")} mile${miles === 1 ? "" : "s"}`);
  const days = review.streak?.days ?? 0;
  if (days >= 2) parts.push(`a ${days}-day streak`);
  const body =
    parts.length > 0
      ? `${parts.join(", ")} and more. Tap to watch your year.`
      : "Tap to watch your year.";
  return { title, body };
}

/** Quiet hours judged at `at`, so the check can pin them like the hour. */
async function inQuietHoursAt(userId: string, at: Date): Promise<boolean> {
  const prefs = await getNotificationPreferences(userId);
  if (prefs.quiet_hours_start === null || prefs.quiet_hours_end === null) return false;
  return hourInWindow(
    localHourFor(prefs.timezone_offset_minutes, at),
    prefs.quiet_hours_start,
    prefs.quiet_hours_end,
  );
}

/**
 * Sends every push due at `at`. Returns how many went out.
 *
 * Quiet hours are honoured by SKIPPING without a claim: the same hour on the
 * next day of the window tries again, so it lands in daylight instead of in a
 * morning digest. The claim (`year_in_miles_push_log`, PK user+year) is taken
 * before the send, so a crash costs one push rather than doubling one.
 */
export async function sendYearInMilesPushes(at: Date = new Date()): Promise<number> {
  if (yearInReviewDisabled() || !inYearInMilesWindow(at)) return 0;
  const candidates = await yearInMilesCandidates(at);
  if (candidates.length === 0) return 0;

  const feature = CLIENT_FEATURES.yearInMilesV1;
  let sent = 0;
  for (const c of candidates) {
    try {
      if (await inQuietHoursAt(c.user_id, at)) continue;
      const review = await getYearInReview(c.user_id, String(c.year));
      if (!review || !review.available) continue;

      const claimed = await db.query<{ user_id: string }>(
        `INSERT INTO year_in_miles_push_log (user_id, year)
				 VALUES ($1::text, $2::int)
				 ON CONFLICT DO NOTHING
				 RETURNING user_id`,
        [c.user_id, c.year],
      );
      if (claimed.length === 0) continue;

      await sendPush(
        c.user_id,
        {
          ...yearInMilesCopy(review),
          type: "year_in_miles",
          // Strings only: shipped inboxes decode `data` as [String: String].
          data: { year: String(c.year) },
        },
        { deviceFeature: { feature, supported: true } },
      );
      sent++;
    } catch (err: any) {
      console.error(
        `[YearInMiles] Push failed for user ${c.user_id}: ${err?.message ?? err}`,
      );
    }
  }
  if (sent > 0) console.log(`[YearInMiles] Sent ${sent} push(es).`);
  return sent;
}
