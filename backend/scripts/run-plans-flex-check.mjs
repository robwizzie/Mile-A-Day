/**
 * Run Plans: flexible plan check (contract /p/mad-run-plans-flex-contract, Dec 2 2026).
 *
 *   E. ENGINE (pure): the rest bank (7/6/5/3 runs a week: caps, earn rates,
 *      a missed day on an empty bank), the generator honouring busy days and
 *      rest / busy / no_hard patterns, `flexOptions` (never two hard days in a
 *      row, patterns respected, the Wednesday case, drop order, make-up capped,
 *      every option passes validateChanges), mid-run override checks, own-run grade.
 *   S. SERVICE (DB): settings (schedule_mode, busy_days), served plan fields,
 *      day limits, /flex/options on fixed vs flexible plans, pick = a flex_pick
 *      proposal created AND applied (undo restores), propose stays pending,
 *      patterns / day notes, grade override accepted / rejected, Anthropic
 *      suggestions returned (never saved).
 *
 * Usage: DATABASE_URL=... node scripts/run-plans-flex-check.mjs (after `npm run build`)
 */
import { PostgresService } from "../dist/services/DbService.js";
import * as E from "../dist/services/runPlans/engine.js";
import * as S from "../dist/services/runPlans/runPlanService.js";
import * as C from "../dist/services/runPlans/coachSettings.js";
import * as A from "../dist/services/runPlans/anthropicCoach.js";
import * as Ctl from "../dist/controllers/runPlansController.js";
import { uploadWorkouts } from "../dist/services/workoutService.js";
import { FOUNDING_CUTOFF } from "../dist/services/plusCatalog.js";

const db = PostgresService.getInstance();
let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"}  ${label} → ${JSON.stringify(actual)}${ok ? "" : ` (expected ${JSON.stringify(expected)})`}`);
}
async function rejects(label, fn, code) {
  try {
    await fn();
    check(label, "resolved", code);
  } catch (e) {
    check(label, e?.code ?? e?.message, code);
  }
}

// ─── E. Engine (pure) ─────────────────────────────────────────────────────

const PROFILE = E.normalizeProfile({ weekly_miles_4w: 20, longest_run_30d_mi: 6, has_hr: true, max_hr: 189, resting_hr: 58, zones: [{ zone: 2, low: 132, high: 146 }, { zone: 4, low: 161, high: 174 }], vdot: 40, experience: "experienced", typical_run_hour: 18 });
const paces = E.pacesFor(40, "vdot");
const hr = E.hrBandsFor(PROFILE);
const settings = (o = {}) => ({ goals: [{ type: "distance_time", distance: "5k", distance_mi: 3.11, target_s: 1320 }], target_date: null, runs_per_week: 5, difficulty: 3, walk_mode: "built_in", fixed_walk_days: [], start_date: "2026-11-23", ...o });
const bctx = E.buildContextFor({ settings: settings(), paces, hr });
const D0 = "2026-11-23"; // a Monday
const mk = (spec) => E.buildDay(spec, bctx, { phase: "rolling", week_index: 0 });
const sched = (o = {}) => ({ mode: "flexible", busy_days: [], patterns: [], day_notes: [], ...o });
const pat = (weekday, kind) => ({ id: `p_${weekday}${kind}`, weekday, kind, note: null, source: "user", created_at: "" });
const run = (d, mi) => ({ workout_id: `w-${d}`, local_date: d, workout_type: "running", distance_mi: mi, duration_s: mi * 600, moving_s: mi * 600 });

console.log("\n— rest bank: R = 7 − runs, earn max(R,1)/runs per run day, cap max(R,1)+2 (≤ 6)");
{
  const rb = (rpw) => E.restBank(rpw, D0, D0, new Map());
  check("7/6/5/3 runs a week → caps 3/3/4/6", [7, 6, 5, 3].map((n) => rb(n).cap), [3, 3, 4, 6]);
  check("…earn per run day 1/7, 1/6, 2/5, 4/3", [7, 6, 5, 3].map((n) => rb(n).earn_per_run), [0.1429, 0.1667, 0.4, 1.3333]);
  check("…start balance min(cap, max(R,1)) = 1/1/2/4", [7, 6, 5, 3].map((n) => rb(n).days), [1, 1, 2, 4]);
  check("…rest days per week = 7 − runs", [7, 6, 5, 3].map((n) => rb(n).rest_days_per_week), [0, 1, 2, 4]);
  check("text names the balance, cap and rate", rb(6).text, "1 rest day banked (up to 3). You earn 1 every 6 run days.");
  // 6 runs a week: two run days → 1 + 2/6.
  const two = E.restBank(6, D0, E.addDays(D0, 2), new Map([[D0, 3], [E.addDays(D0, 1), 3]]));
  check("6/wk: two run days → 1 day + 0.33 toward the next", [two.days, two.progress], [1, 0.33]);
  const six = E.restBank(6, D0, E.addDays(D0, 6), new Map(E.dateRange(D0, E.addDays(D0, 5)).map((d) => [d, 3])));
  check("6/wk: six run days → 2 days banked", six.days, 2);
  const capped = E.restBank(3, D0, E.addDays(D0, 20), new Map(E.dateRange(D0, E.addDays(D0, 19)).map((d) => [d, 2])));
  check("3/wk: never past the cap of 6", [capped.days, capped.progress], [6, 0]);
  const today = E.restBank(6, D0, D0, new Map([[D0, 2]]));
  check("today counts once it has a run", [today.days, today.progress], [1, 0.17]);
  const short = E.restBank(6, D0, E.addDays(D0, 1), new Map([[D0, 0.4]]));
  check("a run under 0.5 mi doesn't count: the day spends the banked day", [short.days, short.used_this_week], [0, 1]);
  // Empty bank: the second day without a run is a MISSED day, the balance never goes negative.
  const missed = E.restBank(6, D0, E.addDays(D0, 3), new Map([[E.addDays(D0, 2), 3]]));
  check("missed day with an empty bank: spent 1, missed 1, balance ≥ 0", [missed.days, missed.progress, missed.used_this_week, missed.missed_this_week], [0, 0.17, 1, 1]);
}

