local keys = require("fewerkeys.keys")
local puzzle = require("fewerkeys.puzzle")

local M = {}

-- the running puzzle, or nil
M.current = nil

local function now()
  return vim.uv.hrtime() / 1e6
end

local function disable_which_key()
  pcall(function()
    local disabled = require("which-key.config").disable.ft
    if not vim.tbl_contains(disabled, "fewerkeys") then
      table.insert(disabled, "fewerkeys")
    end
  end)
end

-- the command-line window has filetype "vim" or none, so give it the excluded one
local function exclude_cmdwin(buf)
  pcall(function()
    local bufs = require("which-key.buf").bufs
    local triggers = require("which-key.triggers")
    -- which-key attached when the window was entered; its triggers would swallow keys once excluded
    for _, mode in pairs(bufs[buf] and bufs[buf].modes or {}) do
      triggers.suspended[mode] = nil
      triggers.detach(mode)
    end
    bufs[buf] = nil
    -- without noautocmd the vim ftplugin is undone, and with it 'iskeyword' and the ]] maps
    vim.cmd("noautocmd setlocal filetype=fewerkeys")
  end)
end

-- run what in_normal_mode() put off, once
function M.resume()
  local fn = M.pending
  M.pending = nil
  if fn then
    fn()
  end
end

-- leaving insert, visual or operator-pending mode only takes effect once the caller returns,
-- so queue the exit ahead of any typed keys and run `fn` after it
local function in_normal_mode(fn)
  local mode = vim.api.nvim_get_mode().mode
  if mode == "n" or mode == "nt" then
    return fn()
  end
  M.pending = fn
  local queued = "<C-\\><C-n><Cmd>lua require('fewerkeys.session').resume()<CR>"
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(queued, true, true, true), "ni", false)
  -- an error from a pending operator throws away queued keys, so also resume from the main loop
  vim.schedule(M.resume)
end

-- replace the text without leaving an undo step behind
local function set_text(buf, lines)
  local undolevels = vim.bo[buf].undolevels
  vim.bo[buf].modifiable = true
  vim.bo[buf].undolevels = -1
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = undolevels
end

local function scratch(lines, syntax)
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.b[buf].completion = false
  vim.b[buf].minipairs_disable = true
  vim.b[buf].autoformat = false
  vim.bo[buf].filetype = "fewerkeys"
  if syntax then
    vim.bo[buf].syntax = syntax
  end
  set_text(buf, lines)
  return buf
end

local function last_ms(s)
  return #s.keys > 0 and s.keys[#s.keys].ms_since_first_key or 0
end

local press_esc = "text matches: press <Esc>"

-- what keeps the puzzle from being solved, compared as puzzle.matches does
function M.missing(s)
  local lines = vim.api.nvim_buf_get_lines(s.buf, 0, -1, false)
  local target = s.puzzle.target_lines
  if puzzle.matches(lines, target) then
    return press_esc
  end
  -- trailing blank lines do not count
  local function length(text)
    local n = #text
    while n > 0 and puzzle.matches({ text[n] }, {}) do
      n = n - 1
    end
    return n
  end
  local have, want = length(lines), length(target)
  local i = 1
  while i <= have and i <= want and puzzle.matches({ lines[i] }, { target[i] }) do
    i = i + 1
  end
  local what = i > have and "is missing" or i > want and "is extra" or "differs"
  return ("not solved: line %d %s"):format(i, what)
end

