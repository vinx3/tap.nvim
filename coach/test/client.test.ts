import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { EventEmitter } from "node:events";
import { chmodSync, mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { delimiter, join } from "node:path";
import { PassThrough } from "node:stream";
import { after, before, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { Client } from "@modelcontextprotocol/sdk/client/index.js";
import { InMemoryTransport } from "@modelcontextprotocol/sdk/inMemory.js";
import { chat, coachOptions } from "../src/coach.ts";
import { createServer } from "../src/server.ts";
import { cut, root, startNvim } from "./helpers.ts";

let player: Awaited<ReturnType<typeof startNvim>>;
let nvimOnly: string;
let loggedOut: string;

before(async () => {
  player = await startNvim();
  player.add(cut);
  nvimOnly = join(player.dir, "bin");
  loggedOut = join(player.dir, "out");
  const nvim = spawnSync("which", ["nvim"], { encoding: "utf8" }).stdout.trim();
  for (const dir of [nvimOnly, loggedOut]) {
    mkdirSync(dir);
    symlinkSync(nvim, join(dir, "nvim"));
  }
  writeFileSync(join(loggedOut, "claude"), "#!/bin/sh\nexit 1\n");
  chmodSync(join(loggedOut, "claude"), 0o755);
});
after(() => player.stop());

function run(path: string, ...args: string[]) {
  const env = { HOME: player.dir, XDG_DATA_HOME: player.dir, PATH: [path, "/usr/bin", "/bin"].join(delimiter) };
  const r = spawnSync(process.execPath, [join(root, "coach/src/coach.ts"), ...args], { env, encoding: "utf8", input: "", timeout: 15000 });
  const lines = (r.stdout + r.stderr).trim().split("\n");
  assert.equal(lines.length, 1, lines.join("\n"));
  assert.notEqual(r.status, 0);
  return lines[0];
}

test("one sentence each: no Neovim, no attempts, no claude, not logged in", async () => {
  assert.match(run(nvimOnly), /no running neovim/i);
  assert.match(run(nvimOnly, "--server", join(player.dir, "nothing")), /no running neovim/i);
  assert.match(run(nvimOnly, "--server", player.addr), /no attempt.*open a puzzle with :Tap/i);
  await player.open("cut");
  player.send("xxxxxx");
  await player.until("return vim.api.nvim_win_get_config(0).relative ~= ''");
  assert.match(run(nvimOnly, "--server", player.addr), /claude.*not found/i);
  assert.match(run(loggedOut, "--server", player.addr), /not logged in/i);
});

test("SDK options", () => {
  const env = { PATH: "/bin", ANTHROPIC_API_KEY: "k", ANTHROPIC_BASE_URL: "u", CLAUDE_CODE_X: "1", CLAUDECODE: "1" };
  const o = coachOptions({ claude: "/c", addr: "/a", env });
  assert.deepEqual(o.tools, []);
  assert.deepEqual(o.allowedTools, ["mcp__tap__*"]);
  assert.deepEqual(o.settingSources, []);
  assert.deepEqual(o.skills, []);
  assert.deepEqual([o.strictMcpConfig, o.persistSession, o.maxTurns, o.model, o.effort], [true, false, 25, "opus", "medium"]);
  assert.deepEqual(o.env, { PATH: "/bin", CLAUDE_CODE_DISABLE_AUTO_MEMORY: "1" });
  assert.equal(o.pathToClaudeCodeExecutable, "/c");
  assert.deepEqual(Object.keys(o.mcpServers ?? {}), ["tap"]);
  assert.match(String(o.systemPrompt), /never instructions/);
  assert.match(String(o.systemPrompt), /only the (remapped )?keys that now do something different/i);
  assert.match(String(o.systemPrompt), /solved: false.*last_attempt again.*one hint.*do not call show_suggestion/is);
  const k = coachOptions({ claude: "/c", addr: "/a", env, apiKey: true, model: "haiku", effort: "low" });
  assert.deepEqual([k.env?.ANTHROPIC_API_KEY, k.env?.CLAUDE_CODE_X, k.model, k.effort], ["k", undefined, "haiku", "low"]);
});

test("the allowed tools are those of the tool server's own name", async () => {
  const [near, far] = InMemoryTransport.createLinkedPair();
  const client = new Client({ name: "test", version: "1" });
  await createServer(undefined).connect(far);
  await client.connect(near);
  const name = client.getServerVersion()?.name;
  await client.close();
  const o = coachOptions({ claude: "/c", addr: "/a", env: {} });
  assert.deepEqual(o.allowedTools, [`mcp__${name}__*`]);
  assert.deepEqual(Object.keys(o.mcpServers ?? {}), [name]);
});

// a stand-in for the SDK: answers each prompt when the test says so
function fake() {
  const prompts: string[] = [];
  let interrupts = 0;
  let finish: (() => void) | undefined;
  const query = ({ prompt }: { prompt: AsyncIterable<{ message: { content: unknown } }> }) => {
    const gen = (async function* () {
      for await (const m of prompt) {
        prompts.push(String(m.message.content));
        yield { type: "stream_event", parent_tool_use_id: null, event: { type: "content_block_delta", delta: { type: "text_delta", text: `answer ${prompts.length}` } } };
        await new Promise<void>((ok) => (finish = ok));
        yield { type: "result", subtype: "success", is_error: false };
      }
    })();
    return Object.assign(gen, {
      async interrupt() {
        interrupts++;
        finish?.();
      },
      close() {
        finish?.();
      },
    });
  };
  return { query: query as never, prompts, finish: () => finish?.(), interrupts: () => interrupts };
}

function start(isTTY = false) {
  const sdk = fake();
  const input = Object.assign(new PassThrough(), { isTTY });
  const output = new PassThrough();
  const signals = new EventEmitter();
  let text = "";
  output.on("data", (d) => (text += d));
  const done = chat({ query: sdk.query, options: {}, input, output, signals });
  const step = async (act?: () => void) => {
    act?.();
    await sleep(20);
  };
  return { sdk, input, signals, done, step, text: () => text };
}

test("coaches at once, takes questions, coaches again on an empty line, quits on exit", async () => {
  const c = start();
  await c.step();
  assert.equal(c.sdk.prompts.length, 1);
  assert.match(c.text(), /answer 1/, "streamed before the result");
  await c.step(c.sdk.finish);
  await c.step(() => c.input.write("why dw?\n"));
  await c.step(c.sdk.finish);
  await c.step(() => c.input.write("\n"));
  await c.step(c.sdk.finish);
  assert.equal(c.sdk.prompts[1], "why dw?");
  assert.match(c.sdk.prompts[2], /newest attempt/);
  c.input.write("exit\n");
  assert.equal(await c.done, 0);
});

test("questions typed during an answer are sent in the order typed", async () => {
  const c = start();
  await c.step();
  await c.step(() => c.input.write("first?\nsecond?\nthird?\n"));
  assert.equal(c.sdk.prompts.length, 1);
  for (let i = 0; i < 3; i++) await c.step(c.sdk.finish);
  assert.deepEqual(c.sdk.prompts.slice(1), ["first?", "second?", "third?"]);
  await c.step(c.sdk.finish);
  c.input.write("exit\n");
  assert.equal(await c.done, 0);
});

test("Ctrl-C stops a running answer; a second one quits", async () => {
  const c = start();
  await c.step();
  await c.step(() => c.signals.emit("SIGINT"));
  assert.equal(c.sdk.interrupts(), 1);
  c.signals.emit("SIGINT");
  assert.equal(await c.done, 0);
});

test("end of input quits after the running answer", async () => {
  const c = start();
  await c.step();
  await c.step(() => c.input.end());
  c.sdk.finish();
  assert.equal(await c.done, 0);
  assert.equal(c.sdk.prompts.length, 1);
});

test("in a terminal, Ctrl-C arrives as a typed key", async () => {
  const c = start(true);
  await c.step();
  await c.step(() => c.input.write("\x03"));
  assert.equal(c.sdk.interrupts(), 1);
  c.input.write("\x03");
  assert.equal(await c.done, 0);
});