console.log("\n— the generator honours busy days and patterns (both modes)");
{
  const hist = [{ local_date: "2026-11-20", distance_mi: 6 }];
  const bad = [];
  const cap30 = E.busyCapMi(paces);
  for (const rpw of [3, 4, 5, 6, 7]) {
    for (const sch of [{ mode: "fixed", busy_days: [1, 3], patterns: [], day_notes: [] }, sched({ patterns: [pat(3, "busy"), pat(5, "no_hard")] }), sched({ patterns: [pat(5, "rest"), pat(2, "no_hard")] })]) {
      const s = settings({ runs_per_week: rpw, schedule: sch });
      const days = E.generateDays({ settings: s, profile: PROFILE, paces, hr }, D0, E.addDays(D0, 27), hist);
      const wd = E.scheduleWeekdays(sch);
      const tag = `${rpw}/${sch.mode}/${sch.patterns.map((p) => p.kind + p.weekday).join(",") || sch.busy_days.join(",")}`;
      for (const { local_date, day } of days) {
        const w = E.weekdayIndex(local_date);
        if (wd.avoid.has(w) && (day.is_hard || day.kind === "long")) bad.push(`${tag}: ${day.kind} on ${E.weekdayName(local_date)}`);
        if (wd.busy.has(w) && day.kind === "easy" && day.distance_mi > cap30 + 1e-9) bad.push(`${tag}: ${day.distance_mi} mi on busy ${E.weekdayName(local_date)}`);
        if (wd.rest.has(w) && day.kind !== "walk") bad.push(`${tag}: ${day.kind} on rest ${E.weekdayName(local_date)}`);
      }
      const runsWk = days.slice(0, 7).filter((d) => d.day.kind !== "walk").length;
      if (runsWk !== rpw - (rpw === 7 && wd.rest.size ? 1 : 0)) bad.push(`${tag}: ${runsWk} runs in week 1`);
      const map = new Map(days.map((d) => [d.local_date, d.day]));
      const v = E.validateChanges({ today: D0, days: map, actual: hist }, days.map((d) => ({ local_date: d.local_date, after: d.day })));
      if (!v.ok) bad.push(`${tag}: ${v.violations[0].rule} ${v.violations[0].local_date}`);
    }
  }
  check("no hard / long run on busy or no_hard weekdays, busy easy ≤ 30 min, rest weekdays walk, runs/week kept, HARD rules pass", bad, []);
  check("busy cap = 30 min at easy pace (quarter miles, ≥ 1 mi)", [cap30, cap30 * ((paces.easy_s[0] + paces.easy_s[1]) / 2) <= 1800], [Math.max(1, Math.floor((1800 / Math.round((paces.easy_s[0] + paces.easy_s[1]) / 2)) * 4) / 4), true]);
  const plain = E.generateDays({ settings: settings(), profile: PROFILE, paces, hr }, D0, E.addDays(D0, 27), hist);
  const withEmpty = E.generateDays({ settings: settings({ schedule: { mode: "fixed", busy_days: [], patterns: [], day_notes: [] } }), profile: PROFILE, paces, hr }, D0, E.addDays(D0, 27), hist);
  check("an empty schedule generates exactly the old plan (old plans unchanged)", JSON.stringify(withEmpty) === JSON.stringify(plain), true);
  check("normalizeSchedule({}) = fixed, nothing set", E.normalizeSchedule({}), { mode: "fixed", busy_days: [], patterns: [], day_notes: [] });
  check("busy_days ignored on a flexible schedule", E.normalizeSchedule({ mode: "flexible", busy_days: [1] }).busy_days, []);
}

// A flexible week for the options: Mon + Tue easy done, Wed easy, Thu intervals, Fri easy, Sat long 6, Sun tempo.
const easy3 = mk({ kind: "easy", distance_mi: 3 });
const weekOf = (specs) => new Map(specs.map((sp, i) => [E.addDays(D0, i), sp ? mk(sp) : mk({ kind: "walk" })]));
const WED = E.addDays(D0, 2);
const baseWeek = () => {
  const m = weekOf([{ kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "intervals", reps: 5, rep_mi: 0.5 }, { kind: "easy", distance_mi: 3 }, { kind: "long", distance_mi: 6 }, { kind: "tempo", work_mi: 2, distance_mi: 4 }]);
  m.set(E.addDays(D0, 7), easy3);
  m.set(E.addDays(D0, 8), mk({ kind: "intervals", reps: 5, rep_mi: 0.5 }));
  return m;
};
const histRuns = [run("2026-11-14", 6), run("2026-11-18", 4)];
const bankOf = (days) => ({ days, progress: 0, cap: 4, earn_per_run: 0.4, rest_days_per_week: 2, used_this_week: 0, missed_this_week: 0, text: "" });
const zoneOf = (short_mi = 0) => ({ window_days: 28, planned_min: 0, done_min: 0, short_min: 0, short_mi, text: "" });
const flex = ({ date = WED, today = date, days = baseWeek(), schedule = sched(), runs = [run(D0, 3), run(E.addDays(D0, 1), 3)], readiness = { energy: 8, soreness: 1, time_available_min: 60, fatigue: false, from_checkin: true }, bank = bankOf(1), zone2 = zoneOf() } = {}) => {
  const all = [...histRuns, ...runs];
  const vctx = { today, days, actual: all.filter((r) => r.local_date < today).map((r) => ({ local_date: r.local_date, distance_mi: r.distance_mi })), settings: settings({ schedule }), profile: PROFILE };
  const t0 = Date.now();
  const options = E.flexOptions({ date, vctx, bctx, schedule, runs: all, readiness, bank, zone2 });
  return { options, vctx, ms: Date.now() - t0 };
};
/** The week after applying an option (yesterday and next Monday included). */
const afterOf = (vctx, date, o) => {
  const m = new Map(vctx.days);
  m.set(date, o.day);
  for (const c of o.changes) m.set(c.local_date, c.after);
  return m;
};
/** A session option's id (stable across picks): kind + slugged title of the stored day on `date`. */
const sid = (m, d) => { const x = m.get(d); return `session:${x.kind}:${x.title.toLowerCase().replace(/[^a-z0-9]+/g, "-").replace(/^-|-$/g, "")}`; };
const backToBack = (m) => [...m.keys()].sort().filter((d) => m.get(d)?.is_hard && m.get(E.addDays(d, 1))?.is_hard);

console.log("\n— flexOptions: the Wednesday case (easy Mon + Tue done, Thursdays busy, intervals + tempo + long left)");
{
  const schedule = sched({ patterns: [pat(3, "busy")] });
  const { options, vctx, ms } = flex({ schedule });
  const byId = new Map(options.map((o) => [o.id, o]));
  const easyToday = byId.get(sid(vctx.days, WED));
  const rec = options.find((o) => o.recommended);
  check("options: today's easy, intervals, the long run, tempo, rest, own", options.map((o) => o.id), [sid(vctx.days, WED), sid(vctx.days, E.addDays(D0, 3)), sid(vctx.days, E.addDays(D0, 5)), sid(vctx.days, E.addDays(D0, 6)), "rest", "own"]);
  check("“easy today” is warned: intervals, tempo and the long run would all land Fri–Sun", easyToday?.warnings, ["Intervals, the long run and tempo would all land Fri–Sun."]);
  check("…and scores below the recommended option", easyToday.score < rec.score, true);
  check("a hard session is recommended: intervals today", [rec.id, rec.day.kind, rec.label], [sid(vctx.days, E.addDays(D0, 3)), "intervals", "5 × 800m today"]);
  check("…its reason names the busy Thursday", rec.reason.includes("Thu is busy: today keeps the week possible."), true);
  const thu = E.addDays(D0, 3);
  const cap30 = E.busyCapMi(paces);
  const bad = [];
  for (const o of options) {
    const m = afterOf(vctx, WED, o);
    const b2b = backToBack(m);
    if (b2b.length) bad.push(`${o.id}: hard ${b2b.join(",")}`);
    const t = m.get(thu);
    if (t && (t.is_key || t.is_hard || (t.kind === "easy" && t.distance_mi > cap30 + 1e-9))) bad.push(`${o.id}: Thu ${t.title}`);
    const v = E.validateChanges(vctx, [{ local_date: WED, after: o.day }, ...o.changes.map((c) => ({ local_date: c.local_date, after: c.after }))]);
    if (!v.ok) bad.push(`${o.id}: ${v.violations[0].rule}`);
  }
  check("no option has two hard days in a row, a busy Thursday stays easy ≤ 30 min, every option passes validateChanges", bad, []);
  check("intervals today: only Wed's easy moves (to Thursday, shrunk to 30 min)", rec.changes.map((c) => [E.weekdayName(c.local_date), c.after.kind, c.after.distance_mi <= cap30]), [["Thu", "easy", true]]);
  // Rest today: 5 items, 4 days → an EASY one is dropped (never a key session while a key-free option exists).
  const rest = byId.get("rest");
  check("rest today drops an easy run, not a key session", [rest.dropped.length, rest.dropped.every((x) => x.title.startsWith("Easy"))], [1, true]);
  check("…its miles have nowhere to go (Thu is busy): a zone 2 balance warning", rest.warnings.some((w) => w.includes("stays on your zone 2 balance")), true);
  check("…the dropped day is recorded on today's day for the week budget", rest.day.flex_dropped?.map((x) => x.kind), ["easy"]);
  check("the search stays fast (< 1.5 s for the whole option set)", ms < 1500, true);
}

