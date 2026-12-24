// a real headless Neovim with the plugin loaded, its data kept in a temp folder
import { execFileSync, spawn, spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";

export const root = resolve(import.meta.dirname, "../..");

export async function startNvim() {
  const dir = mkdtempSync(join(tmpdir(), "vdt-"));
  const addr = join(dir, "s");
  const puzzles = join(dir, "puzzles");
  mkdirSync(puzzles);
  const child = spawn(
    "nvim",
    ["--headless", "--listen", addr, "-u", "NONE", "-n", "-i", "NONE", "--cmd", `set rtp^=${root}`, "--cmd", "runtime plugin/fewerkeys.lua"],
    { stdio: "ignore", env: { ...process.env, XDG_DATA_HOME: dir } },
  );
  for (let i = 0; i < 200 && !existsSync(addr); i++) await sleep(10);

  const expr = (e: string) =>
    execFileSync("nvim", ["--headless", "--server", addr, "--remote-expr", e], { encoding: "utf8", stdio: "pipe", timeout: 5000 });
  const lua = (code: string) =>
    JSON.parse(expr(`luaeval("vim.json.encode(((function() ${code.replaceAll("\\", "\\\\").replaceAll('"', '\\"')} end)()))")`) || "null");
  const send = (keys: string) => spawnSync("nvim", ["--headless", "--server", addr, "--remote-send", keys], { timeout: 5000 });

  const until = async (code: string) => {
    for (let i = 0; i < 300; i++) {
      if (lua(code)) return;
      await sleep(10);
    }
    throw new Error(`timed out: ${code}`);
  };

  try {
    lua(`require('fewerkeys').setup({ puzzle_dirs = { '${puzzles}', '${root}/tests/fixtures' } })`);
  } catch (error) {
    child.kill("SIGKILL");
    throw error;
  }

  return {
    dir,
    addr,
    puzzles,
    expr,
    lua,
    send,
    until,
    add(p: Record<string, unknown>) {
      writeFileSync(join(puzzles, `${p.id}.json`), JSON.stringify(p));
    },
    async open(id: string) {
      send("<C-\\><C-n>");
      expr(`execute('FewerKeys ${id}')`);
      await until(`local s = require('fewerkeys.session').current return s ~= nil and s.puzzle.id == '${id}' and #s.keys == 0`);
    },
    stop() {
      child.kill("SIGKILL");
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

export const cut = {
  id: "cut",
  title: "Cut",
  prompt: "Remove the first word.",
  start: "hello world",
  target: "world",
  cursor: { line: 0, col: 0 },
};
