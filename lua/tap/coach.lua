-- the Neovim side of the terminal coach
local M = {}

-- the coach's folder and the Node that runs it, replaced by tests
M.dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h:h") .. "/coach"
M.node = "node"

-- string options that change what keys do, copied into the replay (D050)
local strings = {
  "backspace", "casemap", "cinkeys", "cinoptions", "cinwords", "comments", "commentstring", "complete", "completeopt",
  "cpoptions", "display", "foldclose", "foldmarker", "foldmethod", "foldopen", "formatlistpat", "formatoptions",
  "inccommand", "isfname", "isident", "iskeyword", "isprint", "jumpoptions", "keymodel", "langmap", "matchpairs",
  "nrformats", "paragraphs", "sections", "selection", "selectmode", "shortmess", "spelloptions", "tagcase",
  "virtualedit", "whichwrap", "wildmode",
  -- looks that move the cursor or narrow the text (D057)
  "listchars", "signcolumn", "foldcolumn", "statuscolumn", "splitkeep",
  -- the replay turns these into nothing when they need what the sandbox lacks
  "equalprg", "formatexpr", "formatprg", "indentexpr",
}

-- boolean and number options that stay behind: they concern timing, files or looks only, belong to this
-- one buffer or window, or follow from the window's size; showmode is always off in the replay
local skipped = {}
for name in ([[
  timeout ttimeout timeoutlen ttimeoutlen updatetime updatecount redrawtime matchtime writedelay lazyredraw ttyfast
  autoread autowrite autowriteall backup writebackup swapfile undofile undoreload fsync modeline modelines exrc
  endoffile endofline fixendofline bomb
  cursorline cursorcolumn termguicolors showmode showcmd showmatch ruler conceallevel winblend pumblend
  title titlelen icon errorbells visualbell verbose
  buflisted modifiable modified readonly previewwindow winfixheight winfixwidth winfixbuf scrollbind cursorbind diff
  busy channel scroll window loadplugins
]]):gmatch("%S+") do
  skipped[name] = true
end

-- the options as a new puzzle has them: read in a buffer and window made like its own,
-- so that the window the coach is asked from does not matter
local function puzzle_options()
  local out = {}
  local function read(values)
    for name, info in pairs(vim.api.nvim_get_all_options_info()) do
      if info.type ~= "string" and not skipped[name] and values[name] ~= info.default then
        out[name] = values[name]
      end
    end
    for _, name in ipairs(strings) do
      out[name] = values[name]
    end
    if out.foldmethod == "expr" or out.foldmethod == "syntax" then
      out.foldmethod = nil
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "tappuzzle"
  local config = { relative = "editor", row = 0, col = 0, width = 1, height = 1, hide = true }
  local win = vim.api.nvim_open_win(buf, false, config)
  vim.api.nvim_win_call(win, function()
    read(vim.o)
  end)
  vim.api.nvim_win_close(win, true)
  return out
end

-- lets a coach in another terminal find this Neovim
function M.write_server()
  if vim.v.servername == "" then
    return
  end
  pcall(function()
    local dir = vim.fn.stdpath("data") .. "/tap"
    vim.fn.mkdir(dir, "p")
    vim.fn.writefile({ vim.json.encode({ address = vim.v.servername }) }, dir .. "/server.json")
  end)
end

local function maps(list)
  local out = {}
  for _, mode in ipairs({ "n", "x", "o" }) do
    for _, map in ipairs(list(mode)) do
      out[mode .. " " .. map.lhs] = { mode = mode, map = map }
    end
  end
  return out
end

-- the mappings Neovim has without any config
local function default_maps()
  local script = [[lua local out = {}
    for _, mode in ipairs({ "n", "x", "o" }) do
      for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
        out[mode .. " " .. map.lhs] = (map.rhs or "") .. "\0" .. (map.desc or "")
      end
    end
    io.write(vim.json.encode(out))]]
  local done = vim
    .system({ vim.v.progpath, "--clean", "--headless", "-n", "-i", "NONE", "-c", script:gsub("\n", " "), "-c", "qa!" })
    :wait(2000)
  return vim.json.decode(done.stdout)
end

