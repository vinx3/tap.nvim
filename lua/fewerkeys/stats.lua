local M = {}

-- the current time in epoch seconds, replaced by tests
function M.now()
  return os.time()
end

-- the local calendar date of an epoch time
local function date_of(epoch)
  return os.date("%Y-%m-%d", epoch)
end

local function previous_day(date)
  local year, month, day = date:match("^(%d+)-(%d+)-(%d+)$")
  -- noon, so that a daylight saving change cannot skip or repeat a date
  return date_of(os.time({ year = year, month = month, day = day - 1, hour = 12 }))
end

-- epoch seconds of an ISO 8601 UTC time, or nil; os.time() would read the fields as local time
local function parse_utc(text)
  if type(text) ~= "string" then
    return
  end
  local y, m, d, hour, min, sec = text:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)Z$")
  if not y then
    return
  end
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  -- days since 1970-01-01, counting years from March so the leap day comes last
  if m <= 2 then
    y, m = y - 1, m + 12
  end
  local days = 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
    + math.floor((153 * (m - 3) + 2) / 5) + d - 719469
  return days * 86400 + hour * 3600 + min * 60 + sec
end

local function data_file(name)
  return vim.fn.stdpath("data") .. "/fewerkeys/" .. name
end

-- the solves in the log, and how many lines could not be read
function M.attempts()
  local list, damaged = {}, 0
  local path = data_file("attempts.jsonl")
  if not vim.uv.fs_stat(path) then
    return list, damaged
  end
  for _, line in ipairs(vim.fn.readfile(path)) do
    if line ~= "" then
      local ok, a = pcall(vim.json.decode, line)
      local epoch = ok and type(a) == "table" and parse_utc(a.solved_at)
      if epoch and type(a.puzzle_id) == "string" and type(a.count) == "number" and type(a.ms) == "number" then
        table.insert(list, { id = a.puzzle_id, epoch = epoch, date = date_of(epoch), count = a.count, ms = a.ms })
      else
        damaged = damaged + 1
      end
    end
  end
  return list, damaged
end

-- fewest keys, best time, number of solves and last solve, by puzzle id
function M.by_puzzle(attempts)
  local out = {}
  for _, a in ipairs(attempts) do
    local s = out[a.id] or { count = a.count, ms = a.ms, solves = 0, epoch = a.epoch, date = a.date }
    out[a.id] = s
    s.solves = s.solves + 1
    s.count, s.ms = math.min(s.count, a.count), math.min(s.ms, a.ms)
    if a.epoch > s.epoch then
      s.epoch, s.date = a.epoch, a.date
    end
  end
  return out
end

local function save_days(days)
  local ok, err = require("fewerkeys.author").write(data_file("daily.json"), {
    days = next(days) and days or vim.empty_dict(),
  })
  if not ok then
    vim.notify("fewerkeys: could not save daily.json: " .. tostring(err), vim.log.levels.ERROR)
  end
end

-- picks made while daily.json could not be read, kept for the session only
local session_days, unreadable_reported = {}, false

-- the stored picks, { [date] = id }, and whether they may be saved back; a damaged file is replaced,
-- an unreadable one is left alone
local function load_days()
  local path = data_file("daily.json")
  if not vim.uv.fs_stat(path) then
    return {}, true
  end
  local read, lines = pcall(vim.fn.readfile, path)
  if not read then
    if not unreadable_reported then
      unreadable_reported = true
      vim.notify("fewerkeys: cannot read daily.json, left it as it is", vim.log.levels.WARN)
    end
    return session_days, false
  end
  local ok, days = pcall(function()
    local days = vim.json.decode(table.concat(lines, "\n")).days
    for date, id in pairs(days) do
      assert(type(date) == "string" and date:match("^%d%d%d%d%-%d%d%-%d%d$") and type(id) == "string")
    end
    return days
  end)
  if not ok then
    vim.notify("fewerkeys: daily.json was damaged and has been replaced", vim.log.levels.WARN)
    save_days({})
    return {}, true
  end
  return days, true
