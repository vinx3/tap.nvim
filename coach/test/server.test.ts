import assert from "node:assert/strict";
import { mkdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { StdioClientTransport } from "@modelcontextprotocol/sdk/client/stdio.js";
import { cut, root, startNvim } from "./helpers.ts";

let player: Awaited<ReturnType<typeof startNvim>>;
const client = new Client({ name: "test", version: "0" });

before(async () => {
  player = await startNvim();
  player.add(cut);
  await client.connect(
    new StdioClientTransport({ command: process.execPath, args: [join(root, "coach/src/server.ts"), "--server", player.addr] }),
  );
});
after(async () => {
  await client.close();
  player.stop();
});

async function call(name: string, args: Record<string, unknown> = {}) {
  const r = (await client.callTool({ name, arguments: args })) as { isError?: boolean; content: { text: string }[] };
  return { error: !!r.isError, text: r.content[0].text };
}

const floats = () =>
  player.lua(`local out = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(w).relative ~= '' then
        table.insert(out, table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), '\\n'))
      end
    end
    return out`);
const show = (keys: string) => call("show_suggestion", { keys, explanation: "Delete the whole word." });

test("three tools", async () => {
  const { tools } = await client.listTools();
  assert.deepEqual(tools.map((t) => t.name).sort(), ["last_attempt", "show_suggestion", "try_keys"]);
});

test("no attempt is a clear error", async () => {
  const r = await call("last_attempt");
  assert.equal(r.error, true);
  assert.match(r.text, /no attempt/i);
});

test("last_attempt describes the newest solve", async () => {
  await player.open("cut");
  player.send("xxxxxx");
  await player.until("return vim.api.nvim_win_get_config(0).relative ~= ''");
  player.send("q");
  await player.until("return require('tap.session').current == nil");
  const r = await call("last_attempt");
  assert.equal(r.error, false, r.text);
  const a = JSON.parse(r.text);
  assert.deepEqual(
    [a.title, a.prompt, a.start, a.target, a.cursor, a.keys, a.count, a.best.count, a.remapped_keys],
    ["Cut", cut.prompt, cut.start, cut.target, cut.cursor, "xxxxxx", 6, 6, []],
  );
  assert.equal(typeof a.seconds, "number");
});

test("try_keys", async () => {
  assert.deepEqual(JSON.parse((await call("try_keys", { keys: "dw" })).text), { solved: true, count: 2 });
  assert.deepEqual(JSON.parse((await call("try_keys", { keys: "x" })).text), {
    solved: false,
    count: 1,
    text: "ello world",
    mode: "n",
  });
});

test("show_suggestion refuses wrong, longer and equal-length keys", async () => {
  for (const [keys, why] of [
    ["x", /do not solve/],
    ["xxxxxxi<Esc>", /not fewer/],
    ["xxxxxx", /not fewer/],
  ] as const) {
    const r = await show(keys);
    assert.equal(r.error, true, keys);
    assert.match(r.text, why, keys);
    assert.deepEqual(floats(), [], keys);
  }
});

test("show_suggestion refuses a busy player", async () => {
  await player.open("cut");
  let r = await show("dw");
  assert.match(r.text, /busy/, "unsolved puzzle");
  assert.deepEqual(floats(), []);
  player.lua("vim.cmd('Tap quit')");
  for (const [keys, mode] of [
    ["i", "i"],
    ["v", "v"],
    ["d", "no"],
    ["q:", "n"],
  ] as const) {
    player.send(keys);
    r = await show("dw");
    assert.equal(r.error, true, mode);
    assert.match(r.text, /busy/, mode);
    player.send(keys === "q:" ? ":q<CR>" : "<Esc>");
    await player.until("return vim.api.nvim_get_mode().mode == 'n' and vim.fn.getcmdwintype() == ''").catch((e) => {
      throw new Error(`${mode} ${player.expr("mode(1) . '|' . getcmdwintype()")}: ${e.message}`);
    });
    assert.deepEqual(floats(), [], mode);
  }
});

test("show_suggestion opens a float that q closes", async () => {
  const r = await show("dw");
  assert.equal(r.error, false, r.text);
  const [text] = floats();
  for (const part of ["your keys: 6", "suggested: 2", "dw", "Delete the whole word."]) assert.ok(text.includes(part), part);
  player.send("q");
  await player.until("return #vim.api.nvim_list_wins() == 1");
});

test("raw control characters are refused before any replay", async () => {
  for (const keys of ["dw\n", "d\tw", "dw\u001b", "dw\r", "\u0003"]) {
    for (const r of [await call("try_keys", { keys }), await show(keys)]) {
      assert.equal(r.error, true, JSON.stringify(keys));
      assert.match(r.text, /control character.*<CR>/, JSON.stringify(keys));
    }
  }
  assert.deepEqual(floats(), []);
});

test("<C-c> is refused by both tools", async () => {
  for (const r of [await call("try_keys", { keys: "dw<C-c>" }), await show("dw<c-c>")]) {
    assert.equal(r.error, true);
    assert.match(r.text, /use <Esc>/);
  }
  assert.deepEqual(floats(), []);
});

async function solve(keys: string) {
  await player.open("cut");
  player.send(keys);
  await player.until("return require('tap.session').current.float_win ~= nil");
  player.send("q");
  await player.until("return require('tap.session').current == nil");
}

test("the float names the puzzle", async () => {
  await call("last_attempt");
  assert.equal((await show("dw")).error, false);
  assert.ok(floats()[0].includes("puzzle: Cut"), floats()[0]);
  player.send("q");
  await player.until("return #vim.api.nvim_list_wins() == 1");
});

test("show_suggestion refuses after a newer attempt", async () => {
  await call("last_attempt");
  await sleep(10);
  await solve("xxxxxx");
  const r = await show("dw");
  assert.match(r.text, /newer attempt/);
  assert.deepEqual(floats(), []);
});

test("show_suggestion refuses after the puzzle changed", async () => {
  await call("last_attempt");
  player.add({ ...cut, start: "howdy world" });
  const r = await show("dw");
  player.add(cut);
  assert.match(r.text, /puzzle changed/);
  assert.deepEqual(floats(), []);
});

const two = { id: "two", title: "Two", prompt: "Keep the last word.", start: "one two three", target: "three", cursor: { line: 0, col: 0 } };

async function openTwo() {
  player.add(two);
  await player.open("two");
  player.send("x");
  await player.until("return #require('tap.session').current.keys == 1");
}

test("last_attempt gives the open unsolved puzzle, not the older solve", async () => {
  await openTwo();
  const a = JSON.parse((await call("last_attempt")).text);
  assert.deepEqual(
    [a.title, a.start, a.keys, a.count, a.solved, a.text, a.cursor_now, a.mode],
    ["Two", two.start, "x", 1, false, "ne two three", { line: 0, col: 0 }, "n"],
  );
});

test("show_suggestion with a puzzle unsolved refuses keys that do not solve it", async () => {
  await call("last_attempt");
  const r = await show("dw");
  assert.match(r.text, /do not solve/);
  assert.deepEqual(floats(), []);
});

test("show_suggestion with a puzzle unsolved needs only keys that solve, beside the coach's split", async () => {
  mkdirSync(join(player.dir, "coach/node_modules"), { recursive: true });
  mkdirSync(join(player.dir, "coach/src"), { recursive: true });
  writeFileSync(join(player.dir, "coach/src/coach.ts"), "sleep 30\n");
  player.lua(`local c = require('tap.coach') c.dir, c.node = '${player.dir}/coach', 'sh'`);
  player.expr("execute('Tap coach')");
  player.send("i");
  await player.until("return vim.api.nvim_get_mode().mode == 't'");
  await call("last_attempt");
  const r = await show("dwdw");
  assert.equal(r.text, "Shown in Neovim: 4 keys from the puzzle's start.");
  assert.ok(floats()[0].includes("your keys: 1 so far"), floats()[0]);
  player.send("<C-\\><C-n>");
  player.expr("execute('close!')");
  await player.until("return #vim.api.nvim_tabpage_list_wins(0) == 3");
});

test("last_attempt gives the solve once the open puzzle is solved", async () => {
  await openTwo();
  player.expr("execute('Tap retry')");
  player.send("d2w");
  await player.until("return require('tap.session').current.float_win ~= nil");
  const a = JSON.parse((await call("last_attempt")).text);
  assert.deepEqual([a.title, a.keys, a.count, a.solved, a.text], ["Two", "d2w", 3, true, undefined]);
  player.send("q");
  await player.until("return require('tap.session').current == nil");
  await solve("xxxxxx");
});

test("a puzzle that is gone is a clear error", async () => {
  rmSync(join(player.puzzles, "cut.json"));
  const r = await call("last_attempt");
  assert.equal(r.error, true);
  assert.match(r.text, /cut.*(gone|no longer)/i);
});
