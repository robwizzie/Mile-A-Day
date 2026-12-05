import cron from "node-cron";
import { runJob } from "./cronRunner.js";
import { sendYearInMilesPushes } from "../services/yearInMilesPushService.js";

/**
 * Hourly at :45 — "Your Year in Miles is here", for users whose local clock
 * just turned 10:00 (11:00 when the daily reminder owns 10) on January 1, or
 * on a later day of the first week if they were missed. :45 is clear of the
 * other hourly jobs. Outside the launch window the job returns before any
 * query. Who is due, the per-device gate and the once-per-year claim all live
 * in yearInMilesPushService; the kill switch is YEAR_IN_REVIEW_DISABLED.
 */
export function startYearInMilesCron(): void {
  cron.schedule("45 * * * *", async () => {
    await runJob("year_in_miles.send", () => sendYearInMilesPushes());
  });

  console.log("Year in Miles cron scheduled (hourly at :45, local Jan 1 10 AM).");
}
