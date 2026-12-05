import { Router } from "express";
import { requireSelfAccess } from "../middleware/auth.js";
import {
  getYearInReview,
  getYearInReviewYears,
} from "../controllers/yearInReviewController.js";

const router = Router();

// Year in Miles. The list first: Express would otherwise never reach it.
router.get(
  "/:userId/year-in-review/years",
  requireSelfAccess("userId"),
  getYearInReviewYears,
);
router.get(
  "/:userId/year-in-review",
  requireSelfAccess("userId"),
  getYearInReview,
);

export default router;
