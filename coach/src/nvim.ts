// talking to the player's Neovim: nvim --server <addr> --remote-expr, base64 JSON in and out (D026)
import { execFile } from "node:child_process";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

// --server, then $NVIM, then the file the plugin wrote
export function findAddress(flag?: string, env: NodeJS.ProcessEnv = process.env): string | undefined {
  if (flag) return flag;
  if (env.NVIM) return env.NVIM;
  const data = env.XDG_DATA_HOME || join(homedir(), ".local/share");
  try {
    return JSON.parse(readFileSync(join(data, env.NVIM_APPNAME || "nvim", "fewerkeys/server.json"), "utf8")).address;
  } catch {
    return undefined;
  }
}

export const NO_NEOVIM = "No running Neovim found: open Neovim, run :FewerKeys, then try again (or pass --server).";

// run a method of lua/fewerkeys/coach.lua; errors it reports are thrown with its own words
export async function rpc<T>(addr: string | undefined, method: string, params: object = {}): Promise<T> {
  if (!addr) throw new Error(NO_NEOVIM);
  const timeout = 5000;
  const request = Buffer.from(JSON.stringify({ method, params, deadline: Date.now() + timeout })).toString("base64");
  const expr = `v:lua.require'fewerkeys.coach'.rpc('${request}')`;
  const reply = await new Promise<string>((ok, no) => {
    execFile("nvim", ["--headless", "--server", addr, "--remote-expr", expr], { timeout, maxBuffer: 1 << 24 }, (error, stdout) => {
      if (error?.killed) no(new Error("The player is busy: Neovim did not answer."));
      else if (error || !stdout.trim()) no(new Error(NO_NEOVIM));
      else ok(stdout.trim());
    });
  });
  const answer = JSON.parse(Buffer.from(reply, "base64").toString("utf8"));
  if (!answer.ok) throw new Error(answer.error);
  return answer.result as T;
}
