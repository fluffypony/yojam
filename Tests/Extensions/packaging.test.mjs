import assert from "node:assert/strict";
import { cpSync, mkdtempSync, readdirSync, rmSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

test("the build never uses the signed Firefox package's name", () => {
  const directory = mkdtempSync("/tmp/yojam-packaging-");
  try {
    cpSync(fileURLToPath(new URL("../../Extensions", import.meta.url)), directory, {
      recursive: true,
      filter: source => !source.endsWith("/dist"),
    });
    const result = spawnSync("/bin/bash", [`${directory}/build.sh`], { encoding: "utf8" });
    assert.equal(result.status, 0, result.stderr);
    const packages = readdirSync(`${directory}/dist`).filter(name => /\.(zip|xpi)$/.test(name));
    assert.deepEqual(packages.sort(), ["yojam-chrome.zip", "yojam-firefox-unsigned.xpi"]);
  } finally {
    rmSync(directory, { recursive: true, force: true });
  }
});