local function remapped_keys()
  local keys = require("tap.keys")
  local defaults = default_maps()
  local leaders = {}
  for _, name in ipairs({ "mapleader", "maplocalleader" }) do
    leaders[vim.fn.keytrans(vim.g[name] or "\\")] = true
  end
  local out = {}
  for id, entry in pairs(maps(vim.api.nvim_get_keymap)) do
    local map = entry.map
    local typed = keys.split(map.lhsraw or vim.keycode(map.lhs))
    local mine = defaults[id] ~= (map.rhs or "") .. "\0" .. (map.desc or "")
    -- two keys starting with a leader are the player's own space, not a built-in key
    local own = #typed == 2 and leaders[typed[1]]
    if mine and not own and (#typed == 1 or #typed == 2) and not map.lhs:match("^<Plug>") and not map.lhs:match("^<SNR>") then
      table.insert(out, { mode = entry.mode, keys = table.concat(typed), desc = map.desc or "" })
    end
  end
  table.sort(out, function(a, b)
    return a.mode .. a.keys < b.mode .. b.keys
  end)
  return out
end

-- the newest entry of the log that can be read
local function newest_attempt()
  local path = vim.fn.stdpath("data") .. "/tap/attempts.jsonl"
  local lines = vim.uv.fs_stat(path) and vim.fn.readfile(path) or {}
  for i = #lines, 1, -1 do
    local ok, a = pcall(vim.json.decode, lines[i])
    if ok and type(a) == "table" and type(a.puzzle_id) == "string" and type(a.keys) == "table" then
      return a, i .. " " .. lines[i]
    end
  end
end

local function find_puzzle(id)
  for _, p in ipairs(require("tap.puzzle").list(require("tap").opts.puzzle_dirs, true)) do
    if p.id == id then
      return p
    end
  end
end

-- the puzzle that is open and unsolved, or nil
local function open_session()
  local s = require("tap.session").current
  if s and not s.solved then
    return s
  end
end

-- a restart or a new puzzle gets a new key list, so the list tells one run from the next
local runs = setmetatable({}, { __mode = "k" })

local function run_id(keys)
  runs[keys] = runs[keys] or vim.uv.hrtime()
  return runs[keys]
end

-- the attempt on the open puzzle, or else the newest one, its puzzle, and a stamp that changes when either does
local function latest()
  local s = open_session()
  local attempt, line, puzzle
  if s then
    local last = s.keys[#s.keys]
    attempt = { keys = s.keys, count = #s.keys, ms = last and last.ms_since_first_key or 0 }
    line, puzzle = "open " .. run_id(s.keys), s.puzzle
  else
    attempt, line = newest_attempt()
    if not attempt then
      error("There is no attempt yet: open a puzzle with :Tap first.", 0)
    end
    puzzle = find_puzzle(attempt.puzzle_id)
    if not puzzle then
      error(("The puzzle %s of your last attempt is gone."):format(attempt.puzzle_id), 0)
    end
  end
  local fields = {}
  for _, name in ipairs({ "id", "title", "prompt", "start", "target", "cursor", "syntax" }) do
    fields[name] = puzzle[name]
  end
  -- vim.inspect sorts keys, so equal puzzles give equal stamps
  return attempt, fields, { attempt = vim.fn.sha256(line), puzzle = vim.fn.sha256(vim.inspect(fields)) }, s
end

local methods = {}

function methods.context()
  local attempt, puzzle, stamp, s = latest()
  local stats = require("tap.stats")
  -- an open puzzle does not need the log, so one that cannot be read only loses the best score
  local _, best = pcall(function()
    return stats.by_puzzle(stats.attempts())[puzzle.id]
  end)
  local context = {
    puzzle = puzzle,
    stamp = stamp,
    keys = table.concat(vim.tbl_map(function(k)
      return k.key
    end, attempt.keys)),
    count = attempt.count,
    ms = attempt.ms,
    best = type(best) == "table" and best or nil,
    solved = not s,
    remapped_keys = remapped_keys(),
    options = puzzle_options(),
    progpath = vim.v.progpath,
  }
  if s then
    -- with a NUL in it, strcharpart() would get a Blob
    local text = table.concat(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), "\n"):gsub("%z", "^@")
    local cursor = vim.api.nvim_win_get_cursor(s.play_win)
    context.text = vim.fn.strcharpart(text, 0, 10000)
    context.cursor_now = { line = cursor[1] - 1, col = cursor[2] }
    -- the mode of another window, such as the coach's split, says nothing about the puzzle
    context.mode = vim.api.nvim_get_current_buf() == s.buf and vim.api.nvim_get_mode().mode or "n"
  end
  return context
end

local float
-- the window, buffer and job of the client that :Tap coach opened
local terminal

local function close_float()
  pcall(vim.api.nvim_del_augroup_by_name, "tap_coach_float")
  if float and vim.api.nvim_win_is_valid(float) then
    vim.api.nvim_win_close(float, true)
  end
  float = nil
end

local function in_terminal()
  return terminal ~= nil
    and vim.api.nvim_get_current_win() == terminal.win
    and vim.api.nvim_get_current_buf() == terminal.buf
end

-- a float opened beside the client goes away once the player leaves or closes that terminal
local function close_with_terminal()
  local group = vim.api.nvim_create_augroup("tap_coach_float", {})
  vim.api.nvim_create_autocmd({ "WinEnter", "BufEnter" }, {
    group = group,
    callback = function()
      -- windows cannot be closed from every place these fire
      vim.schedule(function()
        if not in_terminal() and vim.api.nvim_get_current_win() ~= float then
          close_float()
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(terminal.win),
    callback = function()
      vim.schedule(close_float)
    end,
  })
end

function methods.show(params)
  local unsolved = open_session()
  local mode = vim.api.nvim_get_mode().mode
  local beside = in_terminal() and (mode == "t" or mode == "nt")
  local normal = mode == "n" or mode == "nt"
  -- over an unsolved puzzle the float opens only beside the client, which takes no focus
  if not (beside or (normal and not unsolved)) or vim.fn.getcmdwintype() ~= "" then
    error("The player is busy (in an unsolved puzzle, or Neovim is not in normal mode). Nothing was shown.", 0)
  end
  local _, puzzle, stamp = latest()
  if stamp.attempt ~= params.stamp.attempt then
    error("There is a newer attempt than the one you coached: call last_attempt again. Nothing was shown.", 0)
  end
  if stamp.puzzle ~= params.stamp.puzzle then
    error("The puzzle changed since you read it: call last_attempt again. Nothing was shown.", 0)
  end
  close_float()

  local lines = { "puzzle: " .. puzzle.title, "your keys: " .. params.yours .. (unsolved and " so far" or ""), "suggested: " .. params.count, "", params.keys, "" }
  vim.list_extend(lines, { "tested with your settings, not your key mappings", "" })
  vim.list_extend(lines, vim.split(params.explanation, "\n", { plain = true }))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local width = math.max(1, math.min(60, vim.o.columns - 4))
  local config = {
    relative = "editor",
    width = width,
    height = 1,
    row = 0,
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " Coach ",
    -- in the border, so that no explanation can scroll it away
    footer = " q close ",
  }
  float = vim.api.nvim_open_win(buf, not beside, config)
  vim.wo[float][0].wrap = true
  vim.wo[float][0].linebreak = true
  local height = vim.api.nvim_win_text_height(float, {}).all
  config.height = math.max(1, math.min(height, vim.o.lines - 4))
  config.row = math.max(0, math.min(math.floor(vim.o.lines / 4), vim.o.lines - config.height - 3))
  vim.api.nvim_win_set_config(float, config)
  vim.keymap.set("n", "q", close_float, { buffer = buf, nowait = true })
  if beside then
    close_with_terminal()
  end
  vim.cmd("redraw")
  return true
end

-- called through `nvim --remote-expr`: base64 JSON in and out
function M.rpc(request)
  local ok, result = pcall(function()
    local call = vim.json.decode(vim.base64.decode(request))
    -- a request that waited behind a busy Neovim must not act after the coach gave up
    if type(call.deadline) == "number" and os.time() * 1000 > call.deadline then
      error("The player is busy. Nothing was shown.", 0)
    end
    return methods[call.method](call.params)
  end)
  local reply = ok and { ok = true, result = result } or { ok = false, error = tostring(result) }
  return vim.base64.encode(vim.json.encode(reply))
end

-- :Tap coach
function M.open()
  if not vim.uv.fs_stat(M.dir .. "/node_modules") then
    local message = "tap: the coach is not installed, run: cd %s && npm install"
    return vim.notify(message:format(vim.fn.shellescape(M.dir)), vim.log.levels.ERROR)
  end
  local missing = "tap: could not start " .. M.node .. ", the coach needs Node"
  if vim.fn.executable(M.node) ~= 1 then
    return vim.notify(missing, vim.log.levels.ERROR)
  end
  -- a log that cannot be read does not say that nothing was solved
  local readable, attempt = pcall(newest_attempt)
  if not open_session() and readable and not (attempt and find_puzzle(attempt.puzzle_id)) then
    return vim.notify("tap: open a puzzle with :Tap first, then ask the coach", vim.log.levels.WARN)
  end
  -- a split that is already here is asked again: an empty line does that in the client
  if
    terminal
    and vim.api.nvim_win_is_valid(terminal.win)
    and vim.api.nvim_win_get_tabpage(terminal.win) == vim.api.nvim_get_current_tabpage()
    and vim.api.nvim_win_get_buf(terminal.win) == terminal.buf
    and vim.fn.jobwait({ terminal.job }, 0)[1] == -1
  then
    vim.api.nvim_set_current_win(terminal.win)
    return vim.fn.chansend(terminal.job, "\r")
  end
  local buf = vim.api.nvim_create_buf(false, true)
  -- a split of the whole tab page also works from a float
  local win = vim.api.nvim_open_win(buf, true, { split = "right", win = -1 })
  local command = { M.node, M.dir .. "/src/coach.ts", "--server", vim.v.servername }
  local ok, job = pcall(vim.fn.jobstart, command, { term = true })
  if not ok or job <= 0 then
    vim.api.nvim_win_close(win, true)
    return vim.notify(missing, vim.log.levels.ERROR)
  end
  vim.wo[win][0].winbar = " coach: i to type a question, q closes the suggestion"
  vim.keymap.set("n", "q", close_float, { buffer = buf, nowait = true })
  terminal = { win = win, buf = buf, job = job }
end

return M
