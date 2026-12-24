local M = {}

local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h")

M.opts = {
  puzzle_dirs = { root .. "/puzzles", vim.fn.stdpath("data") .. "/fewerkeys/puzzles" },
}

function M.setup(opts)
  M.opts = vim.tbl_extend("force", M.opts, opts or {})
end

local function puzzles(quiet)
  return require("fewerkeys.puzzle").list(M.opts.puzzle_dirs, quiet)
end

local function error_message(msg)
  vim.notify("fewerkeys: " .. msg, vim.log.levels.ERROR)
end

local function find(list, id)
  for _, p in ipairs(list) do
    if p.id == id then
      return p
    end
  end
end

local function play(p)
  require("fewerkeys.session").open(p)
end

local function pick()
  local list = puzzles()
  if #list == 0 then
    return vim.notify("fewerkeys: no puzzles found", vim.log.levels.INFO)
  end
  local best = require("fewerkeys.stats").by_puzzle(require("fewerkeys.stats").attempts())
  vim.ui.select(list, {
    prompt = "FewerKeys",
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
    local session = require("fewerkeys.session")
    if not session.current then
      return vim.notify("fewerkeys: no puzzle is running", vim.log.levels.INFO)
    end
    if name == "quit" then
      return session.stop(session.current)
    end
    session.retry(session.current)
  end
end

function subcommands.new(range)
  require("fewerkeys.author").new(range, M.opts.puzzle_dirs)
end

function subcommands.edit(_, id)
  local p = find(puzzles(), id)
  if not p then
    return error_message("unknown puzzle id: " .. id)
  end
  require("fewerkeys.author").edit(p, M.opts.puzzle_dirs)
end

function subcommands.today()
  local list = puzzles()
  if #list == 0 then
    return vim.notify("fewerkeys: no puzzles found", vim.log.levels.INFO)
  end
  play(require("fewerkeys.stats").daily(list))
end

function subcommands.history()
  require("fewerkeys.stats").history(puzzles(), play)
end

function subcommands.coach()
  require("fewerkeys.coach").open()
end

-- `range` is { first, last } when the command was given one
function M.command(arg, range)
  -- windows cannot be opened or closed from the command-line window (E11)
  if vim.fn.getcmdwintype() ~= "" then
    return error_message("close the command-line window first")
  end

  require("fewerkeys.coach").write_server()

  local words = vim.split(arg, "%s+", { trimempty = true })
  local name = words[1]
  if not name then
    return pick()
  end
  if subcommands[name] then
    if #words ~= (name == "edit" and 2 or 1) then
      return error_message("usage: :FewerKeys " .. (name == "edit" and "edit <id>" or name))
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
  local before = (cmdline or ""):match("F%a*%s+(%S+)%s")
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