local function update_status(s)
  if not vim.api.nvim_win_is_valid(s.play_win) then
    return
  end
  local ms = s.solved and last_ms(s) or (s.started and now() - s.started or 0)
  local status = (" keys: %d  time: %.1fs"):format(#s.keys, ms / 1000)
  if not s.solved and #s.keys > 0 then
    local message = M.missing(s)
    if message ~= press_esc or vim.api.nvim_get_mode().mode ~= "n" then
      -- a narrow window cuts the message, not the keys and time
      -- short enough to show whole in 40 columns
      status = status .. "%< " .. message:gsub("^.-: ", ""):gsub(" is ", " ")
    end
  end
  if vim.wo[s.play_win].winbar ~= status then
    pcall(function()
      vim.wo[s.play_win][0].winbar = status
    end)
  end
end

local function fit_header(s)
  if vim.api.nvim_win_is_valid(s.header_win) then
    pcall(vim.api.nvim_win_set_height, s.header_win, vim.api.nvim_win_text_height(s.header_win, {}).all)
  end
end

local function close_window(win)
  if not vim.api.nvim_win_is_valid(win) then
    return
  end
  if not pcall(vim.api.nvim_win_close, win, true) then
    -- the last window cannot be closed
    vim.api.nvim_win_call(win, function()
      vim.cmd("enew")
    end)
  end
end

local function close_float(s)
  if s.float_win then
    close_window(s.float_win)
    s.float_win = nil
  end
end

function M.stop(s, deferred)
  if s.stopped then
    return
  end
  s.stopped = true
  if M.current == s then
    M.current = nil
  end
  vim.on_key(nil, s.ns)
  s.timer:stop()
  s.timer:close()
  vim.api.nvim_del_augroup_by_id(s.group)

  local function close()
    close_float(s)
    for _, win in ipairs({ s.header_win, s.target_win, s.play_win }) do
      -- leave a window alone if the user has put something else in it
      if vim.api.nvim_win_is_valid(win) and vim.tbl_contains(s.bufs, vim.api.nvim_win_get_buf(win)) then
        close_window(win)
      end
    end
    for _, buf in ipairs(s.bufs) do
      if vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  end
  -- windows cannot be closed from inside the autocommand that reports one closing
  if deferred then
    vim.schedule(close)
  else
    close()
  end
end

local function reset(s)
  if s.stopped then
    return
  end
  close_float(s)
  s.keys, s.started, s.solved, s.swallow_q = {}, nil, false, false
  s.before, s.colon = 0, nil
  set_text(s.buf, s.puzzle.start_lines)
  vim.api.nvim_set_current_win(s.play_win)
  vim.api.nvim_win_set_cursor(s.play_win, { s.puzzle.cursor.line + 1, s.puzzle.cursor.col })
  update_status(s)
end

function M.retry(s)
  in_normal_mode(function()
    reset(s)
  end)
end

local function save(attempt)
  local ok, err = pcall(function()
    local dir = vim.fn.stdpath("data") .. "/fewerkeys"
    vim.fn.mkdir(dir, "p")
    assert(vim.fn.writefile({ vim.json.encode(attempt) }, dir .. "/attempts.jsonl", "a") == 0, "write failed")
  end)
  if not ok then
    vim.notify("fewerkeys: could not save the attempt: " .. tostring(err), vim.log.levels.ERROR)
  end
end

local function show_result(s)
  local log = vim.tbl_map(function(k)
    return k.key
  end, s.keys)
  local buf = scratch({
    "keys: " .. #s.keys,
    ("time: %.1fs"):format(last_ms(s) / 1000),
    "",
    table.concat(log),
    "",
    "r retry   q close",
  })
  vim.bo[buf].modifiable = false
  table.insert(s.bufs, buf)

  local width = math.max(1, math.min(60, vim.o.columns - 4))
  s.float_win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    width = width,
    height = 1,
    row = math.floor(vim.o.lines / 4),
    col = math.floor((vim.o.columns - width) / 2),
    style = "minimal",
    border = "rounded",
    title = " Solved ",
  })
  vim.wo[s.float_win][0].wrap = true
  local height = vim.api.nvim_win_text_height(s.float_win, {}).all
  vim.api.nvim_win_set_height(s.float_win, math.max(1, math.min(height, vim.o.lines - 4)))

  vim.keymap.set("n", "r", function()
    M.retry(s)
  end, { buffer = buf, nowait = true })
  vim.keymap.set("n", "q", function()
    -- this q was meant to end the recording that the solve already stopped
    if s.swallow_q then
      s.swallow_q = false
      return
    end
    M.stop(s)
  end, { buffer = buf, nowait = true })