end

-- today's puzzle out of a non-empty list
function M.daily(puzzles)
  local days, writable = load_days()
  local today = date_of(M.now())
  for _, p in ipairs(puzzles) do
    if p.id == days[today] then
      return p
    end
  end

  local used = {}
  for date, id in pairs(days) do
    if date ~= today and (not used[id] or date > used[id]) then
      used[id] = date
    end
  end
  -- never used sorts first, then the least recently used
  local function rank(p)
    return (used[p.id] or "") .. " " .. vim.fn.sha256(today .. p.id)
  end
  local best
  for _, p in ipairs(puzzles) do
    if not best or rank(p) < rank(best) then
      best = p
    end
  end
  days[today] = best.id
  if writable then
    save_days(days)
  end
  return best
end

-- consecutive days up to now whose daily puzzle was solved that day
function M.streak(attempts)
  local days = load_days()
  local solved = {}
  for _, a in ipairs(attempts or M.attempts()) do
    if days[a.date] == a.id then
      solved[a.date] = true
    end
  end
  local date = date_of(M.now())
  -- today is not lost until it is over
  if not solved[date] then
    date = previous_day(date)
  end
  local n = 0
  while solved[date] do
    n, date = n + 1, previous_day(date)
  end
  return n
end

local function pad(text, width)
  return text .. (" "):rep(width - vim.fn.strdisplaywidth(text))
end

-- open the history window; `play` starts the puzzle chosen with <CR>
function M.history(puzzles, play)
  local attempts, damaged = M.attempts()
  if damaged > 0 then
    local message = "fewerkeys: skipped %d damaged line%s in attempts.jsonl"
    vim.notify(message:format(damaged, damaged == 1 and "" or "s"), vim.log.levels.WARN)
  end
  local stats = M.by_puzzle(attempts)
  local solved = vim.tbl_filter(function(p)
    return stats[p.id] ~= nil
  end, puzzles)
  local count, exists = #solved, {}
  for _, p in ipairs(puzzles) do
    exists[p.id] = true
  end
  -- solves of puzzles that are gone stay listed, outside the count (D078)
  for id in pairs(stats) do
    if not exists[id] then
      table.insert(solved, { id = id, title = id .. " (removed)", removed = true })
    end
  end
  table.sort(solved, function(a, b)
    if stats[a.id].epoch ~= stats[b.id].epoch then
      return stats[a.id].epoch > stats[b.id].epoch
    end
    return a.id < b.id
  end)

  local width = 0
  for _, p in ipairs(solved) do
    width = math.max(width, vim.fn.strdisplaywidth(p.title))
  end
  local lines = { "current streak: " .. M.streak(attempts), ("solved: %d of %d"):format(count, #puzzles), "" }
  local rows = {}
  for _, p in ipairs(solved) do
    local s = stats[p.id]
    local row = "%s  best %d keys  best %.1fs  %d solve%s  %s"
    table.insert(lines, row:format(pad(p.title, width), s.count, s.ms / 1000, s.solves, s.solves == 1 and "" or "s", s.date))
    rows[#lines] = p
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, "fewerkeys://history/" .. buf)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  local height = math.max(1, math.min(#lines, math.floor(vim.o.lines / 2)))
  local win = vim.api.nvim_open_win(buf, true, { split = "below", win = -1, height = height })
  vim.wo[win][0].wrap = false

  local function close()
    if not pcall(vim.api.nvim_win_close, win, true) then
      -- the last window cannot be closed
      vim.cmd("enew")
    end
  end
  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<CR>", function()
    local p = rows[vim.api.nvim_win_get_cursor(0)[1]]
    if p and p.removed then
      vim.notify("fewerkeys: this puzzle was removed", vim.log.levels.WARN)
    elseif p then
      close()
      play(p)
    end
  end, { buffer = buf, nowait = true })
end

return M
