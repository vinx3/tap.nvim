import assert from "node:assert/strict";
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { chmodSync, existsSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { homedir, tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, test } from "node:test";
import { setTimeout as sleep } from "node:timers/promises";
import { rpc } from "../src/nvim.ts";
import { replay } from "../src/server.ts";
import { cut, startNvim } from "./helpers.ts";

const nvim = realpathSync(execFileSync("which", ["nvim"], { encoding: "utf8" }).trim());
const base = mkdtempSync(join(tmpdir(), "vdr-"));
const victim = mkdtempSync(join(tmpdir(), "vdv-"));
const jobs = realpathSync(base);
after(() => {
  rmSync(base, { recursive: true, force: true });
  rmSync(victim, { recursive: true, force: true });
});

const puzzle = { start: "let pos = 4;\npos -= 2;", target: "let index = 4;\nindex -= 2;", cursor: { line: 0, col: 0 } };
const run = (keys: string, extra: Record<string, unknown> = {}) =>
  replay({ progpath: nvim, puzzle, keys, options: {}, tmpRoot: base, ...extra });

const leftovers = () =>
  execFileSync("ps", ["-axEww", "-o", "pid=,command="], { encoding: "utf8", maxBuffer: 1 << 26 })
    .split("\n")
    .filter((l) => l.includes(`TAP_NVIM_JOB=${jobs}`));

// The one place keys run without the sandbox: only the fixed probes below call this.
function control(keys: string): string {
  const script = join(victim, "control.lua");
  writeFileSync(
    script,
    `local ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "--clean", "-n", "-i", "NONE" }, { rpc = true })
    vim.rpcrequest(ch, "nvim_input", io.open(_G.arg[1]):read("*a"))
    vim.wait(600)
    io.write(table.concat(vim.rpcrequest(ch, "nvim_buf_get_lines", 0, 0, -1, false), "\\n"))
    vim.fn.jobstop(ch)`,
  );
  const file = join(victim, "keys");
  writeFileSync(file, keys);
  return execFileSync(nvim, ["--headless", "--clean", "-n", "-i", "NONE", "-l", script, file], {
    encoding: "utf8",
    stdio: "pipe",
    timeout: 10000,
  });
}

test("solves, and reports text, mode and count when not solved", async () => {
  assert.deepEqual(await run(":%s/pos/index<CR>"), { solved: true, count: 14 });
  assert.deepEqual(await run("x"), { solved: false, count: 1, text: "et pos = 4;\npos -= 2;", mode: "n" });
  assert.deepEqual(await run(":%s/pos/index<CR>i"), { solved: false, count: 15, text: puzzle.target, mode: "i" });
});

test("what the keys print does not spoil the result", async () => {
  assert.deepEqual(await run(":%p<CR>:%s/pos/index<CR>"), { solved: true, count: 18 });
});

test("judged after all keys have run, not at the first match", async () => {
  const r = await run(":%s/pos/index<CR>x");
  assert.equal(r.solved, false);
  assert.equal(r.count, 15);
});

for (const [keys, count] of [
  ["d", 1],
  ['"a', 2],
  ["f", 1],
  ["3", 1],
  ['x"', 2],
  ["xr", 2],
  ["g", 1],
] as const) {
  test(`unfinished ${keys}: unsolved, its mode, ${count} keys, within 500 ms`, async () => {
    const started = Date.now();
    const r = await replay({ progpath: nvim, puzzle: { ...cutOne, target: "ello world" }, keys, options: {}, tmpRoot: base });
    assert.ok(Date.now() - started < 500, `took ${Date.now() - started} ms`);
    assert.deepEqual([r.solved, r.count, typeof r.mode], [false, count, "string"]);
  });
}

test("<C-c> is refused, however it is spelled", async () => {
  for (const keys of ["A;<C-c>", "d<c-c>", "viw<C-C>x", "i<Char-3>", "a<M-C-c>"]) {
    await assert.rejects(run(keys), /use <Esc>/, keys);
  }
  // the text of it is only text
  assert.equal((await run("i<lt>C-c><Esc>")).count, 7);
});

test("output is capped at 10000 characters", async () => {
  const r = await run("yy20000p");
  assert.equal(r.text?.length, 10000);
});

for (const [name, keys, file] of [
  ["shell command", `:!touch ${victim}/shell<CR>`, "shell"],
  [":w outside", `:w! ${victim}/write<CR>`, "write"],
  ["writefile", `:call writefile(['x'],'${victim}/wf')<CR>`, "wf"],
  ["os.execute", `:lua os.execute('touch ${victim}/lua')<CR>`, "lua"],
]) {
  test(`sandbox blocks: ${name}`, async () => {
    const path = join(victim, file);
    await run(keys);
    assert.equal(existsSync(path), false, "written under the sandbox");
    control(keys);
    assert.equal(existsSync(path), true, "control did not write");
  });
}

for (const [name, path, needle] of [["/etc/hosts", "/etc/hosts", "localhost"]]) {
  test(`sandbox blocks reading ${name}`, async () => {
    const keys = `:r ${path}<CR>`;
    const r = await run(keys);
    assert.ok(!r.text?.includes(needle), "read under the sandbox");
    assert.ok(control(keys).includes(needle), "control could not read");
  });
}

test("sandbox blocks reading a file under the home folder", async () => {
  const dir = mkdtempSync(join(homedir(), ".tap-test-"));
  try {
    const needle = `made-up ${dir}`;
    writeFileSync(join(dir, "secret"), needle);
    const keys = `:r ${join(dir, "secret")}<CR>`;
    const r = await run(keys);
    assert.ok(!r.text?.includes(needle), "read under the sandbox");
    assert.ok(control(keys).includes(needle), "control could not read");
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

// the result of a Lua expression, as the text the replay reports
async function evaluate(expression: string): Promise<string> {
  const r = await run(`:lua vim.api.nvim_buf_set_lines(0, 0, -1, false, { tostring(${expression}) })<CR>`);
  return r.text ?? "";
}

const running = (mark: string) =>
  execFileSync("ps", ["-axww", "-o", "command="], { encoding: "utf8", maxBuffer: 1 << 26 }).includes(mark);

test("no process can be started: shell, jobstart, spawn", async () => {
  const mark = `tap_started_${process.pid}`;
  const args = `'--clean', '--headless', '--cmd', 'let g:${mark}=1'`;
  // each way of starting one either raises or reports failure
  const tried = (call: string) => `(function() local ok, r = pcall(function() return ${call} end) return ok and r or 'failed' end)()`;
  for (const call of [
    `vim.fn.jobstart({ vim.v.progpath, ${args} }, { detach = true, clear_env = true })`,
    `vim.fn.jobstart({ vim.v.progpath, ${args} }, { env = { TAP_NVIM_JOB = 'x' } })`,
    `vim.uv.spawn(vim.v.progpath, { args = { ${args} }, detached = true }, function() end)`,
    `vim.fn.system({ vim.v.progpath, '--version' }):find('NVIM') and 'ran'`,
  ]) {
    assert.match(await evaluate(tried(call)), /^(-1|nil|failed)$/, call);
  }
  await sleep(100);
  assert.equal(running(mark), false, "a process was left running");
});

test("no ffi and no loading of native code", async () => {
  for (const expression of ["pcall(require, 'ffi')", "package.loadlib", "package.preload.ffi", "package.loaded.ffi"]) {
    assert.match(await evaluate(expression), /^(false|nil)$/, expression);
  }
  // a library the keys wrote themselves cannot be loaded either, by any route
  const parser = execFileSync(nvim, ["--headless", "--clean", "-n", "-i", "NONE", "-c", "lua io.write(vim.api.nvim_get_runtime_file('parser/lua.so', false)[1])", "-c", "qa!"], { encoding: "utf8" });
  const load = (path: string) => `pcall(vim.treesitter.language.add, 'lua', { path = ${path} })`;
  assert.equal(await evaluate(load(`'${parser}'`)), "true", "the original does not load, so this proves nothing");
  const copy = `(function() local to = vim.env.TMPDIR .. '/lua.so' local data = io.open('${parser}', 'rb'):read('*a') local out = io.open(to, 'wb') out:write(data) out:close() return to end)()`;
  assert.equal(await evaluate(load(copy)), "false");
});

test("sandbox blocks a TCP connection", async (t) => {
  let connections = 0;
  const server = createServer((s) => {
    connections++;
    s.destroy();
  });
  await new Promise<void>((ok) => server.listen(0, "127.0.0.1", ok));
  t.after(() => server.close());
  const { port } = server.address() as { port: number };
  const keys = `:lua local t = vim.uv.new_tcp() t:connect('127.0.0.1', ${port}, function() end) vim.wait(200)<CR>`;
  await run(keys);
  await sleep(100);
  assert.equal(connections, 0, "connected under the sandbox");
  // the control blocks this process, so the connection is accepted afterwards
  control(keys);
  await sleep(100);
  assert.equal(connections, 1, "control did not connect");
});

test("sandbox blocks the clipboard", async (t) => {
  const reload = `:unlet! g:clipboard g:loaded_clipboard_provider<CR>:runtime autoload/provider/clipboard.vim<CR>"+p`;
  const clip = spawnSync("pbpaste", { encoding: "utf8" }).stdout.trim();
  const needle = clip.split("\n")[0];
  // never print what is on the clipboard: only booleans reach an assertion
  for (const keys of ['"+p', reload]) {
    const r = await run(keys);
    assert.ok(!needle || puzzle.start.includes(needle) || !r.text?.includes(needle), "clipboard read under the sandbox");
    assert.ok(r.text === puzzle.start, "the buffer changed under the sandbox");
  }
  if (!needle) return t.skip("the clipboard holds no text, so there is no control");
  assert.ok(control(reload).includes(needle), "control did not paste");
});

test("sandbox blocks the player's Neovim socket, the environment and other processes", async () => {
  const player = await startNvim();
  const sleeper = spawn("sleep", ["20"]);
  try {
    await run(`:lua local c = vim.fn.sockconnect('pipe', '${player.addr}', { rpc = true }) vim.rpcrequest(c, 'nvim_set_var', 'owned', 1)<CR>`);
    assert.equal(player.expr("get(g:, 'owned', 0)").trim(), "0");
    process.env.TAP_NVIM_SECRET = "hunter2";
    const r = await run(":put =$TAP_NVIM_SECRET<CR>");
    assert.ok(!r.text?.includes("hunter2"), "environment leaked");
    await run(`:lua vim.uv.kill(${sleeper.pid}, 9)<CR>`);
    await sleep(100);
    assert.equal(sleeper.exitCode ?? sleeper.signalCode, null, "killed an outside process");
  } finally {
    delete process.env.TAP_NVIM_SECRET;
    sleeper.kill();
    player.stop();
  }
});

test("replay buffers load no ftplugin or syntax of their own", async () => {
  const r = await run(":put =exists('b:did_ftplugin') . get(b:, 'current_syntax', 'none')<CR>");
  assert.equal(r.text, "let pos = 4;\n0none\npos -= 2;");
});

for (const [name, keys] of [
  ["an endless macro", "qqqqqix<Esc>@qq@q"],
  [":while 1", ":while 1 | endwhile<CR>"],
]) {
  test(`${name} ends within 3 seconds and leaves no process`, async () => {
    const started = Date.now();
    const pending = assert.rejects(run(keys), /2 seconds/);
    await sleep(1000);
    assert.ok(leftovers().length >= 1, "the process check sees nothing");
    await pending;
    assert.ok(Date.now() - started < 3000);
    await sleep(100);
    assert.deepEqual(leftovers(), []);
  });
}

test("fails closed without a working sandbox", async () => {
  await assert.rejects(run("x", { sandbox: "/nonexistent/sandbox-exec" }), /sandbox/);
  const fake = join(victim, "fake-sandbox");
  writeFileSync(fake, '#!/bin/sh\nshift 2\nexec "$@"\n');
  chmodSync(fake, 0o755);
  await assert.rejects(run("x", { sandbox: fake }), /sandbox is not enforced/);
});

const cutOne = { start: "hello world", target: "world", cursor: { line: 0, col: 0 } };

let player: Awaited<ReturnType<typeof startNvim>>;
before(async () => {
  player = await startNvim();
  player.lua("vim.o.lines, vim.o.columns = 50, 120");
  // one solve, so that the coach's context, and with it the copied options, can be read
  player.add(cut);
  await player.open("cut");
  player.send("dw");
  await player.until("return require('tap.session').current.float_win ~= nil");
});
after(() => player.stop());

let made = 0;
// the same keys through the plugin and through the replay: solved, count and text must agree
async function compare(start: string, target: string, keys: string, settle = 150) {
  const p = { id: `c${++made}`, title: "Compare", prompt: "Do it.", start, target, cursor: { line: 0, col: 0 } };
  player.add(p);
  const { options } = await rpc<{ options: Record<string, unknown> }>(player.addr, "context");
  await player.open(p.id);
  player.send(keys);
  await sleep(settle);
  const plugin = player.lua(`local s = require('tap.session').current
    return { solved = s.solved, count = #s.keys, text = table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), '\\n') }`);
  const r = await replay({ progpath: nvim, puzzle: p, keys, options, tmpRoot: base });
  assert.deepEqual({ solved: r.solved, count: r.count, text: r.solved ? p.target : r.text }, plugin, keys);
  return plugin as { solved: boolean; count: number; text: string };
}

const numbers = (n: number) => Array.from({ length: n }, (_, i) => String(i + 1)).join("\n");

test("same as the plugin: L on 25 lines with 50 screen lines", async () => {
  assert.equal((await compare(numbers(25), numbers(24), "Ldd")).solved, true);
});

test("same as the plugin: L when the puzzle is taller than the window", async () => {
  player.lua("vim.o.lines = 20");
  try {
    await compare(numbers(25), "never", "Ldd");
  } finally {
    player.lua("vim.o.lines = 50");
  }
});

test("same as the plugin: <C-w>w leaves the play buffer for the read-only target", async () => {
  assert.equal((await compare("hello world", "world", "<C-w>wdw")).solved, false);
});

test("same as the plugin: :new, sleep and <C-c>", async () => {
  assert.equal((await compare("hello world", "world", ":s/hello //|new<CR>")).solved, false);
  assert.equal((await compare("hello world", "world", ":s/hello //|sleep 1|s/world/xx<CR>", 1500)).solved, false);
});

test("same as the plugin: ordinary editing", async () => {
  const lines = "foo one\nfoo two\nfoo three";
  for (const keys of [
    ":%s/foo/bar<CR>",
    ":g/two/norm Ix<CR>",
    "qaA;<Esc>jq2@a",
    "/foo<CR>cwbar<Esc>n.",
    "<C-v>jjI- <Esc>",
    "q:i%s/foo/bar<Esc><CR>",
    "i<Tab>é<Esc>",
    "ihi<Esc>",
    "gUiw",
    "a<lt>b<Esc>",
    "$<C-a>",
    "qaxjq@a2@@",
    "iéあ<Esc>",
    "f<lt>di<lt>",
    "dd.p",
    "Vj><C-v>jI-<Esc>",
  ]) {
    await compare(lines, "never", keys);
  }
});

test("same as the plugin: formatoptions and virtualedit", async () => {
  player.lua("vim.go.formatoptions, vim.go.virtualedit = 'jcroqlnt', 'all'");
  try {
    assert.equal((await compare("# one", "# one\n# two", "otwo<Esc>")).solved, true);
    await compare("ab\ncd", "never", "$lllix<Esc>");
  } finally {
    player.lua("vim.go.formatoptions, vim.go.virtualedit = 'tcqj', ''");
  }
});

test("the copied options apply", async () => {
  const p = { start: "a", target: "  a", cursor: { line: 0, col: 0 } };
  const options = { shiftwidth: 2, expandtab: true, ignorecase: true };
  assert.equal((await replay({ progpath: nvim, puzzle: p, keys: ">>", options, tmpRoot: base })).solved, true);
});

test("same as the plugin: completeopt", async () => {
  player.lua("vim.go.completeopt = 'menu,menuone,noselect'");
  try {
    for (const keys of ["oth<C-n><Esc>", "oth<C-p><Esc>", "oth<C-x><C-l><Esc>"]) await compare("there one", "never", keys);
  } finally {
    player.lua("vim.go.completeopt = 'menu,popup'");
  }
});

test("same as the plugin: <C-d> with showtabline 0", async () => {
  player.lua("vim.o.lines, vim.o.showtabline = 39, 0");
  try {
    await compare(numbers(25), "never", "<C-d>dd");
  } finally {
    player.lua("vim.o.lines, vim.o.showtabline = 50, 1");
  }
});

test("an option that cannot be set does not fail the replay", async () => {
  const options = { nosuchoption: 1, backspace: "nonsense", shiftwidth: 2, expandtab: true };
  const p = { start: "a", target: "  a", cursor: { line: 0, col: 0 } };
  assert.equal((await replay({ progpath: nvim, puzzle: p, keys: ">>", options, tmpRoot: base })).solved, true);
});

test("gq and = change nothing where their helper cannot work", async () => {
  const p = { start: "  aaa\nbbb", target: "never", cursor: { line: 0, col: 0 } };
  for (const [keys, options] of [
    ["gqG", { formatexpr: "v:lua.LazyVim.format.formatexpr()" }],
    ["gqG", { formatexpr: "NoSuch()" }],
    ["gqG", { formatprg: "tr a b" }],
    // Neovim's own formats nothing without a server either
    ["gqG", { formatexpr: "v:lua.vim.lsp.formatexpr()", formatprg: "tr a b" }],
    ["gg=G", { equalprg: "tr a b" }],
    ["gg=G", { indentexpr: "NoSuch()" }],
  ] as const) {
    const r = await replay({ progpath: nvim, puzzle: p, keys, options, tmpRoot: base });
    assert.equal(r.text, p.start, JSON.stringify(options));
  }
  // typing still wraps
  const wrap = { formatexpr: "NoSuch()", textwidth: 5 };
  const typed = { start: "", target: "aaa\nbbb", cursor: { line: 0, col: 0 } };
  assert.equal((await replay({ progpath: nvim, puzzle: typed, keys: "iaaa bbb<Esc>", options: wrap, tmpRoot: base })).solved, true);
});

test("same as the plugin: a formatexpr of the player's", async () => {
  player.lua("_G.Handled = function() return 0 end vim.go.formatexpr = 'v:lua.Handled()'");
  try {
    await compare("aaa\nbbb", "never", "gqG");
  } finally {
    player.lua("vim.go.formatexpr = ''");
  }
});

test("errors with cmdheight 0 cost no time and the play window keeps its height", async () => {
  const started = Date.now();
  const options = { cmdheight: 0, lines: 40, columns: 80 };
  const r = await replay({ progpath: nvim, puzzle: cutOne, keys: "/zzz<CR>/yyy<CR>d6l", options, tmpRoot: base });
  assert.equal(r.solved, true);
  assert.ok(Date.now() - started < 1500, `took ${Date.now() - started} ms`);
  // cmdheight belongs to the tab page: set it in the one the puzzle opens from
  player.expr("execute('silent! Tap quit')");
  player.lua("vim.o.lines, vim.o.cmdheight = 39, 0");
  try {
    for (const keys of ["Ldd", "<C-d>dd"]) await compare(numbers(60), "never", keys);
  } finally {
    player.expr("execute('silent! Tap quit')");
    player.lua("vim.o.lines, vim.o.cmdheight = 50, 1");
  }
});

// the LuaJIT that Neovim is linked to, which a C loader could open as "ffi"
const luajit = execFileSync("otool", ["-L", nvim], { encoding: "utf8" }).match(/\S+libluajit\S*\.dylib/)?.[0];

test("no loading of C modules, ordinary Lua modules still load", { skip: !luajit && "Neovim links no libluajit" }, async () => {
  assert.equal(await evaluate(`(function() package.cpath = '${luajit}' return (pcall(require, 'ffi')) end)()`), "false");
  assert.equal(await evaluate("(pcall(require, 'vim.treesitter'))"), "true");
  assert.equal(await evaluate("(pcall(require, 'tap.puzzle'))"), "true");
});

// runs `fn` with these global options in the player's Neovim, then puts the old ones back
async function withOptions(values: Record<string, string>, fn: () => Promise<void>) {
  const old = Object.keys(values).map((name) => `vim.go.${name} = _G.old.${name}`);
  player.lua(`_G.old = { ${Object.keys(values).map((name) => `${name} = vim.go.${name}`)} } ${Object.entries(values).map(([n, v]) => `vim.go.${n} = ${v}`).join(" ")}`);
  try {
    await fn();
  } finally {
    player.lua(old.join(" "));
  }
}

test("same as the plugin: list moves the cursor on tabs", async () => {
  await withOptions({ list: "true" }, async () => {
    await compare("\tname\tage\nabc", "\tname\tage\nac", "jx");
  });
});

test("a statuscolumn that needs the player's code keeps the columns' width", async () => {
  const options = { statuscolumn: "%!v:lua.LazyVim.statuscolumn()", signcolumn: "yes", number: true };
  const keys = ":lua vim.api.nvim_buf_set_lines(0, 0, -1, false, { tostring(vim.fn.getwininfo(vim.api.nvim_get_current_win())[1].textoff) })<CR>";
  assert.equal((await run(keys, { options })).text, "6");
});

test("same as the plugin: messages in visual mode and after <C-o> cost no time", async () => {
  await compare("a\nb\nc\nd", "never", "i<C-o>3ddx<Esc>");
  await compare("a\nb", "never", "v/zzz<CR>");
});

test("a < that starts no key name is typed like <lt>", async () => {
  for (const [start, raw, spelled] of [
    ["    a", "<<", "<lt><lt>"],
    ["a", ":s/a/<b/<CR>", ":s/a/<lt>b/<CR>"],
    ["a", "A<b><Esc>", "A<lt>b><Esc>"],
    ["a", "A<<Esc>", "A<lt><Esc>"],
    ["a<", "f<x", "f<lt>x"],
    ["a", "A<", "A<lt>"],
  ]) {
    const p = { id: `c${++made}`, title: "Compare", prompt: "Do it.", start, target: "never", cursor: { line: 0, col: 0 } };
    player.add(p);
    await player.open(p.id);
    player.send(spelled);
    await sleep(150);
    const plugin = player.lua(`local s = require('tap.session').current
      return { count = #s.keys, text = table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), '\\n') }`);
    const r = await replay({ progpath: nvim, puzzle: p, keys: raw, options: {}, tmpRoot: base });
    assert.deepEqual({ count: r.count, text: r.text }, plugin, raw);
  }
});

// typed 30 ms apart, as a person does: a completion menu opens only then
async function typed(start: string, keys: string) {
  const p = { id: `c${++made}`, title: "Compare", prompt: "Do it.", start, target: "never", cursor: { line: 0, col: 0 } };
  player.add(p);
  const { options } = await rpc<{ options: Record<string, unknown> }>(player.addr, "context");
  await player.open(p.id);
  for (const key of keys.match(/<[^<>]+>|[^]/gu)!) {
    player.send(key);
    await sleep(30);
  }
  await sleep(150);
  const plugin = player.lua(`local s = require('tap.session').current
    return { count = #s.keys, text = table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), '\\n') }`) as { count: number; text: string };
  assert.notEqual(plugin.text, start, `the plugin did nothing: ${keys}`);
  // the target is left as it was: its window is a source of completions too
  return { p, options, plugin };
}

for (const completeopt of ["'menu,popup'", "'menu,menuone,noselect'"]) {
  test(`same as the plugin: a completion menu opens, completeopt ${completeopt}`, async () => {
    await withOptions({ completeopt }, async () => {
      const lines = "return the_value(1)\nx = 1\nret";
      // without noselect the first match is selected at once, so <C-n> alone would take it back
      const [line, word] = completeopt.includes("noselect")
        ? ["GA<C-x><C-l><C-n><Esc>", "GA<C-n><C-n><Esc>"]
        : ["GA<C-x><C-l><C-n><C-p><Esc>", "GA<C-n><Esc>"];
      for (const keys of [line, "Goan<C-n><C-y>other<Esc>", word]) {
        const { p, options, plugin } = await typed(lines, keys);
        const r = await replay({ progpath: nvim, puzzle: p, keys, options, tmpRoot: base });
        assert.deepEqual({ count: r.count, text: r.text }, plugin, keys);
      }
    });
  });
}

test("keys that end inside a completion are unsolved within 500 ms", async () => {
  for (const keys of ["ofo<C-n>", "i<C-x>", "i<C-x><C-l>"]) {
    const started = Date.now();
    const r = await replay({ progpath: nvim, puzzle: cutOne, keys, options: {}, tmpRoot: base });
    assert.ok(Date.now() - started < 500, `${keys} took ${Date.now() - started} ms`);
    assert.deepEqual([r.solved, r.mode?.[0]], [false, "i"], keys);
  }
});

test("guard: splitting at completion keys keeps the results, 40 keys within 1.5 s", async () => {
  await withOptions({ completeopt: "'menu,menuone,noselect'" }, async () => {
    const lines = "foo 7\nfoo two\nfoo three";
    for (const keys of ["gUiw", "ciwbar<Esc>", "qaA;<Esc>jq2@a", "3x", "<C-x>gUiw", "<C-n>x<C-p>x"]) await compare(lines, "never", keys);
  });
  const commented = { commentstring: "# %s" };
  const r = await replay({ progpath: nvim, puzzle: { ...cutOne, start: "7", target: "# 6" }, keys: "<C-x>gcc", options: commented, tmpRoot: base });
  assert.deepEqual(r, { solved: true, count: 4 });
  const keys = "GA" + "<C-n>".repeat(37) + "<Esc>";
  const started = Date.now();
  const long = await replay({ progpath: nvim, puzzle: { ...cutOne, start: "alpha beta\nal" }, keys, options: {}, tmpRoot: base });
  assert.ok(Date.now() - started < 1500, `took ${Date.now() - started} ms`);
  assert.equal(long.count, 40);
});

test("no new Lua state, by any name", async () => {
  for (const uv of ["vim.uv", "vim.loop", "require('luv')", "(function() package.loaded.luv = nil local ok, m = pcall(require, 'luv') return ok and m or {} end)()"]) {
    for (const name of ["new_thread", "new_work"]) {
      assert.equal(await evaluate(`${uv}.${name}`), "nil", `${uv}.${name}`);
    }
  }
});

test("guard: keys sent on from the timer, after a key that reads another", async () => {
  const r = await replay({ progpath: nvim, puzzle: cutOne, keys: "i<C-k><C-n>x<Esc>", options: {}, tmpRoot: base });
  assert.equal(r.count, 5);
});

test("guard: completion keys in virtual replace and on the command line do not stall", async () => {
  for (const [keys, count] of [["gR<C-n>x<Esc>", 5], ["gR<C-x><C-n><C-n><Esc>", 6], [":ec<Tab><C-n><C-p><CR>x", 8]] as const) {
    const r = await replay({ progpath: nvim, puzzle: cutOne, keys, options: {}, tmpRoot: base });
    assert.equal(r.count, count, keys);
  }
});

test("keys that end with a completion menu still open are unsolved within 500 ms", async () => {
  const options = { completeopt: "menu,menuone,noselect" };
  const started = Date.now();
  const r = await replay({ progpath: nvim, puzzle: { ...cutOne, start: "alpha beta\nal" }, keys: "GA<C-n>p", options, tmpRoot: base });
  assert.ok(Date.now() - started < 500, `took ${Date.now() - started} ms`);
  assert.equal(r.solved, false);
});
