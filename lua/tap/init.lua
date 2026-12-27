local M = {}

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

M.opts = {
  puzzle_dirs = { root .. "/puzzles", vim.fn.stdpath("data") .. "/tap/puzzles" },
}

function M.setup(opts)
  M.opts = vim.tbl_extend("force", M.opts, opts or {})
end

local function puzzles(quiet)
  return require("tap.puzzle").list(M.opts.puzzle_dirs, quiet)
end

local function error_message(msg)
  vim.notify("tap: " .. msg, vim.log.levels.ERROR)
end

local function find(list, id)
  for _, p in ipairs(list) do
    if p.id == id then
      return p
    end
  end
end

local function play(p)
  require("tap.session").open(p)
end

local function pick()
  local list = puzzles()
  if #list == 0 then
    return vim.notify("tap: no puzzles found", vim.log.levels.INFO)
  end
  local best = require("tap.stats").by_puzzle(require("tap.stats").attempts())
  vim.ui.select(list, {
    prompt = "Tap",
    format_item = function(p)
      return p.title .. "  " .. (best[p.id] and ("best %d keys"):format(best[p.id].count) or "new")
    end,
  }, function(choice)
    if choice then
      play(choice)
    end
  end)
end

local subcommands = {}

for _, name in ipairs({ "retry", "quit" }) do
  subcommands[name] = function()
    local session = require("tap.session")
    if not session.current then
      return vim.notify("tap: no puzzle is running", vim.log.levels.INFO)
    end
    if name == "quit" then
      return session.stop(session.current)
    end
    session.retry(session.current)
  end
end

function subcommands.new(range)
  require("tap.author").new(range, M.opts.puzzle_dirs)
end

function subcommands.edit(_, id)
  local p = find(puzzles(), id)
  if not p then
    return error_message("unknown puzzle id: " .. id)
  end
  require("tap.author").edit(p, M.opts.puzzle_dirs)
end

function subcommands.today()
  local list = puzzles()
  if #list == 0 then
    return vim.notify("tap: no puzzles found", vim.log.levels.INFO)
  end
  play(require("tap.stats").daily(list))
end

function subcommands.history()
  require("tap.stats").history(puzzles(), play)
end

function subcommands.coach()
  require("tap.coach").open()
end

-- `range` is { first, last } when the command was given one
function M.command(arg, range)
  -- windows cannot be opened or closed from the command-line window (E11)
  if vim.fn.getcmdwintype() ~= "" then
    return error_message("close the command-line window first")
  end

  require("tap.coach").write_server()

  local words = vim.split(arg, "%s+", { trimempty = true })
  local name = words[1]
  if not name then
    return pick()
  end
  if subcommands[name] then
    if #words ~= (name == "edit" and 2 or 1) then
      return error_message("usage: :Tap " .. (name == "edit" and "edit <id>" or name))
    end
    return subcommands[name](range, words[2])
  end

  local p = find(puzzles(), arg)
  if p then
    return play(p)
  end
  error_message("unknown puzzle id: " .. arg)
end

function M.complete(arglead, cmdline)
  local function ids()
    return vim.tbl_map(function(p)
      return p.id
    end, puzzles(true))
  end
  local words
  -- is there already a whole argument before the one being completed?
  local before = (cmdline or ""):match("T%a*%s+(%S+)%s")
  if not before then
    words = ids()
    vim.list_extend(words, { "retry", "quit", "new", "edit", "today", "history", "coach" })
  elseif before == "edit" and cmdline:match("edit%s+%S*$") then
    words = ids()
  else
    words = {}
  end
  return vim.tbl_filter(function(word)
    return vim.startswith(word, arglead)
  end, words)
end

return M
