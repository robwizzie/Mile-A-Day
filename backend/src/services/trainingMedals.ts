import { PostgresService } from "./DbService.js";
import { deliverBadgeAwards } from "./pushNotificationService.js";

// Medals for training: HIIT session counts and run plan moments. Seeded in
// `EXTRA_BADGES` with category "competition" and a null requirement, so the
// workout evaluator never grants them and `revokeUnearnedBadges` never takes
// them back; they are granted here, by the service that knows the fact.

const db = PostgresService.getInstance();

/** Session counts that earn a medal: `hiit_<n>`. */
export const HIIT_MEDAL_COUNTS = [1, 5, 10, 25, 50];
export const PLAN_PERFECT_WEEK_MEDAL = "plan_perfect_week";
export const PLAN_GOAL_MEDAL = "plan_goal_reached";

export function hiitMedalIds(totalSessions: number): string[] {
  return HIIT_MEDAL_COUNTS.filter((n) => totalSessions >= n).map((n) => `hiit_${n}`);
}

/**
 * Grant medals the user doesn't hold yet and announce the new ones (one push
 * each, one summary above the burst limit). Idempotent: a medal already held
 * is not re-announced. Returns the ids newly granted.
 */
export async function grantTrainingMedals(userId: string, badgeIds: string[]): Promise<string[]> {
  if (badgeIds.length === 0) return [];
  const inserted = await db.query<{ badge_id: string }>(
    `INSERT INTO user_badges (user_id, badge_id, earned_at)
     SELECT $1, b.badge_id, NOW() FROM badges b WHERE b.badge_id = ANY($2::text[])
     ON CONFLICT (user_id, badge_id) DO NOTHING
     RETURNING badge_id`,
    [userId, badgeIds],
  );
  const ids = inserted.map((r) => r.badge_id);
  if (ids.length === 0) return [];
  try {
    const rows = await db.query<{ badge_id: string; name: string; description: string; rarity: "common" | "rare" | "legendary"; icon: string }>(
      `SELECT badge_id, name, description, rarity, icon FROM badges WHERE badge_id = ANY($1::text[])`,
      [ids],
    );
    await deliverBadgeAwards(
      userId,
      rows.map((b) => ({ badgeId: b.badge_id, name: b.name, description: b.description, rarity: b.rarity, icon: b.icon })),
      "upload",
    );
  } catch (err: any) {
    console.error("[training medals] announce failed:", err?.message ?? err);
  }
  return ids;
}

/** Best-effort: a failed grant is retried by the next sync. */
export async function grantHiitMedals(userId: string, totalSessions: number): Promise<void> {
  try {
    await grantTrainingMedals(userId, hiitMedalIds(totalSessions));
  } catch (err: any) {
    console.error("[training medals] HIIT grant failed:", err?.message ?? err);
  }
}
