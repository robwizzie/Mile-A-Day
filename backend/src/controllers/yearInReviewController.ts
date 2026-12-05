import { Response } from "express";
import { AuthenticatedRequest } from "../middleware/auth.js";
import hasRequiredKeys from "../utils/hasRequiredKeys.js";
import {
  getYearInReview as buildYearInReview,
  getYearInReviewYears as listYears,
  YearInReviewRequestError,
} from "../services/yearInReviewService.js";
import { signMediaUrlsDeep } from "../services/mediaSigningService.js";

/**
 * Year in Miles. Self-only (`requireSelfAccess` on the route): it carries the
 * viewer's own photos, route heat map and the friends they hyped most.
 *
 * `year` is optional (default: last year); the response says which it chose.
 */
export async function getYearInReview(req: AuthenticatedRequest, res: Response) {
  if (!hasRequiredKeys(["userId"], req, res)) return;

  const raw = req.query.year;
  if (raw !== undefined && typeof raw !== "string") {
    return res.status(400).json({ error: "year must be a four-digit year", code: "invalid_year" });
  }

  try {
    const review = await buildYearInReview(req.params.userId, raw || undefined);
    if (!review) return res.status(404).json({ error: "User not found" });
    return res.status(200).json(signMediaUrlsDeep(review));
  } catch (error: any) {
    if (error instanceof YearInReviewRequestError) {
      return res.status(error.status).json({ error: error.message, code: error.code });
    }
    console.error("Error getting year in review:", error.message);
    return res.status(500).json({ error: "Error getting year in review" });
  }
}

/** The years this user has a review for (the Profile archive, the launch tile). */
export async function getYearInReviewYears(req: AuthenticatedRequest, res: Response) {
  if (!hasRequiredKeys(["userId"], req, res)) return;
  try {
    const years = await listYears(req.params.userId);
    if (!years) return res.status(404).json({ error: "User not found" });
    return res.status(200).json(years);
  } catch (error: any) {
    console.error("Error listing year in review years:", error.message);
    return res.status(500).json({ error: "Error listing years" });
  }
}
