// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Fin. Additional terms under GPL section 7 apply: see LICENSE-ADDITIONAL-TERMS.

// What a browser run could leave in the real home: names and mtimes under ~/Library/{Preferences, Preferences/ByHost,
// LaunchAgents, Application Support, Caches} (top level) and `defaults domains`. `settle` diffs, puts back what the run
// made and returns a report; any entry that can't be put back exactly is a STOP line.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";

const lib = path.join(os.homedir(), "Library");
const prefs = path.join(lib, "Preferences");
const watched = [
  "Preferences",
  "Preferences/ByHost",
  "LaunchAgents",
  "Application Support",
  "Caches",
].map((d) => path.join(lib, d));

function entries() {
  const out = new Map();
  for (const dir of watched) {
    for (const name of fs.readdirSync(dir)) {
      try {
        const s = fs.lstatSync(path.join(dir, name));
        out.set(path.join(dir, name), `${s.mtimeMs}/${s.size}`);
      } catch {}
    }
  }
  return out;
}
const domains = () =>
  new Set(
    execFileSync("defaults", ["domains"]).toString().trim().split(/,\s*/),
  );

/// `tokens`: lowercase name parts that mark an entry as the browser's (vendor, product, updater)
export function snapshot(backup, tokens) {
  fs.rmSync(backup, { recursive: true, force: true });
  fs.mkdirSync(backup, { recursive: true });
  for (const f of fs.readdirSync(prefs))
    if (f.endsWith(".plist"))
      try {
        fs.copyFileSync(path.join(prefs, f), path.join(backup, f));
      } catch (e) {
        // another app's plist removed between the listing and the copy
        if (e.code !== "ENOENT") throw e;
      }
  return { entries: entries(), domains: domains(), backup, tokens };
}

export function settle(before) {
  const report = [];
  const ours = (name) =>
    before.tokens.some((t) => name.toLowerCase().includes(t));
  const after = entries();
  const changed = [...after]
    .filter(([p, sig]) => before.entries.get(p) !== sig)
    .map(([p]) => p);
  const gone = [...before.entries.keys()].filter((p) => !after.has(p));
  for (const p of gone)
    report.push(`${ours(p) ? "STOP" : "other"} removed ${p}`);
  for (const p of changed) {
    const name = path.basename(p);
    const dir = path.dirname(p);
    const fresh = !before.entries.has(p);
    if (!ours(name)) {
      report.push(`other ${fresh ? "new" : "changed"} ${p}`);
      continue;
    }
    if (dir === prefs && name.endsWith(".plist")) {
      const domain = name.slice(0, -".plist".length);
      if (fresh) {
        try {
          execFileSync("defaults", ["delete", domain], { stdio: "ignore" });
        } catch {}
        fs.rmSync(p, { force: true });
        report.push(`deleted ${p}`);
      } else {
        execFileSync("defaults", [
          "import",
          domain,
          path.join(before.backup, name),
        ]);
        report.push(`restored ${p}`);
      }
    } else if (fresh && dir !== path.join(lib, "LaunchAgents")) {
      fs.rmSync(p, { recursive: true, force: true });
      report.push(`deleted ${p}`);
    } else {
      report.push(`STOP ${fresh ? "new" : "changed"} ${p}`);
    }
  }
  for (const d of domains()) {
    if (before.domains.has(d)) continue;
    if (!ours(d)) {
      report.push(`other new domain ${d}`);
      continue;
    }
    try {
      execFileSync("defaults", ["delete", d], { stdio: "ignore" });
    } catch {}
    report.push(`deleted domain ${d}`);
  }
  const left = report.filter(
    (l) =>
      !l.startsWith("other") &&
      !l.startsWith("deleted") &&
      !l.startsWith("restored"),
  );
  report.push(
    left.length
      ? `left behind: ${left.length} that can't be put back`
      : "left behind: nothing",
  );
  return report;
}
