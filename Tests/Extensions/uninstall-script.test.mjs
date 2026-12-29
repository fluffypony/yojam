import assert from "node:assert/strict";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const script = fileURLToPath(new URL("../../scripts/uninstall.sh", import.meta.url));

// Runs the script against a throwaway HOME. The system tools that ignore HOME
// are replaced by stubs that only record their arguments.
function uninstall(...args) {
  const home = mkdtempSync("/tmp/yojam-uninstall-");
  try {
    const calls = join(home, "calls");
    writeFileSync(calls, "");
    for (const tool of ["defaults", "launchctl", "sfltool"]) {
      writeFileSync(join(home, tool), `#!/bin/sh\necho "${tool} $*" >> "${calls}"\n`);
      chmodSync(join(home, tool), 0o755);
    }
    const files = {
      agent: "Library/LaunchAgents/org.yojam.cleanup.plist",
      helper: "Library/Application Support/Yojam/yojam-uninstall-monitor",
      strikes: "Library/Application Support/Yojam/.cleanup-strikes",
      config: "Library/Application Support/Yojam/config.json",
    };
    for (const path of Object.values(files)) {
      mkdirSync(join(home, path, ".."), { recursive: true });
      writeFileSync(join(home, path), "x");
    }
    const result = spawnSync("/bin/bash", [script, ...args], {
      encoding: "utf8",
      env: { HOME: home, PATH: `${home}:/usr/bin:/bin` },
    });
    assert.equal(result.status, 0, result.stderr);
    return {
      calls: readFileSync(calls, "utf8"),
      kept: Object.keys(files).filter(name => existsSync(join(home, files[name]))),
    };
  } finally {
    rmSync(home, { recursive: true, force: true });
  }
}

test("uninstall keeps settings but forgets the native host registration", () => {
  const run = uninstall();
  assert.ok(run.kept.includes("config"));
  assert.match(run.calls, /^defaults delete com\.yojam\.app lastNativeMessagingRegistrationKey$/m);
});

test("uninstall removes the self-cleanup agent in both modes", () => {
  for (const args of [[], ["--all"]]) {
    const run = uninstall(...args);
    assert.match(run.calls, /^launchctl bootout gui\/\d+\/org\.yojam\.cleanup$/m);
    for (const name of ["agent", "helper", "strikes"]) assert.ok(!run.kept.includes(name), name);
  }
});
