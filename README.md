# tap

**Vim puzzles inside Neovim, with a coach that gets you to the same edit in fewer keys.**

![A tap puzzle: your text on the left, the target on the right, with keys and time counted](assets/puzzle.svg)

## Why tap?

In grappling, you tap when you're caught. It isn't losing. You reset, work out what caught you, and go again, and that's how you get better.

tap does the same with Vim. A puzzle shows you some text and what it should become. You solve it with what you know, or you get caught. Either way, the coach shows you what you missed, and you go again.

The name has a second meaning, and it's the one that sticks: **you tap fewer keys**. Most of us learn one way to make an edit and repeat it for years, holding `x` where `dt:` would do. It works, so nothing ever tells you there's a shorter way. We wanted something that does.

We liked [VimGolf](https://www.vimgolf.com) and [VimDaily](https://vimdaily.vercel.app/today), but we wanted to practise in our own editor, with our own settings, and to get an explanation along with the score. So we built this.

## How it works

1. **Pick a puzzle** with `:Tap`, or play the puzzle of the day with `:Tap today`.
2. **Edit the left side until it matches the right.** Every key counts. There's nothing to submit: once the text matches and you're in normal mode, it's solved.
3. **Ask the coach** with `:Tap coach`, whether you solved it or you're stuck.
4. **Go again.** `r` on the result retries, and `:Tap history` keeps your best scores and your streak.

There are 30 puzzles, each built around one skill: text objects, `.`, macros, visual block, `:g`, `:s`, `:sort` and more. You can [write your own](#write-your-own) too.

## The coach

![The coach suggests 11 keys for a puzzle solved in 106](assets/coach.svg)

The coach knows every key you pressed, so its advice is about *your* solution. In the picture, 106 keys became 11.

**It runs on the Claude Code you already have.** It starts your own `claude` in the background, the way `claude -p` does, and uses your login. There's no API key to set up, and its use counts towards your Claude plan.

**Stuck? It won't spoil the puzzle.** You get a hint about your next step, then a more concrete one if you ask again. You get the full solution only if you ask for it. This is part of a real hint, for someone who pasted a line in the wrong place:

> Both copies landed *below* "Morning Kettle", because lowercase put works after the current line. […] From there, use the sibling of your put command that places text *above* the cursor line.

**It tests before it suggests.** A suggestion only opens in Neovim after its keys were replayed in a sandboxed Neovim and solved the puzzle. If you had already solved it, they must also beat your count.

In the coach's split, press `i` to ask a question, and `<C-\><C-n>` then `<C-w>p` to get back to your puzzle. Solutions start from the original text, so run `:Tap retry` before you type one.

## Install

With [lazy.nvim](https://github.com/folke/lazy.nvim):

```lua
{
  "vinx3/tap.nvim",
  url = "git@github.com:vinx3/tap.nvim.git", -- while the repo is private: needs access and an SSH key
  build = "cd coach && npm install", -- only the coach needs this
  cmd = "Tap",
  opts = {},
}
```

To work on tap itself, clone it, run `cd coach && npm install` once, and load the folder instead:

```lua
{
  dir = "~/Projects/tap.nvim",
  name = "tap",
  cmd = "Tap",
  opts = {},
}
```

- **The puzzles** need only Neovim. tap is built and tested with 0.12.7 on macOS.
- **The coach** needs macOS (it uses `sandbox-exec`), Node 24, and `nvim` and `claude` on your PATH, with Claude Code logged in (`claude auth login`).

## Commands

| Command | What it does |
|---|---|
| `:Tap` | pick a puzzle |
| `:Tap <id>` | play that puzzle |
| `:Tap today` | the puzzle of the day |
| `:Tap coach` | ask the coach; again for another hint |
| `:Tap retry` | start the running puzzle again |
| `:Tap quit` | close the running puzzle |
| `:Tap history` | solved puzzles, best scores and streak (`<CR>` plays, `q` closes) |
| `:Tap new` | write a puzzle (`:w` saves) |
| `:Tap edit <id>` | change a puzzle |

Typing a `:Tap` command doesn't cost you any keys.

## Write your own

Found yourself making a clumsy edit in a real file? Select the lines and run `:'<,'>Tap new`. They become the start text of a new puzzle. Fill in the title, the instructions and the target, and save with `:w`.

Your puzzles are JSON files in `~/.local/share/nvim/tap/puzzles/`. To use other folders, set `opts = { puzzle_dirs = { ... } }`. That list replaces the default folders, so the bundled puzzles only stay if you include theirs.

## The fine print

### Coach

You can also run the coach in another terminal:

```
node coach/src/coach.ts [--server addr] [--model name] [--effort level] [--api-key]
```

- **Defaults:** model `opus`, effort `medium`. `--api-key` uses `ANTHROPIC_API_KEY` instead of your login.
- **Keys:** Enter on an empty line asks again, Ctrl-C stops an answer, and a second Ctrl-C or `exit` quits.
- **When a suggestion doesn't open:** Neovim isn't in normal mode, the puzzle changed since you asked, or you've left the coach's split while the puzzle is unsolved. The answer is still in the coach's terminal.
- **Sandbox:** the replay can't start programs, use the network, write outside its own folder or read your files. If the sandbox can't start, nothing is replayed.
- **Limits of the replay:** it uses your settings, but not your key mappings or plugins. `:!` and filters don't run, and folds and splits may differ, so now and then a suggestion won't work in the puzzle.
- **Puzzles from strangers:** the sandbox is a strong guard, not a perfect one. Use the coach on puzzles you trust.

### Your data

Everything is in `stdpath("data")/tap/`, usually `~/.local/share/nvim/tap/`:

- `attempts.jsonl`: one line per solve, with every key and its timing
- `daily.json`: which puzzle was picked on which day
- `server.json`: the address of the Neovim that last ran `:Tap`, for the coach
- `puzzles/`: the puzzles you wrote

### Privacy

Without the coach, nothing leaves your machine. When you use it, it sends these to Anthropic through your Claude login:

- the puzzle, your keys and your questions
- for an unsolved puzzle, your text as it is now, with the cursor and mode
- the built-in keys your config remaps, with their descriptions

## Tests

```
cd coach && npm test
nvim --headless -u NONE -l tests/coach.lua    # also run.lua, commands.lua, puzzles.lua, author.lua, real_config.lua, real_config_play.lua
```

Each bundled puzzle has a slow and a short solution in `tests/solutions.json`, and the tests replay both.

## Thanks

The idea comes from VimGolf and VimDaily. The puzzles here were written for tap, and none are taken from them.