console.log("\n— flexOptions: rest / no_hard patterns, day notes, yesterday hard, tired");
{
  const schedule = sched({ patterns: [pat(4, "rest"), pat(5, "no_hard")] });
  const { options, vctx } = flex({ schedule });
  const fri = E.addDays(D0, 4), sat = E.addDays(D0, 5);
  const bad = [];
  for (const o of options) {
    const m = afterOf(vctx, WED, o);
    if (m.get(fri)?.kind !== "walk") bad.push(`${o.id}: Fri ${m.get(fri)?.title}`);
    const s = m.get(sat);
    if (s && (s.is_hard || s.kind === "long")) bad.push(`${o.id}: Sat ${s.title}`);
    if (backToBack(m).length) bad.push(`${o.id}: back to back`);
  }
  check("rest Friday holds nothing, no_hard Saturday gets no hard session or long run", bad, []);
  const note = flex({ schedule: sched({ day_notes: [{ local_date: WED, kind: "rest", note: "Travelling" }] }) });
  check("a rest day note on today: no session offered for today", note.options.filter((o) => o.kind === "session").length, 0);
  // Yesterday (Tue) hard: no hard option today.
  const days = baseWeek();
  days.set(E.addDays(D0, 1), mk({ kind: "tempo", work_mi: 2, distance_mi: 4 }));
  const yh = flex({ days });
  check("yesterday was hard → no hard session offered today", yh.options.filter((o) => o.day.is_hard).length, 0);
  const tired = flex({ readiness: { energy: 2, soreness: 7, time_available_min: 60, fatigue: false, from_checkin: true } });
  const trec = tired.options.find((o) => o.recommended);
  check("tired and sore → the recommended option is easy", [trec.day.is_hard, trec.day.kind === "long"], [false, false]);
  const short = flex({ readiness: { energy: 8, soreness: 1, time_available_min: 20, fatigue: false, from_checkin: true } });
  const iv = short.options.find((o) => o.day.kind === "intervals");
  check("not enough time → warned and penalised", [iv.warnings.some((w) => /^Needs about \d+ min; you have 20\.$/.test(w)), iv.recommended], [true, false]);
  const fat = flex({ readiness: { energy: null, soreness: null, time_available_min: null, fatigue: true, from_checkin: false } });
  check("fatigue signals → rest is recommended", fat.options.find((o) => o.recommended)?.id, "rest");
}

console.log("\n— flexOptions: drop order and key sessions that can't fit");
{
  // Sat: intervals stored, Sun tempo; Fri (yesterday) was a hard day. Only Sunday is left after today.
  const days = weekOf([{ kind: "easy", distance_mi: 3 }, null, { kind: "easy", distance_mi: 3 }, null, { kind: "tempo", work_mi: 2, distance_mi: 4 }, { kind: "intervals", reps: 5, rep_mi: 0.5 }, { kind: "tempo", work_mi: 2, distance_mi: 4 }]);
  days.set(E.addDays(D0, 7), easy3);
  const SAT = E.addDays(D0, 5);
  const { options } = flex({ date: SAT, days, runs: [run(D0, 3), run(E.addDays(D0, 2), 3), run(E.addDays(D0, 4), 4)] });
  // Next week's sessions are never offered (they only move to make room, Dec 5 2026).
  check("yesterday hard: no hard session today; rest and own offered (never next week's runs)", options.map((o) => o.id), ["rest", "own"]);
  const rest = options.find((o) => o.id === "rest");
  check("one key session can't fit: dropped with a warning", [rest.dropped.length, rest.warnings.filter((w) => w.endsWith("doesn't fit in the next 7 days.")).length], [1, 1]);
  check("…the other key session stays (Sunday)", rest.changes.length === 0 || rest.changes.every((c) => c.after.is_hard || c.after.kind === "walk"), true);
}

