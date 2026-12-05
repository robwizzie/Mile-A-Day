// The phone remote's live preview runs a copy of the desk counter's code
// (website/public/desk/py/mad). It must match desk/firmware/mad exactly, or
// the preview would show something the boxes don't. Fix: desk/sync-preview.sh
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const src = path.join(root, "desk/firmware/mad");
const dst = path.join(root, "website/public/desk/py/mad");
let bad = 0;
for (const f of fs.readdirSync(src).filter((f) => f.endsWith(".py") && f !== "main.py")) {
  const a = fs.readFileSync(path.join(src, f));
  const b = fs.existsSync(path.join(dst, f)) ? fs.readFileSync(path.join(dst, f)) : null;
  if (!b || !a.equals(b)) {
    console.log(`FAIL  ${f} differs (run desk/sync-preview.sh)`);
    bad++;
  }
}
// The boards' Python can't slice a tuple with a step (x[::2] raises
// NotImplementedError and the box shows its crash screen): index instead.
for (const f of fs.readdirSync(src).filter((f) => f.endsWith(".py"))) {
  fs.readFileSync(path.join(src, f), "utf8").split("\n").forEach((line, i) => {
    if (/\[[^\[\]:'"]*:[^\[\]:'"]*:[^\[\]'"]*\]/.test(line.replace(/#.*$/, ""))) {
      console.log(`FAIL  ${f}:${i + 1} slices with a step (not supported on the board for tuples)`);
      bad++;
    }
  });
}
// The laundry plug script the remote hands out must be the one in desk/laundry.
{
  const a = fs.readFileSync(path.join(root, "desk/laundry/mad-laundry.js"));
  const p = path.join(root, "website/public/desk/laundry/mad-laundry.js");
  if (!fs.existsSync(p) || !a.equals(fs.readFileSync(p))) {
    console.log("FAIL  mad-laundry.js differs (run desk/sync-preview.sh)");
    bad++;
  }
}
console.log(bad ? `desk-preview-check: ${bad} FAILED` : "desk-preview-check: all assertions passed");
process.exit(bad ? 1 : 0);
