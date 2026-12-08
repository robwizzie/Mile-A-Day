import { Response } from "express";
import { AuthenticatedRequest } from "../middleware/auth.js";
import { grantHiitMedals } from "../services/trainingMedals.js";
import {
  getHiitState,
  sanitizeHiitProfile,
  sanitizeHiitSessions,
  syncHiit,
} from "../services/hiitService.js";

/**
 * GET /hiit
 *
 * The caller's saved HIIT history: total count, the latest sessions and the
 * learned profile. Self-scoped on `req.userId`.
 */
export async function getHiit(req: AuthenticatedRequest, res: Response) {
  try {
    return res.status(200).json(await getHiitState(req.userId!));
  } catch (error: any) {
    console.error("Error loading HIIT history:", error.message);
    return res.status(500).json({ error: "Error loading HIIT history" });
  }
}

/**
 * PUT /hiit/sync  { sessions: [...], profile?: {...} }
 *
 * Saves the phone's sessions (idempotent per session id) and its learned
 * profile, and answers with the account's state. Entries that fail the bounds
 * checks are dropped, never a 400.
 */
export async function putHiitSync(req: AuthenticatedRequest, res: Response) {
  try {
    const sessions = sanitizeHiitSessions(req.body?.sessions);
    const profile = sanitizeHiitProfile(req.body?.profile);
    const state = await syncHiit(req.userId!, sessions, profile);
    // Session-count medals (hiit_1 … hiit_50), judged on the saved total.
    await grantHiitMedals(req.userId!, state.total_sessions);
    return res.status(200).json(state);
  } catch (error: any) {
    console.error("Error saving HIIT history:", error.message);
    return res.status(500).json({ error: "Error saving HIIT history" });
  }
}