end

local function check(s)
  if s.solved or vim.api.nvim_get_current_buf() ~= s.buf or vim.api.nvim_get_mode().mode ~= "n" then
    return
  end
  if not puzzle.matches(vim.api.nvim_buf_get_lines(s.buf, 0, -1, false), s.puzzle.target_lines) then
    return
  end
  s.solved = true
  if vim.fn.reg_recording() ~= "" then
    vim.cmd("normal! q")
    s.swallow_q = true
  end
  vim.bo[s.buf].modifiable = false
  -- SafeState does not redraw on its own, so open the result from the main loop
  vim.schedule(function()
    if s.stopped or not s.solved then
      return
    end
    update_status(s)
    save({
      puzzle_id = s.puzzle.id,
      solved_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      ms = last_ms(s),
      count = #s.keys,
      keys = s.keys,
    })
    show_result(s)
  end)
end

-- the play buffer, or the command-line window opened from it
local function in_play(s)
  if vim.fn.getcmdwintype() ~= "" then
    return vim.fn.win_getid(vim.fn.winnr("#")) == s.play_win
  end
  return vim.api.nvim_get_current_buf() == s.buf
end

local function count_keys(s)
  local reported = false
  vim.on_key(function(_, typed)
    -- an error that escapes would make Neovim drop the callback
    local ok, err = pcall(function()
      if typed ~= "" and not s.solved and in_play(s) then
        -- where a command line opened by these keys begins
        s.before = #s.keys
        keys.record(s, typed, now())
      end
    end)
    if not ok and not reported then
      reported = true
      vim.schedule(function()
        vim.notify("fewerkeys: key counting failed, the count may be low: " .. tostring(err), vim.log.levels.ERROR)
      end)
    end
  end, s.ns)
end

local writes = { write = true, wq = true, xit = true, update = true }

local function parse(line)
  local ok, command = pcall(vim.api.nvim_parse_cmd, line, {})
  return ok and command or nil
end

local function is_write(command)
  return command ~= nil and writes[command.cmd] and #command.args == 0 and #(command.range or {}) == 0
end

local function refuse(message)
  vim.schedule(function()
    vim.notify(("fewerkeys: %s (no :w needed)"):format(message), vim.log.levels.WARN)
  end)
end

-- a puzzle has no file: answer :w with what is missing instead of E382
local function refuse_write(s)
  if s.solved or vim.v.event.abort or vim.v.event.cmdtype ~= ":" or vim.api.nvim_get_current_buf() ~= s.buf then
    return
  end
  if not is_write(parse(vim.fn.getcmdline())) then
    return
  end
  -- vim.v.event is a copy in Lua
  vim.cmd("let v:event.abort = v:true")
  refuse(M.missing(s))
end

-- what the play buffer's copy of a <Cmd>w<CR> mapping does instead of writing
function M.save_key()
  local s = M.current
  if not s or s.solved then
    return
  end
  local message = M.missing(s)
  -- text that matches needs no message: the rest of the mapping leaves the mode and solves it
  if message ~= press_esc then
    refuse(message)
  end
end

-- <Cmd> mappings never reach CmdlineLeave, so the play buffer gets copies without the write
local function map_saves(s)
  for _, mode in ipairs({ "n", "i", "x", "s" }) do
    for _, map in ipairs(vim.api.nvim_get_keymap(mode)) do
      local command, rest = (map.rhs or ""):match("^<[Cc][Mm][Dd]>(.-)<[Cc][Rr]>(.*)$")
      if command and map.expr == 0 and not command:find("|", 1, true) and is_write(parse(command)) then
        local rhs = "<Cmd>lua require('fewerkeys.session').save_key()<CR>" .. rest
        vim.api.nvim_buf_set_keymap(s.buf, mode, map.lhs, rhs, {
          noremap = map.noremap == 1,
          silent = map.silent == 1,
          nowait = map.nowait == 1,
          desc = map.desc,
        })
      end
    end
  end
