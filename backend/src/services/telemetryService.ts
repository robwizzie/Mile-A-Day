import { PostgresService } from "./DbService.js";

const db = PostgresService.getInstance();

/// Exported so the admin adoption panel imports the SAME string it charts —
/// a restated literal there would drift the first time a key changed (the
/// meter-constants rule in backend.md).
export const FLYOVER_PLAY_FEATURE = "flyover_play";

/// The share flow, mirrored by iOS `ShareTelemetry`. The point of the share
/// redesign is more Instagram posts and more downloads, and neither is
/// observable from here without these: `instagram` already exists as an
/// onboarding referral source, so a rise in `share_instagram` should show up
/// as a rise in that answer. Without the pair there is no way to tell whether
/// any of it worked.
export const SHARE_OPENED_FEATURE = "share_opened";
export const SHARE_INSTAGRAM_FEATURE = "share_instagram";
export const SHARE_SHEET_FEATURE = "share_sheet";
export const SHARE_SAVED_FEATURE = "share_saved";

/// The Weekly Recap screen (iOS), opened from the Saturday-evening push or
/// in-app, and shared from. Together they answer whether the recap is read
/// and whether it travels — the reason it was built.
/// Share Studio v2's other destinations and the card FAMILY that was shared.
/// A fixed set on purpose: a template id interpolated into a key would turn
/// this allowlist into a free-text sink one new template at a time.
export const SHARE_DESTINATION_FEATURES = [
  "share_instagram_feed",
  "share_messages",
  "share_link",
] as const;
export const SHARE_FAMILY_FEATURES = [
  "share_family_picture",
  "share_family_route",
  "share_family_streak",
  "share_family_flamey",
  "share_family_stats",
  "share_family_week",
  "share_family_medal",
  "share_family_record",
  "share_family_month",
  "share_family_year",
  "share_family_training",
] as const;
export const WEEKLY_RECAP_OPENED_FEATURE = "weekly_recap_opened";
export const WEEKLY_RECAP_SHARED_FEATURE = "weekly_recap_shared";
/// Year in Miles: opened the story (shares ride `share_family_year`).
export const YEAR_IN_MILES_OPENED_FEATURE = "year_in_miles_opened";

/// Mile A Day+ conversion, mirrored by iOS `PlusTelemetry`. New accounts are
/// split between two onboarding paywalls (`paywallVariantFor` in
/// plusService); these say which one each person SAW, so purchases in
/// `plus_purchases` can be compared per variant. The streak card is the
/// in-the-moment offer on the dashboard (shown / tapped).
export const PLUS_PAYWALL_STREAK_FEATURE = "plus_paywall_streak";
export const PLUS_PAYWALL_FLAMEY_FEATURE = "plus_paywall_flamey";
export const PLUS_PAYWALL_CLOSET_FEATURE = "plus_paywall_closet";
export const PLUS_STREAK_CARD_SHOWN_FEATURE = "plus_streak_card_shown";
export const PLUS_STREAK_CARD_TAPPED_FEATURE = "plus_streak_card_tapped";
export const PLUS_FEATURES = [
  PLUS_PAYWALL_STREAK_FEATURE,
  PLUS_PAYWALL_FLAMEY_FEATURE,
  PLUS_PAYWALL_CLOSET_FEATURE,
  PLUS_STREAK_CARD_SHOWN_FEATURE,
  PLUS_STREAK_CARD_TAPPED_FEATURE,
] as const;

/// Features a client may record. An off-list value is DROPPED, not stored —
/// the table must stay a set of known, chartable signals, never a free-text
/// sink (the referral_detail lesson).
export const TRACKED_FEATURES = new Set<string>([
  FLYOVER_PLAY_FEATURE,
  SHARE_OPENED_FEATURE,
  SHARE_INSTAGRAM_FEATURE,
  SHARE_SHEET_FEATURE,
  SHARE_SAVED_FEATURE,
  ...SHARE_DESTINATION_FEATURES,
  ...SHARE_FAMILY_FEATURES,
  WEEKLY_RECAP_OPENED_FEATURE,
  WEEKLY_RECAP_SHARED_FEATURE,
  YEAR_IN_MILES_OPENED_FEATURE,
  ...PLUS_FEATURES,
]);

export async function recordFeatureEvent(
  userId: string,
  feature: string,
): Promise<boolean> {
  if (!TRACKED_FEATURES.has(feature)) return false;
  // One row per user/feature/DAY: the adoption panel only ever charts
  // users_ever/users_30d and event counts, and per-day granularity answers
  // those identically while capping growth at users × features × days —
  // a replay loop (or a broken client retrying) can't inflate the table.
  // Explicit ::text casts: a parameter used in both a bare SELECT list and a
  // varchar comparison gets two deduced types and Postgres refuses the
  // statement (42P08 "inconsistent types deduced").
  await db.query(
    `INSERT INTO feature_events (user_id, feature)
     SELECT $1::text, $2::text
     WHERE NOT EXISTS (
       SELECT 1 FROM feature_events
       WHERE user_id = $1::text AND feature = $2::text
         AND created_at >= date_trunc('day', now())
     )`,
    [userId, feature],
  );
  return true;
}
