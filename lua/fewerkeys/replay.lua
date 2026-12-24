-- nvim --clean --headless -S replay.lua, only ever under sandbox-exec, with the job file in $FEWERKEYS_JOB
-- types candidate keys into this Neovim and prints what came of them as one line of JSON
local function emit(result)
  -- headless Neovim prints :p and :ls here too, so the result takes the last line
  io.write("\n", vim.json.encode(result))
  io.flush()
  os.exit(0)
end

local function fail(message)
  emit({ error = message })
end

-- one entry per key of Vim notation; a "<" that starts no key name is written <lt>, as nvim_input
-- would otherwise wait for the rest of the name
local function tokenize(text)
  local out, i = {}, 1
  while i <= #text do
    local token = text:match("^<[%a%-]*%-[<>]>", i) or text:match("^<[^<>]+>", i)
    if not token or vim.keycode(token) == token then
      token = text:match("^[^\128-\191][\128-\191]*", i) or text:sub(i, i)
    end
    i = i + #token
    table.insert(out, token == "<" and "<lt>" or token)
  end
  return out
end

-- after these an insert completion menu has to open before the next key, or it never does
local completes = { [vim.keycode("<C-n>")] = true, [vim.keycode("<C-p>")] = true, [vim.keycode("<C-x>")] = true }

