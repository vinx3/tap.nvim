# fewerkeys

Vim puzzles inside Neovim, with every keystroke counted, and a terminal coach that shows you a shorter way.

## Install

With lazy.nvim, from a local folder:

```lua
{
  dir = "~/Projects/vimtutor",
  name = "fewerkeys",
  cmd = "FewerKeys",
  opts = {},
}
```

Built and tested with Neovim 0.12.7. For your own folders: `require("fewerkeys").setup({ puzzle_dirs = { ... } })`.

## Commands

| Command | What it does |
|---|---|
| `:FewerKeys` | pick a puzzle |
| `:FewerKeys <id>` | play that puzzle |
| `:FewerKeys today` | the puzzle of the day |
| `:FewerKeys retry` | start the running puzzle again |
| `:FewerKeys quit` | close the running puzzle |
| `:FewerKeys history` | solved puzzles, best scores and streak (`<CR>` plays, `q` closes) |
| `:FewerKeys new` | write a puzzle; with a range, start from those lines (`:w` saves) |
| `:FewerKeys edit <id>` | change a puzzle |
| `:FewerKeys coach` | open the coach in a terminal split |

`:Fewer` works as a short form.

A puzzle is solved when the text matches and you are in normal mode. This is checked automatically, so there is no need for `:w`. On the result, `r` retries, `q` closes.

## Coach

The coach needs macOS (it uses `sandbox-exec`), Node 24, `nvim` and `claude` on your PATH,
and a Claude Code login (`claude auth login`). Install it once with `cd coach && npm install`.

`:FewerKeys coach` needs a solved puzzle, and opens nothing while a puzzle is unsolved.
Run `:FewerKeys coach` in Neovim, or in another terminal:

```
node coach/src/coach.ts [--server addr] [--model name] [--effort level] [--api-key]
```

The defaults are model `opus` and effort `medium`. `--api-key` uses `ANTHROPIC_API_KEY` instead of your login. It coaches your newest attempt, then answers questions. Enter on an empty line coaches the newest
attempt again, Ctrl-C stops an answer, a second Ctrl-C or `exit` quits.

A suggestion opens in a window in Neovim only after its keys were replayed in a sandbox and solved
the puzzle in fewer keys than yours. `q` closes it. It is not shown while a puzzle is unsolved or
Neovim is not in normal mode, or after you solved another puzzle or changed this one. While you are
in the `:FewerKeys coach` split, the window opens without taking the cursor, and closes with `q`, or
when you leave or close that split.
The split opens in normal mode: press `i` to type a follow-up question.

The sandbox blocks starting any program, the network, outside writes and reading your files. If it cannot start, nothing is replayed.

Known limits of the replay: it uses your settings, but key mappings and plugins are not imitated,
`:!` and filters do not run, and folds and splits may differ. So a suggestion can fail to solve in the puzzle.

## Data
Everything is in `stdpath("data")/fewerkeys/` (usually `~/.local/share/nvim/fewerkeys/`):

- `attempts.jsonl`: one line per solve, with every key and its timing
- `daily.json`: which puzzle was picked on which day
- `server.json`: the address of the Neovim that last ran `:FewerKeys`, for the coach
- `puzzles/`: the puzzles you wrote

Solves of removed puzzles stay in the history.

## Privacy
The coach sends the puzzle, your keys and your questions to Anthropic through your Claude login.
It also sends the list of built-in keys your config remaps, with their mappings' descriptions. Without the coach, nothing leaves your machine.

## Puzzles
The puzzles in `puzzles/` were written for this project. Each has a reference solution in `tests/solutions.json`, which the tests replay. The idea comes from VimGolf and VimDaily; no puzzle is taken from them.

## Tests

```
cd coach && npm test
nvim --headless -u NONE -l tests/coach.lua    # also run.lua, commands.lua, puzzles.lua, real_config.lua, real_config_play.lua
```
