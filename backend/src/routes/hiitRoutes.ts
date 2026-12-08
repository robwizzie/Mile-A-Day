import { Router } from "express";
import { getHiit, putHiitSync } from "../controllers/hiitController.js";

const router = Router();

// Self-scoped on req.userId (mounted after authenticateToken in server.ts):
// a runner's HIIT history is theirs alone and is served on no friend surface.
router.get("/", getHiit);
router.put("/sync", putHiitSync);

export default router;