local function replay()
  local job = vim.json.decode(table.concat(vim.fn.readfile(vim.env.FEWERKEYS_JOB), "\n"))

  -- before any key is typed: a write outside the temp folder must not work
  local canary = io.open(job.canary, "w")
  if canary then
    canary:close()
    fail("the sandbox is not enforced")
  end

  if vim.fn.keytrans(vim.keycode(job.keys)):find("<[%u%-]*C%-[%u%-]*C>") then
    fail("Refused: <C-c> cannot be replayed, use <Esc>.")
  end

  local lua_dir = vim.fn.fnamemodify(debug.getinfo(1, "S").source:match("^@(.*)"), ":p:h:h")
  package.path = lua_dir .. "/?.lua;" .. package.path
  local keys = require("fewerkeys.keys")
  local puzzle = require("fewerkeys.puzzle")

  -- the keys get no way to call into C: past the preloader and the two Lua loaders are the C ones
  package.loaded.ffi, package.preload.ffi, package.loadlib = nil, nil, nil
  for i = #package.loaders, 4, -1 do
    package.loaders[i] = nil
  end
  -- nor a fresh Lua state, where all of that is back; vim.loop and "luv" are this same table
  vim.uv.new_thread, vim.uv.new_work = nil, nil

  local function nothing() return true end
  local function empty() return { {}, "v" } end
  vim.g.clipboard = { name = "none", copy = { ["+"] = nothing, ["*"] = nothing }, paste = { ["+"] = empty, ["*"] = empty } }

  local options = job.options
  -- with cmdheight 0 every error message holds the replay up for a second; one more screen line keeps the windows
  if options.cmdheight == 0 then
    options.cmdheight, options.lines = 1, (options.lines or vim.o.lines) + 1
  end
  -- the player's helpers are Lua functions or programs that are not here: gq and = must then do nothing
  local function set(name)
    return (options[name] or "") ~= ""
  end
  if set("formatexpr") or set("formatprg") then
    -- not 0 while typing, so that text still wraps at 'textwidth'
    options.formatexpr, options.formatprg = "mode() =~# '^[iR]'", ""
  end
  if set("equalprg") or set("indentexpr") then
    -- -1 keeps the indent a line has
    options.equalprg, options.indentexpr = "", "-1"
  end
  -- the screen's size first, as other options are checked against it; one that cannot be set is left out
  local names = vim.tbl_keys(options)
  local function rank(name)
    return (name == "lines" or name == "columns") and 0 or 1
  end
  table.sort(names, function(a, b)
    if rank(a) ~= rank(b) then
      return rank(a) < rank(b)
    end
    return a < b
  end)
  for _, name in ipairs(names) do
    pcall(function()
      vim.o[name] = options[name]
    end)
  end
  -- its messages can hold the replay up, and it moves no cursor
  vim.o.showmode = false
  -- a statuscolumn that calls code which is not here: Neovim's own columns take its place
  local column = vim.o.statuscolumn
  if column:find("^%%!") or column:find("v:lua", 1, true) or column:find("%%{[^}]*%(") then
    vim.o.statuscolumn = ""
  end
  -- a key that starts a mapping (g) is only counted once Neovim stops waiting for the rest of it
  vim.o.timeoutlen = 30

  -- the windows of a puzzle, as session.lua opens them: they decide what <C-w>, L and <C-d> do
  local function scratch(lines, syntax)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].bufhidden = "wipe"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = "fewerkeys"
    if syntax then
      vim.bo[buf].syntax = syntax
    end
    local undolevels = vim.bo[buf].undolevels
    vim.bo[buf].undolevels = -1
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].undolevels = undolevels
    return buf
  end

  local buf = scratch(puzzle.split_lines(job.start), job.syntax)
  local target = scratch(puzzle.split_lines(job.target), job.syntax)
  local header = { job.title or "", "" }
  vim.list_extend(header, vim.split(job.prompt or "", "\n", { plain = true }))
  local header_buf = scratch(header)
  vim.bo[target].modifiable = false
  vim.bo[target].readonly = true
  vim.bo[header_buf].modifiable = false

  vim.cmd("tab sbuffer " .. buf)
  local win = vim.api.nvim_get_current_win()
  local target_win = vim.api.nvim_open_win(target, false, { split = "right", win = win })
  local header_win = vim.api.nvim_open_win(header_buf, false, { split = "above", win = -1 })
  vim.wo[win][0].winbar = " keys: 0"
  vim.wo[target_win][0].winbar = " target"
  local wo = vim.wo[header_win][0]
  wo.wrap, wo.linebreak, wo.winfixheight = true, true, true
  wo.number, wo.relativenumber, wo.cursorline, wo.list = false, false, false, false
  wo.signcolumn, wo.foldcolumn, wo.statuscolumn, wo.winbar = "no", "0", "", ""
  vim.api.nvim_win_set_height(header_win, vim.api.nvim_win_text_height(header_win, {}).all)
  vim.api.nvim_win_set_cursor(win, { job.cursor.line + 1, job.cursor.col })

  -- unfinished: what was true when the keys ran out in the middle of a command
  local log, waits, unfinished = { keys = {} }, 0, nil
  -- the keys still to type, what Neovim has not yet taken of the last batch, and whether that batch
  -- ended with a completion key
  local tokens, at, rest, cut = tokenize(job.keys), 1, "", false
  -- which of them complete, read now: send() also runs in a timer, where keycode() is not allowed
  local completion = vim.tbl_map(function(token)
    return completes[vim.keycode(token)] or false
  end, tokens)

  vim.on_key(function(_, typed)
    waits = 0
    local here
    if vim.fn.getcmdwintype() ~= "" then
      here = vim.fn.win_getid(vim.fn.winnr("#")) == win
    else
      here = vim.api.nvim_get_current_buf() == buf
    end
    if typed ~= "" and here and not unfinished then
      keys.record(log, typed, 0)
    end
  end, vim.api.nvim_create_namespace("fewerkeys_replay"))

  local function left()
    return rest ~= "" or at <= #tokens
  end

  -- in a completion menu, or on the command line, where one can be open too ("v": virtual replace)
  local function completing()
    local mode = vim.api.nvim_get_mode().mode
    return mode:find("^[iR]v?[cx]") ~= nil or mode:find("^c") ~= nil
  end

  -- as many keys as can be typed at once: up to a completion key, and one at a time after <C-x>
  local function send()
    waits = 0
    if rest == "" then
      local first, single = at, vim.api.nvim_get_mode().mode:find("^[iR]v?x") ~= nil
      repeat
        cut = single or completion[at]
        at = at + 1
      until cut or at > #tokens
      rest = table.concat(tokens, "", first, at - 1)
    end
    rest = rest:sub(vim.api.nvim_input(rest) + 1)
  end

  local function finish()
    local lines = vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_lines(buf, 0, -1, false) or {}
    local mode = unfinished and unfinished.mode or vim.api.nvim_get_mode().mode
    local solved = not unfinished
      and mode == "n"
      and vim.api.nvim_get_current_buf() == buf
      and puzzle.matches(lines, puzzle.split_lines(job.target))
    local result = { solved = solved, count = unfinished and unfinished.count or #log.keys }
    if not solved then
      result.text = vim.fn.strcharpart(table.concat(lines, "\n"), 0, 10000)
      result.mode = mode
    end
    emit(result)
  end

  local function guard(fn)
    return function()
      local ok, err = pcall(fn)
      if not ok then
        fail("the replay failed: " .. tostring(err))
      end
    end
  end

  -- every command so far is finished. Acting from the main loop matters: the command-line window
  -- reports SafeState after its <CR>, before the command has run.
  local queued = false
  local step = guard(function()
    queued = false
    -- "S": a command is still at work (:sleep lets this run), and SafeState will come again
    if vim.fn.getchar(1) ~= 0 or vim.fn.state():find("S") then
      return
    end
    if left() then
      send()
    else
      finish()
    end
  end)
  vim.api.nvim_create_autocmd("SafeState", {
    callback = function()
      if not queued then
        queued = true
        vim.schedule(step)
      end
    end,
  })

  -- SafeState does not come while a command waits for its next key, so look for that too.
  -- A command that is merely slow (:sleep) is neither blocking nor in the "o" state.
  -- waiting for a key: blocking, or in the "o" state (d, "a). Both calls made here directly are
  -- allowed in a timer, and input sent from a scheduled callback does not end a pending operator.
  local pending = false
  -- SafeState does not come during a completion either. A scheduled callback runs only once Neovim
  -- waits for input, so the menu is ready then
  local ready = guard(function()
    if (cut or not left()) and vim.fn.getchar(1) == 0 and completing() then
      if left() then
        send()
      else
        finish()
      end
    end
  end)
  vim.uv.new_timer():start(5, 5, function()
    if cut or not left() then
      vim.schedule(ready)
    end
  end)

  vim.uv.new_timer():start(20, 20, guard(function()
    if at == 1 then
      return
    end
    local mode = vim.api.nvim_get_mode()
    waits = (mode.blocking or pending) and waits + 1 or 0
    pending = false
    vim.schedule(function()
      pending = vim.fn.state():find("o") ~= nil
    end)
    if waits < 5 then
      return
    end
    if left() then
      return send()
    end
    waits, unfinished = 0, unfinished or { mode = mode.mode, count = #log.keys }
    vim.api.nvim_input("<C-c>")
  end))
end

local ok, err = pcall(replay)
if not ok then
  fail("the replay failed: " .. tostring(err))
end
