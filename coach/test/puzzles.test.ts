// the bundled puzzles keep their limits, and both reference solutions of each still solve it
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, readdirSync, readFileSync, realpathSync } from "node:fs";
import { join } from "node:path";
import { describe, test } from "node:test";
import { replay } from "../src/server.ts";

const root = join(import.meta.dirname, "../..");
const nvim = realpathSync(execFileSync("which", ["nvim"], { encoding: "utf8" }).trim());
// two-space indents, as the targets have them
const options = { expandtab: true, shiftwidth: 2, tabstop: 2 };

type Solution = { skill: string; slow: string; short: string };
const file = join(root, "tests/solutions.json");
const solutions: Record<string, Solution> = existsSync(file) ? JSON.parse(readFileSync(file, "utf8")) : {};
const ids = readdirSync(join(root, "puzzles"))
  .filter((name) => name.endsWith(".json"))
  .map((name) => name.slice(0, -5))
  .sort();

test("puzzles/ and tests/solutions.json have the same ids", () => {
  assert.ok(ids.length > 0, "puzzles/ is empty");
  assert.deepEqual(ids, Object.keys(solutions).sort());
});

describe("puzzles", { concurrency: 4 }, () => {
  for (const id of ids) {
    test(id, async () => {
      const puzzle = JSON.parse(readFileSync(join(root, "puzzles", `${id}.json`), "utf8"));
      assert.equal(puzzle.id, id, `${id}: id differs from file name`);
      assert.equal(puzzle.source, undefined, `${id}: has a source`);
      for (const field of ["start", "target"]) {
        const lines: string[] = puzzle[field].replace(/\n$/, "").split("\n");
        assert.ok(lines.length <= 16, `${id}: ${field} has over 16 lines`);
        for (const line of lines) {
          assert.ok(line.length <= 56, `${id}: ${field} has a line over 56 characters`);
          assert.match(line, /^[ -~]*$/, `${id}: ${field} has a tab or is not ASCII`);
          assert.ok(!line.endsWith(" "), `${id}: ${field} has a trailing space`);
        }
      }
      const words = puzzle.title.trim().split(/\s+/).length;
      assert.ok(words >= 2 && words <= 5 && /^[A-Z][ -~]*$/.test(puzzle.title), `${id}: bad title`);
      const sentences = `${puzzle.prompt} `.split(/[.!?]\s/).length - 1;
      assert.ok(puzzle.prompt.length <= 200 && /^[ -~]*[.!?]$/.test(puzzle.prompt), `${id}: bad prompt`);
      assert.ok(sentences >= 1 && sentences <= 2, `${id}: prompt must be 1 or 2 sentences`);

      const solution = solutions[id];
      assert.ok(solution?.skill, `${id}: no solution with a skill`);
      const counts: number[] = [];
      for (const kind of ["slow", "short"] as const) {
        const keys = solution[kind];
        // remapped in the player's config; the letters s, S, H, L and a leader cannot be told from text here
        assert.doesNotMatch(keys, /<c-[cshjkl]>|<leader>|:!/i, `${id}: ${kind} uses a remapped key`);
        const result = await replay({ progpath: nvim, puzzle, keys, options });
        assert.ok(result.solved, `${id}: ${kind} does not solve it (${result.mode}): ${JSON.stringify(result.text)}`);
        counts.push(result.count);
      }
      const [slow, short] = counts;
      assert.ok(short * 10 <= slow * 7, `${id}: short is ${short} keys, over 70 percent of slow's ${slow}`);
      console.log(`count ${id} ${slow} ${short}`);
    });
  }
});