end

-- :FewerKeys commands steer the plugin, so their keys leave the attempt again (D070)
local function uncount_command(s)
  local before = s.colon
  s.colon = nil
  if not before or s.solved or vim.v.event.abort then
    return
  end
  local command = parse(vim.fn.getcmdline())
  if not command or command.cmd ~= "FewerKeys" then
    return
  end
  for i = #s.keys, before + 1, -1 do
    s.keys[i] = nil
  end
  if #s.keys == 0 then
    s.started = nil
  end
end

local function watch(s)
  vim.api.nvim_create_autocmd("CmdlineEnter", {
    group = s.group,
    callback = function()
      -- a command line run by a macro was not typed
      if vim.v.event.cmdtype == ":" and vim.api.nvim_get_current_buf() == s.buf and vim.fn.reg_executing() == "" then
        s.colon = s.before
      end
    end,
  })
  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = s.group,
    callback = function()
      if vim.v.event.cmdtype == ":" then
        uncount_command(s)
        refuse_write(s)
      end
    end,
  })
  vim.api.nvim_create_autocmd("SafeState", {
    group = s.group,
    callback = function()
      check(s)
    end,
  })
  vim.api.nvim_create_autocmd("CmdwinEnter", {
    group = s.group,
    callback = function(args)
      s.colon = nil
      if in_play(s) then
        exclude_cmdwin(args.buf)
      end
    end,
  })
  vim.api.nvim_create_autocmd("WinClosed", {
    group = s.group,
    callback = function(args)
      local win = tonumber(args.match)
      if win == s.play_win or win == s.target_win or win == s.header_win then
        M.stop(s, true)
      end
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = s.group,
    buffer = s.buf,
    callback = function()
      M.stop(s, true)
    end,
  })
  vim.api.nvim_create_autocmd("VimResized", {
    group = s.group,
    callback = function()
      fit_header(s)
    end,
  })
end

local function open(p)
  if M.current then
    M.stop(M.current)
  end

  -- must happen before any puzzle buffer is entered, or which-key swallows keys
  disable_which_key()

  local header = { p.title, "" }
  vim.list_extend(header, vim.split(p.prompt, "\n", { plain = true }))

  local s = { puzzle = p, keys = {}, solved = false }
  s.buf = scratch(p.start_lines, p.syntax)
  local target = scratch(p.target_lines, p.syntax)
  local header_buf = scratch(header)
  vim.bo[target].modifiable = false
  vim.bo[target].readonly = true
  vim.bo[header_buf].modifiable = false
  s.bufs = { s.buf, target, header_buf }
  map_saves(s)

  vim.cmd("tab sbuffer " .. s.buf)
  s.play_win = vim.api.nvim_get_current_win()
  s.target_win = vim.api.nvim_open_win(target, false, { split = "right", win = s.play_win })
  s.header_win = vim.api.nvim_open_win(header_buf, false, { split = "above", win = -1 })

  vim.wo[s.target_win][0].winbar = " target (checked automatically)"
  local wo = vim.wo[s.header_win][0]
  wo.wrap, wo.linebreak, wo.winfixheight = true, true, true
  wo.number, wo.relativenumber, wo.cursorline, wo.list = false, false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.winbar = "no", "0", "", ""
  fit_header(s)

  s.ns = vim.api.nvim_create_namespace("")
  s.group = vim.api.nvim_create_augroup("fewerkeys_session_" .. s.ns, {})
  s.timer = vim.uv.new_timer()
  M.current = s

  watch(s)
  count_keys(s)
  s.timer:start(
    100,
    100,
    vim.schedule_wrap(function()
      if not s.stopped then
        update_status(s)
      end
    end)
  )
  M.retry(s)
end

function M.open(p)
  in_normal_mode(function()
    open(p)
  end)
end

return M