console.log("\n— a pick rearranges the next 7 days, not just to Sunday (Dec 4–5 2026)");
{
  // 7 runs a week. Fri long 4.5 done, Sat time trial (key), Sun recovery + strides; next week Mon tempo,
  // Tue recovery, Wed easy + strides, Thu intervals. Picking Sunday's recovery run for Saturday used to
  // drop the time trial (Sunday sits beside Monday's tempo) and leave Sunday a walk.
  const days = weekOf([{ kind: "easy", distance_mi: 1.5 }, { kind: "easy", distance_mi: 1.5 }, { kind: "easy", distance_mi: 1.5 }, { kind: "easy", distance_mi: 1.5 }, { kind: "long", distance_mi: 4.5 }, { kind: "calibration", distance_mi: 3.11 }, { kind: "easy", distance_mi: 1, strides: true, recovery: true }]);
  days.set(E.addDays(D0, 7), mk({ kind: "tempo", work_mi: 2, distance_mi: 3 }));
  days.set(E.addDays(D0, 8), mk({ kind: "easy", distance_mi: 1, recovery: true }));
  days.set(E.addDays(D0, 9), mk({ kind: "easy", distance_mi: 1, strides: true }));
  days.set(E.addDays(D0, 10), mk({ kind: "intervals", reps: 5, rep_mi: 0.25 }));
  days.set(E.addDays(D0, 11), mk({ kind: "easy", distance_mi: 1, recovery: true }));
  const SAT = E.addDays(D0, 5), SUN = E.addDays(D0, 6);
  const runs = [0, 1, 2, 3].map((i) => run(E.addDays(D0, i), 1.5)).concat([run(E.addDays(D0, 4), 4.5)]);
  const { options, vctx } = flex({ date: SAT, days, runs });
  const pick = options.find((o) => o.kind === "session" && o.day.kind === "easy");
  check("the pick is offered", Boolean(pick), true);
  check("nothing is dropped: the time trial and every session stay", [pick?.dropped.length, pick?.warnings.filter((w) => /doesn't fit/.test(w)).length], [0, 0]);
  const after = afterOf(vctx, SAT, pick);
  const kinds = (from, n) => Array.from({ length: n }, (_, i) => after.get(E.addDays(from, i))?.kind);
  check("Sunday is a run, never a walk", after.get(SUN)?.kind !== "walk", true);
  check("the time trial is still in the next 7 days", kinds(SUN, 6).includes("calibration"), true);
  let b2b = false;
  for (let i = 0; i < 7; i++) if (after.get(E.addDays(SAT, i))?.is_hard && after.get(E.addDays(SAT, i + 1))?.is_hard) b2b = true;
  check("…with no two hard days in a row", b2b, false);
  check("every other day that changes says why", pick.changes.every((c) => typeof c.why === "string" && c.why.length > 10), true);
  check("…the time trial lands on Sunday and Monday's tempo moves a day, not dropped", [after.get(SUN)?.kind, after.get(E.addDays(D0, 7))?.is_hard, after.get(E.addDays(D0, 8))?.kind], ["calibration", false, "tempo"]);
  check("…and next week's sessions are never offered for Saturday", options.some((o) => o.kind === "session" && (o.day.kind === "tempo" || o.day.kind === "intervals")), false);
  check("…nor moved into this week", pick.changes.filter((c) => c.local_date <= SUN).every((c) => c.after.kind !== "tempo" && c.after.kind !== "intervals"), true);
  check("weeks touched carry before/after miles", pick.weeks?.length >= 1 && pick.weeks.every((w) => w.before_mi >= 0 && w.after_mi >= 0), true);
}

console.log("\n— make-up: zone 2 owed, a good day and an easy pick → a little more, capped");
{
  // Fri: easy 3 stored, Sat long 8, Sun easy 2 (long run 8 → easy cap 4 mi).
  const days = weekOf([{ kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, null, { kind: "tempo", work_mi: 2, distance_mi: 4 }, { kind: "easy", distance_mi: 3 }, { kind: "long", distance_mi: 8 }, { kind: "easy", distance_mi: 2 }]);
  days.set(E.addDays(D0, 7), easy3);
  const FRI = E.addDays(D0, 4);
  const runs = [run("2026-11-21", 8), run(D0, 3), run(E.addDays(D0, 1), 3), run(E.addDays(D0, 3), 4)];
  const { options } = flex({ date: FRI, days, runs, zone2: zoneOf(5) });
  const top = options.find((o) => o.recommended);
  const mu = options.find((o) => o.id === `makeup:${FRI}`);
  const weekMi = [...days].filter(([d, x]) => d <= E.addDays(D0, 6) && x.kind !== "walk").reduce((a, [, x]) => a + x.distance_mi, 0);
  check("today's easy run is the pick", [top.id, top.day.distance_mi], [sid(days, FRI), 3]);
  check("make-up variant: +1 mi (the easy cap: half the 8 mi long run), not the 5 mi owed", [mu?.label, mu?.day.distance_mi, mu?.recommended], ["Easy 4 mi (+1 make-up)", 4, false]);
  check("…never past 10% of the week's miles", mu.day.distance_mi - 3 <= weekMi * 0.1 + 1e-9, true);
  const none = flex({ date: FRI, days, runs, zone2: zoneOf(5), readiness: { energy: 4, soreness: 3, time_available_min: null, fatigue: false, from_checkin: true } });
  check("no make-up on an ordinary day", none.options.some((o) => o.id.startsWith("makeup:")), false);
  const later = flex({ date: E.addDays(D0, 5), today: FRI, days, runs, zone2: zoneOf(0) });
  check("options for tomorrow are labelled tomorrow", later.options.find((o) => o.kind === "session")?.label.endsWith("tomorrow"), true);
  const sun = flex({ date: E.addDays(D0, 6), today: FRI, days, runs, zone2: zoneOf(0) });
  check("…and two days out by the weekday", sun.options.find((o) => o.kind === "session")?.label.endsWith(" on Sun"), true);
}

console.log("\n— plan ahead + locks (§9): Friday's options from Wednesday");
{
  // Wed easy, Thu easy, Fri tempo, Sat easy, Sun long 6 (Mon + Tue done).
  const days = weekOf([{ kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "tempo", work_mi: 2, distance_mi: 4 }, { kind: "easy", distance_mi: 3 }, { kind: "long", distance_mi: 6 }]);
  days.set(E.addDays(D0, 7), easy3);
  const THU = E.addDays(D0, 3), FRI = E.addDays(D0, 4), SAT = E.addDays(D0, 5);
  const { options, vctx } = flex({ date: FRI, today: WED, days });
  const easyId = sid(days, WED);
  const easyFri = options.find((o) => o.id === easyId);
  check("Friday's options from Wednesday: the stored tempo is recommended, easy offered, no auto (Friday isn't locked)", [options.find((o) => o.recommended)?.id, Boolean(easyFri), options.some((o) => o.id === "auto")], [sid(days, FRI), true, false]);
  check("…labelled with the weekday", options.find((o) => o.recommended)?.label.endsWith(" on Fri"), true);
  check("every option's day comes back locked", options.every((o) => o.day.flex_locked === true), true);
  const moved = easyFri.changes.find((c) => c.after.kind === "tempo");
  check("easy on Friday: Friday locked, the tempo moves to another day (Wed/Thu/Sat/Sun), moved days not locked", [easyFri.day.kind, easyFri.day.flex_locked, Boolean(moved) && moved.local_date !== FRI && moved.local_date >= WED, easyFri.changes.every((c) => !c.after.flex_locked)], ["easy", true, true, true]);
  const bad = [];
  for (const o of options) {
    const m = afterOf(vctx, FRI, o);
    if (backToBack(m).length) bad.push(`${o.id}: hard ${backToBack(m).join(",")}`);
    const v = E.validateChanges(vctx, [{ local_date: FRI, after: o.day }, ...o.changes.map((c) => ({ local_date: c.local_date, after: c.after }))]);
    if (!v.ok) bad.push(`${o.id}: ${v.violations[0].rule}`);
    if (o.changes.some((c) => c.local_date < WED)) bad.push(`${o.id}: moves a day before today`);
  }
  check("no option has two hard days in a row or fails validateChanges; nothing before today moves", bad, []);
  // Apply the easy pick, then plan Saturday and Wednesday: Friday never moves.
  const picked = afterOf(vctx, FRI, easyFri);
  const sat = flex({ date: SAT, today: WED, days: picked });
  const wed = flex({ date: WED, today: WED, days: picked });
  const touches = [...sat.options, ...wed.options].filter((o) => o.changes.some((c) => c.local_date === FRI)).map((o) => o.id);
  check("a later pick on another date never moves the locked Friday", [touches, sat.options.length > 0, wed.options.length > 0], [[], true, true]);
  check("…and no auto there (only the locked date gets one)", [...sat.options, ...wed.options].some((o) => o.id === "auto"), false);
  const again = flex({ date: FRI, today: WED, days: picked });
  const auto = again.options.find((o) => o.id === "auto");
  const rec = again.options.find((o) => o.recommended);
  check("options for the locked Friday: it's free again, auto offered last = the recommended arrangement, unlocked", [auto?.kind, auto?.label, auto?.day.flex_locked, auto?.day.title === rec.day.title, JSON.stringify(auto?.changes) === JSON.stringify(rec.changes), auto?.recommended, again.options[again.options.length - 1]?.id], ["auto", "Let the plan decide", false, true, true, false, "auto"]);

  const withOrig = E.flexOptions({ date: FRI, vctx: again.vctx, bctx, schedule: sched(), runs: [...histRuns, run(D0, 3), run(E.addDays(D0, 1), 3)], readiness: { energy: 8, soreness: 1, time_available_min: 60, fatigue: false, from_checkin: true }, bank: bankOf(1), zone2: zoneOf(), original: days.get(FRI) });
  check("…with the pre-pick day as `original`, the tempo is recommended and auto puts it back on Friday", [withOrig.find((o) => o.recommended)?.day.kind, withOrig.find((o) => o.id === "auto")?.day.kind], ["tempo", "tempo"]);
  // A locked hard day is a fixed neighbour: Thu easy, Fri tempo LOCKED, Sat easy, Sun intervals.
  const lk = weekOf([{ kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "easy", distance_mi: 3 }, { kind: "tempo", work_mi: 2, distance_mi: 4 }, { kind: "easy", distance_mi: 3 }, { kind: "intervals", reps: 5, rep_mi: 0.5 }]);
  lk.set(FRI, { ...lk.get(FRI), flex_locked: true });
  lk.set(E.addDays(D0, 7), easy3);
  const nb = flex({ date: WED, today: WED, days: lk });
  const nbBad = [];
  for (const o of nb.options) {
    const m = afterOf(nb.vctx, WED, o);
    if (backToBack(m).length) nbBad.push(`${o.id}: ${backToBack(m).join(",")}`);
    if (o.changes.some((c) => c.local_date === FRI)) nbBad.push(`${o.id}: moves Fri`);
    if (m.get(THU)?.is_hard || m.get(SAT)?.is_hard) nbBad.push(`${o.id}: hard beside the locked Fri`);
  }
  check("no back-to-back hard days next to a locked hard day; the locked day never moves", [nbBad, nb.options.length > 0], [[], true]);
  const thuOpts = flex({ date: THU, today: WED, days: lk });
  check("…a hard session is never offered on the day before it", thuOpts.options.filter((o) => o.day.is_hard).map((o) => o.id), []);
}

console.log("\n— mid-run override checks and own-run grades");
{
  const day = mk({ kind: "easy", distance_mi: 3 });
  const lim = { max_mi: 6.6, hard_finish_ok: true, strides_ok: true };
  const stride = { kind: "work", duration_s: 20, target_pace_s: 400 };
  const ok = E.checkSegmentsOverride(day, [...day.segments, stride, { kind: "recover", duration_s: 60 }, stride], lim, bctx);
  check("strides added on an easy day → accepted", [ok.ok, ok.segments?.length], [true, 4]);
  check("too long (over max(limit, day) + 0.25) → total", E.checkSegmentsOverride(day, [{ kind: "steady", distance_mi: 7, target_pace_s: 600 }], lim, bctx), { ok: false, field: "total" });
  check("a fast finish next to a hard day → hard_finish", E.checkSegmentsOverride(day, [...day.segments, { kind: "work", distance_mi: 1, target_pace_s: 470 }], { ...lim, hard_finish_ok: false }, bctx), { ok: false, field: "hard_finish" });
  check("strides not allowed → strides", E.checkSegmentsOverride(mk({ kind: "long", distance_mi: 5 }), [...mk({ kind: "long", distance_mi: 5 }).segments, stride], { ...lim, hard_finish_ok: false, strides_ok: false }, bctx), { ok: false, field: "strides" });
  check("insane pace → target_pace_s", E.checkSegmentsOverride(day, [{ kind: "steady", distance_mi: 3, target_pace_s: 60 }], lim, bctx), { ok: false, field: "target_pace_s" });
  const own = mk({ kind: "easy", distance_mi: 3, own_run: true });
  check("own run: titled, completion 100 for any distance ≥ 1 mi", [own.title, own.spec.own_run, E.gradeSession(own, { actual_distance_mi: 1.2 }).completion, E.gradeSession(own, { actual_distance_mi: 0.8 }).completion], ["Your own run", true, 100, 100]);
  check("own run under 1 mi → partial completion", E.gradeSession(own, { actual_distance_mi: 0.6 }).completion < 100, true);
  const lims = E.dayLimits(WED, baseWeek(), [{ local_date: "2026-11-14", distance_mi: 6 }]);
  check("day limits: Wed before a hard Thursday → no hard finish, strides ok on an easy day", lims, { max_mi: 6.6, hard_finish_ok: false, strides_ok: true });
}

// ─── S. Service (DB) ──────────────────────────────────────────────────────

const FLEX = "rpf-flex";
const FIX = "rpf-fix";
const AIU = "rpf-ai";
const ADMIN = "rpf-admin";
// One runner per weekday: the plan's shape (and so the options) depends on the day the check runs.
const WEEK = [0, 1, 2, 3, 4, 5, 6].map((i) => `rpf-wd${i}`);
const ALL = [FLEX, FIX, AIU, ADMIN, ...WEEK];
const today = new Date().toISOString().slice(0, 10);
const month = C.currentMonth();
const savedKey = process.env.ANTHROPIC_API_KEY;
let savedSpend = null;

async function cleanup() {
  await db.query(`DELETE FROM coach_ai_calls WHERE user_id = ANY($1)`, [ALL]);
  await db.query(`DELETE FROM coach_settings WHERE user_id = ANY($1)`, [ALL]);
  await db.query(`DELETE FROM run_plans WHERE user_id = ANY($1)`, [ALL]);
  await db.query(`DELETE FROM run_fitness_profiles WHERE user_id = ANY($1)`, [ALL]);
  await db.query(`DELETE FROM workout_splits WHERE workout_id IN (SELECT workout_id FROM workouts WHERE user_id = ANY($1))`, [ALL]);
  await db.query(`DELETE FROM workouts WHERE user_id = ANY($1)`, [ALL]);
  await db.query(`DELETE FROM plus_purchases WHERE user_id = ANY($1)`, [ALL]);
  await db.query(`DELETE FROM users WHERE user_id = ANY($1)`, [ALL]);
}
function mockRes() {
  const r = { statusCode: 200, body: null, headersSent: false };
  r.status = (c) => ((r.statusCode = c), r);
  r.json = (b) => ((r.body = b), (r.headersSent = true), r);
  return r;
}
async function callCtl(fn, userId, { body = {}, query = {}, params = {}, method = "POST" } = {}) {
  const res = mockRes();
  await fn({ userId, body, query, params, method }, res, () => {});
  return { status: res.statusCode, body: res.body };
}
const dayRow = async (uid, d) => (await db.query(`SELECT d.version, d.day FROM run_plan_days d JOIN run_plans p ON p.plan_id = d.plan_id WHERE p.user_id = $1 AND p.status = 'active' AND d.local_date = $2::date`, [uid, d]))[0];
const GOALS = [{ type: "distance_time", distance: "5k", target_s: 1320 }];
/** A recent 6 mi run so the spike guard allows the long run. */
async function seedRun(id, day) {
  const d = E.addDays(day, -9);
  const end = `${d}T12:00:00.000Z`;
  await uploadWorkouts(id, [{ workoutId: `rpf-w-${id}`, distance: 6, localDate: d, date: end, timezoneOffset: 0, workoutType: "running", deviceEndDate: end, calories: 600, totalDuration: 3600, splits: [] }]);
}
/**
 * What must hold after "Your own run" is picked for a day, whatever the weekday:
 * it's current, the plan's own day stays first and recommended, "Let the plan
 * decide" comes last and puts the plan's day back. When the pick dropped
 * nothing the whole list is unchanged (a dropped run's miles are carried onto
 * the easy days left, which renames them).
 */
function afterOwnPick(opt, pick, after) {
  const ids = (x) => x.options.map((o) => o.id);
  const auto = after.options[after.options.length - 1];
  return [
    after.options.find((o) => o.current)?.id,
    after.options.find((o) => o.recommended)?.id === opt.options.find((o) => o.recommended).id,
    ids(after)[0] === ids(opt)[0],
    [auto?.id, auto?.day.title, auto?.day.flex_locked],
    pick.dropped.length > 0 || ids(after).join(",") === [...ids(opt), "auto"].join(","),
  ];
}
const afterOwnPickOk = (planDay) => ["own", true, true, ["auto", planDay.title, false], true];

async function main() {
  await cleanup();
  const afterCutoff = new Date(Date.parse(FOUNDING_CUTOFF) + 86_400_000).toISOString();
  for (const id of ALL) {
    await db.query(`INSERT INTO users (user_id, apple_sub, email, username, first_name, created_at) VALUES ($1::text, $1::text, $1::text || '@example.com', $1::text, 'RP', GREATEST(now(), $2::timestamptz))`, [id, afterCutoff]);
    await db.query(
      `INSERT INTO plus_purchases (original_transaction_id, user_id, product_id, transaction_id, kind, ownership, environment, purchased_at)
       VALUES ($1, $2, 'mad_plus_lifetime', $1, 'lifetime', 'PURCHASED', 'Sandbox', now())`,
      [`rpf-tx-${id}`, id],
    );
  }
  await db.query(`UPDATE users SET role = 'admin' WHERE user_id = $1`, [ADMIN]);
  for (const id of [FLEX, FIX, AIU]) await S.putProfile(id, PROFILE, today);
  for (const id of [FLEX, FIX, AIU]) await seedRun(id, today);

  console.log("\n— settings: schedule_mode + busy_days (create / preview / PATCH)");
  await rejects("busy_days out of range → invalid_busy_days", () => S.previewPlan(FIX, { goals: GOALS, runs_per_week: 4, difficulty: 3, walk_mode: "built_in", busy_days: [7] }, today), "invalid_busy_days");
  await rejects("more than 5 busy days → invalid_busy_days", () => S.previewPlan(FIX, { goals: GOALS, runs_per_week: 4, difficulty: 3, walk_mode: "built_in", busy_days: [0, 1, 2, 3, 4, 5] }, today), "invalid_busy_days");
  await rejects("unknown schedule_mode → invalid_schedule_mode", () => S.previewPlan(FIX, { goals: GOALS, runs_per_week: 4, difficulty: 3, walk_mode: "built_in", schedule_mode: "loose" }, today), "invalid_schedule_mode");
  const pv = await S.previewPlan(FLEX, { goals: GOALS, runs_per_week: 6, difficulty: 3, walk_mode: "fixed", fixed_walk_days: [6], schedule_mode: "flexible" }, today);
  check("flexible preview: walk_mode built_in, no fixed walk days, rest bank served", [pv.plan.schedule_mode, pv.plan.walk_mode, pv.plan.fixed_walk_days, pv.plan.rest_bank?.cap], ["flexible", "built_in", [], 3]);
  const fx = await S.createPlan(FIX, { goals: GOALS, runs_per_week: 5, difficulty: 3, walk_mode: "built_in", busy_days: [3, 1] }, today);
  check("fixed plan with busy days: served sorted, no rest bank / week budget, zone 2 served", [fx.plan.schedule_mode, fx.plan.busy_days, fx.plan.rest_bank, fx.plan.week_budget, typeof fx.plan.zone2?.planned_min, fx.plan.patterns, fx.plan.day_notes], ["fixed", [1, 3], null, null, "number", [], []]);
  const fxDays = await S.getDays(FIX, today, E.addDays(today, 27), today);
  check("…no hard session or long run lands on a busy Tue / Thu (28 days)", fxDays.filter((d) => [1, 3].includes(d.weekday) && (d.is_hard || d.kind === "long")).map((d) => d.local_date), []);
  check("…served days today onward carry limits", fxDays.every((d) => d.limits && typeof d.limits.max_mi === "number" && typeof d.limits.hard_finish_ok === "boolean" && typeof d.limits.strides_ok === "boolean"), true);
  const fo = await callCtl(Ctl.flexOptions, FIX, { method: "GET", query: { today } });
  check("GET /flex/options on a fixed plan → 409 not_flexible", [fo.status, fo.body?.error], [409, "not_flexible"]);
  const raw = (await db.query(`SELECT schedule FROM run_plans WHERE user_id = $1 AND status = 'active'`, [FIX]))[0].schedule;
  check("stored schedule", [raw.mode, raw.busy_days, raw.patterns, raw.day_notes], ["fixed", [1, 3], [], []]);

  const cur = await S.createPlan(FLEX, { goals: GOALS, runs_per_week: 7, difficulty: 3, walk_mode: "fixed", fixed_walk_days: [], schedule_mode: "flexible", busy_days: [2] }, today);
  check("flexible plan: busy_days stored [] (fixed only), week budget + rest bank served", [cur.plan.schedule_mode, cur.plan.busy_days, cur.plan.walk_mode, cur.plan.rest_bank?.cap, cur.plan.rest_bank?.days, cur.plan.week_budget?.monday], ["flexible", [], "built_in", 3, 1, E.weekStart(today)]);
  check("…week budget items are this week's run days", cur.plan.week_budget.items.every((i) => i.local_date >= E.weekStart(today) && i.local_date <= E.addDays(E.weekStart(today), 6)), true);

  console.log("\n— today's options, pick (applied), undo, propose (pending)");
  const before = await dayRow(FLEX, today);
  const opt = await S.getFlexOptions(FLEX, today, today);
  check("options for today: readiness (no check-in), rest bank, options with one recommended", [opt.date, opt.readiness.from_checkin, typeof opt.rest_bank.days, opt.options.filter((o) => o.recommended).length, opt.options.some((o) => o.id === "own")], [today, false, "number", 1, true]);
  await rejects("a date past today + 6 → invalid_today", () => S.getFlexOptions(FLEX, today, E.addDays(today, 7)), "invalid_today");
  await rejects("a date before today → invalid_today", () => S.getFlexOptions(FLEX, today, E.addDays(today, -1)), "invalid_today");
  await rejects("…and a pick past today + 6 too", () => S.flexPick(FLEX, today, E.addDays(today, 7), "own"), "invalid_today");
  await rejects("an option id that isn't offered → option_gone", () => S.flexPick(FLEX, today, today, "session:1999-01-01"), "option_gone");
  const pick = opt.options.find((o) => o.id === "own");
  const picked = await S.flexPick(FLEX, today, today, pick.id);
  check("pick → a flex_pick proposal from the user, applied at once (undo window)", [picked.proposal.kind, picked.proposal.source, picked.proposal.status, Boolean(picked.proposal.undo_until)], ["flex_pick", "user", "applied", true]);
  check("…returns today's served day, now your own run", [picked.days.find((d) => d.local_date === today)?.title, picked.days.find((d) => d.local_date === today)?.spec.own_run], ["Your own run", true]);
  const after = await S.getFlexOptions(FLEX, today, today);
  // Only the plan's own day keeps its place (first, recommended): the other sessions are listed by the
  // dates they sit on AFTER the pick, and one the pick dropped or re-sized (a recovery run carrying
  // easy miles) changes its id, so the rest of the order is not the list from before (it differed on
  // a Monday, Dec 5 2026).
  check("after a pick: it's marked current, the plan's day stays first and recommended, auto (last: today is locked) puts it back, the list unchanged unless the pick dropped a run", afterOwnPick(opt, pick, after), afterOwnPickOk(before.day));
  check("each option carries its minutes", after.options.every((o) => typeof o.minutes === "number" && (o.day.kind === "walk" ? o.minutes === 0 : o.minutes > 0)), true);
  const undone = await S.undoProposal(FLEX, picked.proposal.id, today);
  const restored = await dayRow(FLEX, today);
  check("undo restores today's day", [undone.proposal.status, restored.day.title, restored.day.kind], ["undone", before.day.title, before.day.kind]);
  await C.setUserAiMode(FLEX, "apple", ADMIN);
  const opt2 = await S.getFlexOptions(FLEX, today, today);
  const prop = await callCtl(Ctl.flexPropose, FLEX, { body: { today, date: today, option_id: opt2.options[0].id, source: "apple" } });
  check("POST /flex/propose (apple) → pending flex_pick; the plan unchanged", [prop.status, prop.body?.proposal?.kind, prop.body?.proposal?.status, prop.body?.proposal?.source, (await dayRow(FLEX, today)).version], [201, "flex_pick", "pending", "apple", restored.version]);
  const wrongSrc = await callCtl(Ctl.flexPropose, FLEX, { body: { today, date: today, option_id: opt2.options[0].id, source: "anthropic" } });
  check("…source must match the runner's AI mode", [wrongSrc.status, wrongSrc.body?.error], [403, "ai_mode_mismatch"]);
  await S.declineProposal(FLEX, prop.body.proposal.id, today);

  console.log("\n— the same pick on every weekday (the check must not depend on the day it runs)");
  for (const [i, id] of WEEK.entries()) {
    const day = E.addDays(today, i);
    await S.putProfile(id, PROFILE, day);
    await seedRun(id, day);
    await S.createPlan(id, { goals: GOALS, runs_per_week: 7, difficulty: 3, walk_mode: "built_in", schedule_mode: "flexible" }, day);
    const planDay = (await dayRow(id, day)).day;
    const o0 = await S.getFlexOptions(id, day, day);
    const own = o0.options.find((o) => o.id === "own");
    const forModel = JSON.stringify(await A.dayOptionsForModel(id, day, day));
    check(`${E.weekdayName(day)}: day_options reaches the coach whole (same options, under the tool result limit)`, [JSON.parse(forModel).options.map((o) => o.id).join(","), forModel.length < A.MAX_TOOL_RESULT_CHARS], [o0.options.map((o) => o.id).join(","), true]);
    console.log(`      (${forModel.length} chars; ${JSON.stringify(o0).length} with every moved day in full)`);
    await S.flexPick(id, day, day, "own");
    const o1 = await S.getFlexOptions(id, day, day);
    check(`${E.weekdayName(day)} (${planDay.title}): own run picked → the plan's day stays first, recommended and what auto restores`, afterOwnPick(o0, own, o1), afterOwnPickOk(planDay));
    const back = await S.flexPick(id, day, day, "auto");
    const restored = back.days.find((d) => d.local_date === day);
    check("…and picking auto puts it back, unlocked", [restored?.title, restored?.kind, Boolean(restored?.flex_locked)], [planDay.title, planDay.kind, false]);
  }

  console.log("\n— plan ahead + locks (§9): a pick two days out locks that day");
  {
    const D2 = E.addDays(today, 2);
    const o1 = await S.getFlexOptions(FLEX, today, D2);
    check("options for today + 2: served, one recommended, no auto (not locked yet), every day locked", [o1.date, o1.options.filter((o) => o.recommended).length, o1.options.some((o) => o.id === "auto"), o1.options.every((o) => o.day.flex_locked === true)], [D2, 1, false, true]);
    const choice = o1.options.find((o) => o.kind === "session" && !o.current && o.changes.length) ?? o1.options.find((o) => !o.current) ?? o1.options[0];
    const p1 = await S.flexPick(FLEX, today, D2, choice.id);
    const servedD2 = p1.days.find((d) => d.local_date === D2);
    const movedDates = p1.proposal.changes.map((c) => c.local_date).filter((d) => d !== D2);
    const servedRange = await S.getDays(FLEX, today, E.addDays(today, 13), today);
    check("pick → applied, the picked day stored + served with flex_locked, moved days not locked", [p1.proposal.status, (await dayRow(FLEX, D2)).day.flex_locked, servedD2?.flex_locked ?? servedRange.find((d) => d.local_date === D2)?.flex_locked, servedRange.filter((d) => movedDates.includes(d.local_date) && d.flex_locked).length], ["applied", true, true, 0]);
    const lockedVersion = (await dayRow(FLEX, D2)).version;
    const others = [today, E.addDays(today, 1), E.addDays(today, 3)].filter((d) => E.weekStart(d) === E.weekStart(D2));
    let touched = 0;
    for (const d of others) for (const o of (await S.getFlexOptions(FLEX, today, d)).options) if (o.changes.some((c) => c.local_date === D2) || o.id === "auto") touched++;
    check("options on the other dates of that week never move the locked day (or offer auto)", touched, 0);
    const o2 = await S.getFlexOptions(FLEX, today, D2);
    const auto = o2.options.find((o) => o.id === "auto");
    check("options for the locked day: auto offered (kind auto, 'Let the plan decide', unlocked)", [auto?.kind, auto?.label, auto?.day.flex_locked], ["auto", "Let the plan decide", false]);
    const p2 = await S.flexPick(FLEX, today, D2, "auto");
    check("picking auto unlocks the day", [(await dayRow(FLEX, D2)).day.flex_locked, (await S.getFlexOptions(FLEX, today, D2)).options.some((o) => o.id === "auto")], [false, false]);
    check("…the lock was untouched until then", lockedVersion < (await dayRow(FLEX, D2)).version, true);
    await S.undoProposal(FLEX, p2.proposal.id, today);
    check("undoing auto restores the lock", (await dayRow(FLEX, D2)).day.flex_locked, true);
  }

  console.log("\n— patterns and day notes (written only by these calls)");
  const p1 = await S.addPattern(FLEX, today, { weekday: 3, kind: "busy", note: "Thursday nights" });
  check("POST /patterns → saved, user source, id", [p1.patterns.length, p1.patterns[0].weekday, p1.patterns[0].kind, p1.patterns[0].note, p1.patterns[0].source, /^p_[0-9a-f]+$/.test(p1.patterns[0].id)], [1, 3, "busy", "Thursday nights", "user", true]);
  await rejects("same weekday + kind → pattern_exists", () => S.addPattern(FLEX, today, { weekday: 3, kind: "busy" }), "pattern_exists");
  await rejects("note over 120 chars → invalid_pattern", () => S.addPattern(FLEX, today, { weekday: 2, kind: "rest", note: "x".repeat(121) }), "invalid_pattern");
  const served = (await S.getCurrent(FLEX, today)).plan;
  check("served plan shows the pattern", served.patterns.map((p) => [p.weekday, p.kind]), [[3, "busy"]]);
  const thursdayOpt = await S.getFlexOptions(FLEX, today, today);
  const thu = E.weekdayIndex(today) <= 3 ? E.addDays(E.weekStart(today), 3) : null;
  if (thu && thu !== today) check("options now keep Thursday easy and ≤ 30 min", thursdayOpt.options.every((o) => { const c = o.changes.find((x) => x.local_date === thu); return !c || (!c.after.is_hard && c.after.kind !== "long"); }), true);
  const p2 = await S.deletePattern(FLEX, today, p1.patterns[0].id);
  check("DELETE /patterns/:id", p2.patterns, []);
  await rejects("delete it again → pattern_not_found", () => S.deletePattern(FLEX, today, p1.patterns[0].id), "pattern_not_found");
  const n1 = await S.addDayNote(FLEX, today, { local_date: E.addDays(today, 5), kind: "rest", note: "Travelling" });
  check("POST /day-notes", n1.day_notes, [{ local_date: E.addDays(today, 5), kind: "rest", note: "Travelling" }]);
  await rejects("a day note past +60 days → invalid_day_note", () => S.addDayNote(FLEX, today, { local_date: E.addDays(today, 61), kind: "rest" }), "invalid_day_note");
  const n2 = await S.deleteDayNote(FLEX, today, E.addDays(today, 5));
  check("DELETE /day-notes/:local_date", n2.day_notes, []);

  console.log("\n— grade upload: segments_override + audibles");
  const td = (await S.getDays(FLEX, today, today, today))[0];
  const g1 = await S.submitGrade(FLEX, { local_date: today, actual_distance_mi: 1, segments_override: [{ kind: "steady", distance_mi: 1, target_pace_s: 660, pace_low_s: 630, pace_high_s: 690 }], audibles: [{ kind: "cut_short", at_s: 600 }] }, today);
  const gi = (await db.query(`SELECT g.inputs FROM run_plan_grades g JOIN run_plans p ON p.plan_id = g.plan_id WHERE p.user_id = $1 AND g.local_date = $2::date`, [FLEX, today]))[0].inputs;
  check("valid override (cut short to 1 mi): graded against it (completion 100), stored with the audibles", [g1.grade.completion, gi.segments_override?.length, gi.audibles?.[0]?.kind, gi.planned_mi, gi.override_rejected ?? null], [100, 1, "cut_short", 1, null]);
  const g2 = await S.submitGrade(FLEX, { local_date: today, actual_distance_mi: 1, segments_override: [{ kind: "steady", distance_mi: 29, target_pace_s: 660 }] }, today);
  const gi2 = (await db.query(`SELECT g.inputs FROM run_plan_grades g JOIN run_plans p ON p.plan_id = g.plan_id WHERE p.user_id = $1 AND g.local_date = $2::date`, [FLEX, today]))[0].inputs;
  check("invalid override (29 mi): graded against the stored day, override_rejected = total", [gi2.override_rejected, gi2.planned_mi, g2.grade.completion === E.completionScore(td.distance_mi, 1)], ["total", td.distance_mi, true]);
  // Stats key on each block's `index`; the override is in run order (an added block in the middle).
  await S.submitGrade(FLEX, { local_date: today, actual_distance_mi: 1, segments: [{ index: 0, scored_s: 300, in_band_s: 300 }, { index: 5, scored_s: 60, in_band_s: 0, too_slow_s: 60 }],
    segments_override: [{ index: 0, kind: "steady", distance_mi: 0.5, target_pace_s: 660 }, { index: 5, kind: "steady", distance_mi: 0.25, target_pace_s: 700 }, { index: 1, kind: "steady", distance_mi: 0.25, target_pace_s: 660 }] }, today);
  const gi4 = (await db.query(`SELECT g.inputs FROM run_plan_grades g JOIN run_plans p ON p.plan_id = g.plan_id WHERE p.user_id = $1 AND g.local_date = $2::date`, [FLEX, today]))[0].inputs;
  check("override stats are matched to their block by index, not array position", gi4.segments.map((x) => x.index), [0, 1]);
  const g3 = await S.submitGrade(FLEX, { local_date: today, actual_distance_mi: 1, audibles: [{ kind: "teleport", at_s: 1 }] }, today);
  check("a malformed audibles list never costs the grade", typeof g3.grade.score, "number");

  console.log("\n— Anthropic coach: flexible-plan tools; suggestions returned, never saved");
  savedSpend = (await db.query(`SELECT * FROM coach_spend_monthly WHERE month = $1`, [month]))[0] ?? null;
  await db.query(`DELETE FROM coach_spend_monthly WHERE month = $1`, [month]);
  await S.createPlan(AIU, { goals: GOALS, runs_per_week: 6, difficulty: 3, walk_mode: "built_in", schedule_mode: "flexible" }, today);
  await C.setUserAiMode(AIU, "anthropic", ADMIN);
  process.env.ANTHROPIC_API_KEY = "test-key-not-used";
  await C.setAnthropicConsent(AIU, true);
  const names = A.COACH_TOOLS.map((t) => t.name);
  check("tools include day_options, propose_option, suggest_pattern, suggest_day_note (strict)", ["day_options", "propose_option", "suggest_pattern", "suggest_day_note"].every((n) => names.includes(n)) && A.COACH_TOOLS.every((t) => t.strict === true && t.input_schema.additionalProperties === false), true);
  let turn = 0;
  let optionsSeen = null;
  const requests = [];
  A.setAnthropicClientForTesting({
    messages: {
      async create(params) {
        requests.push(params);
        turn++;
        const usage = { input_tokens: 100, output_tokens: 50, cache_read_input_tokens: 0, cache_creation_input_tokens: 0 };
        if (turn === 1)
          return { id: "f1", type: "message", role: "assistant", model: params.model, stop_reason: "tool_use", usage, content: [{ type: "tool_use", id: "t1", name: "day_options", input: { date: today } }] };
        if (turn === 2) {
          const res = params.messages[params.messages.length - 1].content[0];
          optionsSeen = JSON.parse(res.content);
          const id = optionsSeen.options.find((o) => o.recommended).id;
          return { id: "f2", type: "message", role: "assistant", model: params.model, stop_reason: "tool_use", usage, content: [
            { type: "tool_use", id: "t2", name: "propose_option", input: { date: today, option_id: id, reason: "Fits your week." } },
            { type: "tool_use", id: "t3", name: "suggest_pattern", input: { weekday: 3, kind: "busy", note: "Thursday nights" } },
            { type: "tool_use", id: "t4", name: "suggest_day_note", input: { local_date: E.addDays(today, 4), kind: "rest", note: "Travelling" } },
          ] };
        }
        return { id: "f3", type: "message", role: "assistant", model: params.model, stop_reason: "end_turn", usage, content: [{ type: "text", text: "Suggested today's run." }] };
      },
    },
  });
  const r = await A.runAnthropicCoach(AIU, { today, kind: "chat", message: "What should I do today? I have something every Thursday night." });
  check("system prompt covers day_options and saving patterns", [requests[0].system[0].text.includes("plan today with day_options"), requests[0].system[0].text.includes("suggest_pattern")], [true, true]);
  check("day_options served the computed options to the model", Array.isArray(optionsSeen?.options) && optionsSeen.options.length > 0, true);
  check("propose_option → a PENDING flex_pick from anthropic", r.proposals.map((p) => [p.kind, p.source, p.status]), [["flex_pick", "anthropic", "pending"]]);
  check("suggestions come back in the reply", [r.pattern_suggestions, r.day_note_suggestions], [[{ weekday: 3, kind: "busy", note: "Thursday nights" }], [{ local_date: E.addDays(today, 4), kind: "rest", note: "Travelling" }]]);
  const sch = (await db.query(`SELECT schedule FROM run_plans WHERE user_id = $1 AND status = 'active'`, [AIU]))[0].schedule;
  check("…and nothing was saved", [sch.patterns ?? [], sch.day_notes ?? []], [[], []]);
  A.setAnthropicClientForTesting(null);
}

main()
  .then(async () => {
    if (savedKey === undefined) delete process.env.ANTHROPIC_API_KEY;
    else process.env.ANTHROPIC_API_KEY = savedKey;
    await db.query(`DELETE FROM coach_spend_monthly WHERE month = $1`, [month]);
    if (savedSpend) await db.query(`INSERT INTO coach_spend_monthly (month, spent_usd, calls, warned_low_at, warned_high_at, stopped_at) VALUES ($1, $2, $3, $4, $5, $6)`, [savedSpend.month, savedSpend.spent_usd, savedSpend.calls, savedSpend.warned_low_at, savedSpend.warned_high_at, savedSpend.stopped_at]);
    await cleanup();
    console.log(failures ? `\n${failures} check(s) FAILED` : "\nAll Run Plans flexible-plan checks passed");
    process.exit(failures ? 1 : 0);
  })
  .catch((err) => {
    console.error(err);
    process.exit(1);
  });
