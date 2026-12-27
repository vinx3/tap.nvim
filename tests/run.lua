-- nvim --headless -u NONE -l tests/run.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local fixtures = root .. "/tests/fixtures"
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")

local passed, failed, ch = 0, 0, nil

local function finish(code)
  if ch then
    pcall(vim.fn.jobstop, ch)
  end
  vim.fn.delete(tmp, "rf")
  io.write(("\n%d passed, %d failed\n"):format(passed, failed))
  os.exit(code)
end

vim.uv.new_timer():start(55000, 0, function()
  io.write("\nwatchdog: suite exceeded 55 seconds\n")
  failed = failed + 1
  io.write(("%d passed, %d failed\n"):format(passed, failed))
  os.exit(1)
end)

local function lua(code, ...)
  return vim.rpcrequest(ch, "nvim_exec_lua", code, { ... })
end

local function input(keys)
  vim.rpcrequest(ch, "nvim_input", keys)
end

local function cmd(command)
  vim.rpcrequest(ch, "nvim_command", command)
end

local function eq(expected, actual, what)
  if not vim.deep_equal(expected, actual) then
    error(("%s: expected %s, got %s"):format(what, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function wait_for(what, fn)
  if not vim.wait(2000, fn, 10) then
    error("timed out waiting for " .. what, 2)
  end
end

local function start(opts)
  if ch then
    vim.fn.jobstop(ch)
  end
  vim.fn.delete(tmp, "rf")
  vim.fn.mkdir(tmp, "p")
  ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-n", "-i", "NONE" }, {
    rpc = true,
    env = { XDG_DATA_HOME = tmp },
  })
  lua([[
    local root = ...
    vim.o.columns, vim.o.lines = 80, 40
    vim.opt.runtimepath:prepend(root)
    vim.cmd("syntax on")
    vim.cmd("runtime plugin/tap.lua")
    _G.notes = {}
    vim.notify = function(msg, level) table.insert(_G.notes, { msg = msg, level = level }) end
  ]], root)
  if not (opts and opts.no_setup) then
    lua([[require("tap").setup({ puzzle_dirs = { ... } })]], fixtures)
  end
end

local function state()
  return lua([[
    local s = require("tap.session").current
    if not s then return { open = false } end
    local keys = vim.tbl_map(function(k) return k.key end, s.keys)
    return {
      open = true,
      id = s.puzzle.id,
      solved = s.solved,
      keys = keys,
      count = #keys,
      lines = vim.api.nvim_buf_get_lines(s.buf, 0, -1, false),
      mode = vim.api.nvim_get_mode().mode,
    }
  ]])
end

local function open(id)
  cmd("Tap " .. id)
  wait_for("puzzle " .. id, function()
    local s = state()
    return s.open and s.id == id and s.count == 0
  end)
end

local function attempts()
  local path = tmp .. "/nvim/tap/attempts.jsonl"
  if vim.fn.filereadable(path) == 0 then
    return {}
  end
  return vim.tbl_map(vim.json.decode, vim.fn.readfile(path))
end

-- wait until the first line, mode and key count are reached, then assert the exact count
local function typed(keys, line, count)
  input(keys)
  local s
  local ok = vim.wait(2000, function()
    s = state()
    return (not line or s.lines[1] == line) and s.mode == "n" and s.count >= count
  end, 10)
  if not ok then
    error(("%s: line %q, mode %s, count %d"):format(keys, s.lines[1], s.mode, s.count), 2)
  end
  eq(count, s.count, "count for " .. keys)
  return s
end

local function test(name, fn, opts)
  local ok, err = pcall(function()
    start(opts)
    fn()
  end)
  if ok then
    passed = passed + 1
    io.write("ok   " .. name .. "\n")
  else
    failed = failed + 1
    io.write("FAIL " .. name .. "\n     " .. tostring(err):gsub("\n", "\n     ") .. "\n")
  end
end

test("puzzle buffers load no ftplugin or syntax of their own", function()
  -- Neovim ships both for filetype tap, the test output format
  lua([[vim.cmd("filetype plugin on | syntax on")]])
  open("plain")
  local got = lua([[
    return vim.tbl_map(function(w)
      local b = vim.api.nvim_win_get_buf(w)
      return { vim.b[b].did_ftplugin ~= nil, vim.b[b].current_syntax == "tapVerboseOutput" }
    end, vim.api.nvim_tabpage_list_wins(0))
  ]])
  eq({ { false, false }, { false, false }, { false, false } }, got, "did_ftplugin, tap syntax")
end)

test("count: ihi<Esc> = 4", function()
  open("plain")
  typed("ihi<Esc>", "hihello world", 4)
end)

test("count: gUiw = 4", function()
  open("plain")
  local s = typed("gUiw", "HELLO world", 4)
  eq({ "g", "U", "i", "w" }, s.keys, "keys")
end)

test("count: mapping gz -> dwix<Esc> = 2", function()
  lua([[vim.keymap.set("n", "gz", "dwix<Esc>")]])
  open("plain")
  typed("gz", "xworld", 2)
end)

test("count: qaxq@a = 6", function()
  open("plain")
  typed("qaxq@a", "llo world", 6)
end)

test("count: <C-a>, <Del>, typed < and é = 1 each", function()
  open("plain")
  for _, case in ipairs({ { "<C-a>", "<C-A>" }, { "<Del>", "<Del>" }, { "<lt>", "<lt>" } }) do
    input(case[1])
    wait_for(case[1], function()
      return state().count >= 1
    end)
    eq({ case[2] }, state().keys, case[1])
    input("<Esc>")
    wait_for("<Esc>", function()
      return state().count == 2
    end)
    cmd("Tap retry")
  end
  local s = typed("ié<Esc>", "éhello world", 3)
  eq({ "i", "é", "<Esc>" }, s.keys, "keys")
end)

test("count: mapped <M-x> = 1", function()
  lua([[vim.keymap.set("n", "<M-x>", "x")]])
  open("plain")
  local s = typed("<M-x>", "ello world", 1)
  eq({ "<M-x>" }, s.keys, "keys")
end)

-- Neovim itself reads an unmapped Alt chord as <Esc> then the key (:h i_ALT)
test("count: unmapped <M-x> = 2 (<Esc>, x)", function()
  open("plain")
  local s = typed("<M-x>", "ello world", 2)
  eq({ "<Esc>", "x" }, s.keys, "keys")
end)

test("keys.split: one token per key", function()
  local got = lua([[
    local split = require("tap.keys").split
    local function termcodes(k) return vim.api.nvim_replace_termcodes(k, true, true, true) end
    local out = {}
    -- on_key hands over multibyte text as plain UTF-8
    for _, typed in ipairs({ "iw", termcodes("<M-x>"), termcodes("<M->>"), "<é…", termcodes(" <CR>") }) do
      table.insert(out, split(typed))
    end
    -- these names cannot all be built with termcodes, so feed them as keytrans would render them
    local keytrans = vim.fn.keytrans
    vim.fn.keytrans = function(t) return t end
    table.insert(out, split("<LeftMouse><2-LeftMouse><LeftRelease><LeftDrag><MouseMove><X1Mouse>x"))
    table.insert(out, split("<ScrollWheelUp><C-ScrollWheelDown><FocusGained><FocusLost><Ignore>y"))
    vim.fn.keytrans = keytrans
    return out
  ]])
  local want = {
    { "i", "w" }, { "<M-x>" }, { "<M->>" }, { "<lt>", "é", "…" }, { "<Space>", "<CR>" }, { "x" }, { "y" },
  }
  eq(want, got, "split")
end)

test("count: command-line keys count, mouse and the target window do not", function()
  open("plain")
  typed(":s/h/H<CR>", "Hello world", 7)
  cmd("Tap retry")
  vim.rpcrequest(ch, "nvim_input_mouse", "wheel", "up", "", 0, 10, 10)
  typed("<Ignore>x", "ello world", 1)
  cmd("Tap retry")
  input("<C-w>l")
  wait_for("target window", function()
    return lua([[return vim.api.nvim_get_current_win() == require("tap.session").current.target_win]])
  end)
  input("j")
  wait_for("cursor in target", function()
    return lua([[return vim.api.nvim_win_get_cursor(0)[1] ]]) == 1
  end)
  eq(2, state().count, "count after leaving the play buffer")
end)

test("keys carry ms since the first key", function()
  open("plain")
  input("l")
  wait_for("first key", function()
    return state().count == 1
  end)
  vim.wait(60)
  typed("l", nil, 2)
  local ms = lua([[
    return vim.tbl_map(function(k) return k.ms_since_first_key end, require("tap.session").current.keys)
  ]])
  eq(0, ms[1], "first ms")
  assert(ms[2] >= 50 and ms[2] < 2000, "second ms " .. ms[2])
  wait_for("live status", function()
    local bar = lua([[return vim.wo[require("tap.session").current.play_win].winbar]])
    return bar:match("keys: 2") and bar:match("time: %d+%.%ds")
  end)
end)

-- a two-line puzzle of its own, to reach every kind of difference
local function open_say()
  local dir = tmp .. "/say"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile({ vim.json.encode({
    id = "say",
    title = "Say",
    prompt = "Shout the second word.",
    start = "one\ntwo",
    target = "one\nTWO",
    cursor = { line = 0, col = 0 },
  }) }, dir .. "/say.json")
  lua([[require("tap").setup({ puzzle_dirs = { ... } })]], dir)
  open("say")
end

local function winbar()
  return lua([[return vim.wo[require("tap.session").current.play_win].winbar]])
end

local function status_says(keys, message)
  cmd("Tap retry")
  wait_for("retry", function()
    local s = state()
    return s.count == 0 and s.mode == "n"
  end)
  input(keys)
  local ok = vim.wait(2000, function()
    return vim.endswith(winbar(), message)
  end, 10)
  if not ok then
    error(("%s: winbar %q does not end with %q"):format(keys, winbar(), message), 2)
  end
  assert(winbar():match("^ keys: %d+  time: %d+%.%ds"), winbar())
end

test("winbar: says which line is wrong, only after the first key", function()
  open_say()
  vim.wait(250)
  eq(" keys: 0  time: 0.0s", winbar(), "before any key")
  status_says("x", "line 1 differs")
  status_says("jdd", "line 2 missing")
  status_says("Gox<Esc>", "line 2 differs")
  -- trailing blanks do not count, as in the solve rule
  status_says("A <Esc>", "line 2 differs")
  status_says("Go<Esc>", "line 2 differs")
  status_says("jgUiwox<Esc>", "line 3 extra")
end)

test("winbar: text that matches outside normal mode asks for <Esc>; a solve adds nothing", function()
  open_say()
  input("jciwTWO")
  wait_for("press <Esc>", function()
    return vim.endswith(winbar(), "s%< press <Esc>")
  end)
  input("<Esc>")
  wait_for("solved", function()
    return #attempts() == 1 and winbar():match("^ keys: 8  time: %d+%.%ds$") ~= nil
  end)
end)

test("winbar: a narrow window keeps the keys and the time", function()
  open_say()
  status_says("x", "line 1 differs")
  local shown = lua([[
    local win = require("tap.session").current.play_win
    return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true, maxwidth = 36 }).str
  ]])
  assert(shown:match("^ keys: 1  time: %d+%.%ds") and shown:match("line 1 differs$"), shown)
end)

test("winbar: the target says the check is automatic", function()
  open("plain")
  eq(
    " target (checked automatically)",
    lua([[return vim.wo[require("tap.session").current.target_win].winbar]]),
    "target"
  )
end)

local function notes()
  return lua([[return vim.tbl_map(function(n) return n.msg end, _G.notes)]])
end

local function forget()
  lua([[_G.notes = {} vim.v.errmsg = ""]])
end

local function enter(command)
  input(command .. "<CR>")
  wait_for(command, function()
    return state().mode == "n"
  end)
  vim.wait(50)
end

for _, command in ipairs({ ":w", ":write", ":w!", ":wq", ":x", ":update" }) do
  test(command .. " in an unsolved puzzle: the message instead of E382", function()
    open_say()
    typed("x", "ne", 1)
    forget()
    enter(command)
    eq({ "tap: not solved: line 1 differs (no :w needed)" }, notes(), "notes")
    eq("", lua("return vim.v.errmsg"), "errmsg")
    eq(true, state().open, "still open")
    eq(2 + #command, state().count, "keys still count")
  end)
end

test(":w from insert mode with matching text asks for <Esc>", function()
  open_say()
  input("jciwTWO<C-o>:w<CR>")
  wait_for("note", function()
    return #notes() > 0
  end)
  eq({ "tap: text matches: press <Esc> (no :w needed)" }, notes(), "notes")
  eq("", lua("return vim.v.errmsg"), "errmsg")
end)

test("a cancelled :w, :w name, a range, the target window and :q are left alone", function()
  open_say()
  typed("x", "ne", 1)
  forget()
  enter(":w<Esc>")
  local other = tmp .. "/other.txt"
  enter(":w " .. other)
  eq({ "ne", "two" }, vim.fn.readfile(other), "written")
  enter(":1w")
  input("<C-w>l")
  enter(":w")
  eq({}, notes(), "notes")
  forget()
  input("<C-w>h:q<CR>")
  wait_for("closed", function()
    return not state().open
  end)
  eq({ {}, "" }, { notes(), lua("return vim.v.errmsg") }, "no warning")
end)

test("winbar: at 40 columns both messages are fully visible", function()
  open_say()
  lua([[
    local s = require("tap.session").current
    vim.o.columns = 100
    vim.api.nvim_win_set_width(s.play_win, 40)
  ]])
  local function shown(win)
    return lua([[
      local win = require("tap.session").current[...]
      return {
        vim.api.nvim_win_get_width(win),
        vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str,
      }
    ]], win)
  end
  for _, case in ipairs({
    { ("l"):rep(98) .. "x", "line 1 differs" },
    { ("l"):rep(96) .. "jdd", "line 2 missing" },
  }) do
    status_says(case[1], case[2])
    lua([[require("tap.session").current.started = vim.uv.hrtime() / 1e6 - 99000]])
    wait_for("a long time", function()
      return winbar():find("time: 99.", 1, true) ~= nil
    end)
    local got = shown("play_win")
    eq(40, got[1], "play width")
    assert(got[2]:match("^ keys: 99  time: 99%.%ds ") and vim.endswith(vim.trim(got[2]), case[2]), got[2])
  end
  lua([[vim.api.nvim_win_set_width(require("tap.session").current.target_win, 40)]])
  local got = shown("target_win")
  eq({ 40, " target (checked automatically)" }, { got[1], (got[2]:gsub("%s+$", "")) }, "target")
end)

-- LazyVim's save key, and other spellings of it
local function map_saves()
  lua([[
    vim.keymap.set({ "i", "x", "n", "s" }, "<C-s>", "<cmd>w<cr><esc>", { desc = "Save File" })
    vim.keymap.set("n", "<F2>", "<Cmd>update!<CR>")
    vim.keymap.set("n", "<F3>", "<cmd>x<cr>ix<esc>")
    vim.keymap.set("n", "<F4>", "<CMD>wq!<CR>")
    vim.keymap.set("n", "<F5>", "<Cmd>write<CR>", { silent = true })
  ]])
end

local refusal = "tap: not solved: line 1 differs (no :w needed)"

for _, case in ipairs({
  { "normal", "x<C-s>", 2 },
  { "insert", "iz<C-s>", 3 },
  { "visual", "v<C-s>", 2, line = 2 },
  { "select", "gh<C-s>", 3, line = 2 },
  { "<Cmd>update!", "x<F2>", 2 },
  { "<cmd>x, then the rest runs", "<F3>", 1, "xone", line = 2 },
  { "<CMD>wq!", "x<F4>", 2 },
  { "<Cmd>write", "x<F5>", 2 },
}) do
  test("save mapping, " .. case[1] .. ": the message instead of E382, one key", function()
    map_saves()
    open_say()
    forget()
    input(case[2])
    wait_for("note", function()
      return #notes() > 0
    end)
    vim.wait(50)
    local s = state()
    eq({ (refusal:gsub("line 1", "line " .. (case.line or 1))) }, notes(), "notes")
    eq({ "", "n", case[3] }, { lua("return vim.v.errmsg"), s.mode, s.count }, "errmsg, mode, count")
    if case[4] then
      eq(case[4], s.lines[1], "the rest of the mapping")
    end
  end)
end

test("save mapping with matching text: no message, its <Esc> solves", function()
  map_saves()
  open_say()
  forget()
  input("jciwTWO<C-s>")
  wait_for("solve", function()
    return #attempts() == 1
  end)
  eq({ {}, "", 8 }, { notes(), lua("return vim.v.errmsg"), attempts()[1].count }, "notes, errmsg, count")
end)

test("save mapping: other buffers and the global mapping are left alone", function()
  map_saves()
  open_say()
  eq("<cmd>w<cr><esc>", lua([[
    for _, map in ipairs(vim.api.nvim_get_keymap("n")) do
      if map.desc == "Save File" then return map.rhs end
    end
  ]]):lower(), "global")
  eq(1, lua([[return vim.fn.maparg("<C-s>", "n", false, true).buffer]]), "play buffer")
  input("<C-w>l")
  wait_for("target", function()
    return lua([[return vim.fn.maparg("<C-s>", "n", false, true).buffer]]) == 0
  end)
end)

local function logged()
  return table.concat(state().keys)
end

test(":Tap commands typed in a puzzle are not counted", function()
  lua([[
    vim.keymap.set("n", "<F6>", ":Tap nothing<CR>")
    vim.keymap.set("n", "gz", ":Tap nothing<CR>")
  ]])
  open_say()
  input("l")
  for _, command in ipairs({
    ":Tap nothing<CR>",
    ":Ta nothing<CR>",
    ":Ta retry now<CR>",
    ":Tax<BS>p nothing<CR>",
    ":silent Tap nothing<CR>",
    "<F6>",
    "gz",
  }) do
    forget()
    input(command)
    wait_for(command, function()
      return #notes() > 0
    end)
    eq("l", logged(), command)
  end
  input("v:Tap nothing<CR>")
  wait_for("from visual", function()
    return logged() == "lv"
  end)
end)

test(":Tap with nothing left: the clock starts at the next key", function()
  open_say()
  forget()
  input(":Tap nothing<CR>")
  wait_for("command", function()
    return #notes() > 0
  end)
  eq(0, state().count, "count")
  vim.wait(300)
  eq(" keys: 0  time: 0.0s", winbar(), "winbar")
  input("x")
  wait_for("key", function()
    return state().count == 1
  end)
  eq(0, lua([[return require("tap.session").current.keys[1].ms_since_first_key]]), "ms")
end)

test("a cancelled :Tap, other commands and :Tap from a macro count as before", function()
  open_say()
  typed(":Tap nothing<Esc>", nil, 13)
  cmd("Tap retry")
  typed(":echo 1<CR>", nil, 8)
  cmd("Tap retry")
  lua([[vim.fn.setreg("a", ":Tap nothing\r")]])
  forget()
  input("@a")
  wait_for("macro", function()
    return #notes() > 0
  end)
  eq("@a", logged(), "macro")
end)

test("callback error is reported once and counting continues", function()
  open("plain")
  lua([[
    local keys = require("tap.keys")
    local split, n = keys.split, 0
    keys.split = function(t) n = n + 1; if n <= 2 then error("boom") end; return split(t) end
  ]])
  typed("llll", nil, 2)
  local notes = lua("return _G.notes")
  local boom = vim.tbl_filter(function(n)
    return n.msg:match("boom") ~= nil
  end, notes)
  eq(1, #boom, "error notifications")
end)

local function solves(id, keys, count)
  open(id)
  input(keys)
  wait_for("solve of " .. id, function()
    return state().solved and #attempts() > 0
  end)
  eq(count, state().count, "count")
  local float = lua([[
    local s = require("tap.session").current
    local win = vim.api.nvim_get_current_win()
    return {
      current = win == s.float_win,
      floating = vim.api.nvim_win_get_config(win).relative ~= "",
      text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"),
      locked = not vim.bo[s.buf].modifiable,
    }
  ]])
  eq(true, float.current and float.floating, "result float is focused")
  eq(true, float.locked, "play buffer locked")
  assert(float.text:match("keys: " .. count) and float.text:match("time: "), float.text)
  input("jjll")
  lua("return 1")
  vim.wait(100)
  eq(1, #attempts(), "attempts after further keys")
  eq(count, state().count, "count after further keys")
  local a = attempts()[1]
  eq(id, a.puzzle_id, "puzzle_id")
  eq(count, a.count, "saved count")
  eq(a.count, #a.keys, "count equals #keys")
  eq(a.ms, a.keys[#a.keys].ms_since_first_key, "ms is that of the last key")
  assert(type(a.solved_at) == "string" and a.solved_at:match("^%d%d%d%d%-%d%d%-%d%dT"), "solved_at")
  return float
end

test("solve: :%s fires once", function()
  local float = solves("substitute", ":%s/foo/bar<CR>", 12)
  assert(float.text:find(":%s/foo/bar<CR>", 1, true), float.text)
end)

test("solve: macro fires once", function()
  solves("macro", "qaA;<Esc>jq2@a", 10)
end)

test("solve: . fires once", function()
  solves("repeat", "x.", 2)
end)

test("solve: insert mode fires only after <Esc>", function()
  open("insert")
  input("A!")
  wait_for("insert text", function()
    local s = state()
    return s.lines[1] == "hello!" and s.mode == "i" and s.count == 2
  end)
  vim.wait(150)
  eq(false, state().solved, "solved in insert mode")
  eq(0, #attempts(), "attempts in insert mode")
  input("<Esc>")
  wait_for("solve", function()
    return #attempts() > 0
  end)
  vim.wait(100)
  eq(1, #attempts(), "attempts")
  eq(3, attempts()[1].count, "count")
end)

test("retry between the solve and the result shows and saves nothing", function()
  open("repeat")
  -- defined after the puzzle's own SafeState handler, so it runs after the solve and before the result
  lua([[
    vim.api.nvim_create_autocmd("SafeState", {
      callback = function()
        local session = require("tap.session")
        if session.current.solved then
          _G.retried = true
          session.retry(session.current)
          return true
        end
      end,
    })
  ]])
  input("x.")
  wait_for("retry", function()
    return lua("return _G.retried == true")
  end)
  vim.wait(100)
  eq(0, #attempts(), "attempts")
  eq(3, lua("return #vim.api.nvim_tabpage_list_wins(0)"), "no result window")
  eq(false, state().solved, "solved")
  eq({ "xxab" }, state().lines, "text")
end)

test("result: r retries, a second solve appends, q closes", function()
  local before = lua("return vim.on_key()")
  solves("repeat", "x.", 2)
  input("r")
  wait_for("retry", function()
    local s = state()
    return not s.solved and s.count == 0
  end)
  eq({ "xxab" }, state().lines, "text")
  local floats = lua([[
    local function floating(w) return vim.api.nvim_win_get_config(w).relative ~= "" end
    return #vim.tbl_filter(floating, vim.api.nvim_list_wins())
  ]])
  eq(0, floats, "floats closed")
  input("xx")
  wait_for("second solve", function()
    return #attempts() == 2
  end)
  input("q")
  wait_for("close", function()
    return not state().open
  end)
  eq(1, lua("return #vim.api.nvim_list_tabpages()"), "tabs")
  eq(1, lua("return #vim.api.nvim_list_wins()"), "windows")
  eq(before, lua("return vim.on_key()"), "on_key callbacks")
end)

test("retry restores text and cursor and resets count and time", function()
  open("cursor")
  eq({ 2, 3 }, lua("return vim.api.nvim_win_get_cursor(0)"), "initial cursor")
  typed("ggdG", "", 4)
  cmd("Tap retry")
  local s = state()
  eq({ "alpha", "bravo", "charlie" }, s.lines, "text")
  eq(0, s.count, "count")
  eq({ 2, 3 }, lua("return vim.api.nvim_win_get_cursor(0)"), "cursor")
  eq(true, lua([[
    local s = require("tap.session").current
    return s.started == nil and vim.wo[s.play_win].winbar:find("keys: 0  time: 0.0s", 1, true) ~= nil
  ]]), "time reset")
  input("uuu")
  wait_for("undo keys", function()
    return state().count == 3
  end)
  eq({ "alpha", "bravo", "charlie" }, state().lines, "undo stops at the start text")
end)

test("undo does not go back past the start text", function()
  open("plain")
  typed("x", "ello world", 1)
  typed("uuuu", "hello world", 5)
  eq({ "hello world", "second line" }, state().lines, "text")
end)

test("layout: tab, header, play left, read-only target right, buffer options", function()
  open("cursor")
  local got = lua([[
    local s = require("tap.session").current
    local header = vim.api.nvim_win_get_buf(s.header_win)
    local target = vim.api.nvim_win_get_buf(s.target_win)
    local b = vim.bo[s.buf]
    return {
      tabs = #vim.api.nvim_list_tabpages(),
      wins = #vim.api.nvim_tabpage_list_wins(0),
      current = vim.api.nvim_get_current_win() == s.play_win,
      left = vim.api.nvim_win_get_position(s.play_win)[2] < vim.api.nvim_win_get_position(s.target_win)[2],
      header = table.concat(vim.api.nvim_buf_get_lines(header, 0, -1, false), "\n"),
      fits = vim.api.nvim_win_get_height(s.header_win) >= vim.api.nvim_win_text_height(s.header_win, {}).all,
      rows = vim.api.nvim_win_text_height(s.header_win, {}).all,
      top = vim.fn.line("w0", s.header_win),
      target = vim.api.nvim_buf_get_lines(target, 0, -1, false),
      ro = not vim.bo[target].modifiable,
      opts = { b.buftype, b.filetype, b.syntax, b.swapfile, b.bufhidden },
      vars = { vim.b[s.buf].completion, vim.b[s.buf].minipairs_disable, vim.b[s.buf].autoformat },
    }
  ]])
  eq(2, got.tabs, "tabs")
  eq(3, got.wins, "windows")
  eq(true, got.current and got.left, "play buffer focused and left of target")
  assert(got.header:find("Cursor", 1, true) and got.header:find("The end.", 1, true), got.header)
  assert(got.fits and got.rows > 3 and got.top == 1, "header: " .. vim.inspect(got))
  eq({ "done" }, got.target, "target")
  eq(true, got.ro, "target read-only")
  eq({ "nofile", "tappuzzle", "lua", false, "wipe" }, got.opts, "options")
  eq({ false, true, false }, got.vars, "buffer variables")
end)

test("cleanup: every way of closing removes hooks", function()
  local before = lua("return vim.on_key()")
  local closers = {
    { ":q in play", "quit" },
    { ":q in target", "wincmd l | quit" },
    { ":q in header", "wincmd k | quit" },
    { ":tabclose", "tabclose" },
    { ":Tap quit", "Tap quit" },
    { ":only", "only" },
    { ":tabonly then quit", "tabonly | Tap quit" },
    { ":enew over the play buffer", "enew" },
  }
  for _, c in ipairs(closers) do
    cmd("silent! tabonly | silent! only | enew")
    open("plain")
    eq(before + 1, lua("return vim.on_key()"), c[1] .. " callbacks while open")
    lua([[_G.timer = require("tap.session").current.timer]])
    cmd(c[2])
    wait_for(c[1], function()
      return lua([[
        local bufs = vim.tbl_filter(function(b) return vim.bo[b].filetype == "tappuzzle" end, vim.api.nvim_list_bufs())
        return require("tap.session").current == nil and #bufs == 0
      ]])
    end)
    eq(before, lua("return vim.on_key()"), c[1] .. " callbacks after")
    eq(true, lua("return _G.timer:is_closing()"), c[1] .. " timer")
    eq(0, lua([[return #vim.tbl_filter(function(a) return (a.group_name or ""):match("^tap") end,
      vim.api.nvim_get_autocmds({}))]]), c[1] .. " autocommands")
  end
end)

test("a second puzzle ends the first", function()
  local before = lua("return vim.on_key()")
  open("plain")
  open("insert")
  vim.wait(100)
  eq(true, state().open, "second puzzle still open")
  eq(before + 1, lua("return vim.on_key()"), "callbacks")
  eq(2, lua("return #vim.api.nvim_list_tabpages()"), "tabs")
  typed("x", "ello", 1)
end)

test("commands: unknown id, completion, select, no session", function()
  cmd("Tap nope")
  local notes = lua("return _G.notes")
  local last = notes[#notes]
  assert(last.msg:find("nope", 1, true) and not last.msg:find("traceback"), last.msg)
  eq(4, last.level, "error level")
  local complete = lua([[return vim.fn.getcompletion("Tap ", "cmdline")]])
  eq({ "cursor", "insert", "macro", "plain", "repeat", "substitute", "retry", "quit", "new", "edit", "today", "history", "coach" }, complete, "completion")
  eq({ "retry", "repeat" }, (function()
    local c = lua([[return vim.fn.getcompletion("Tap re", "cmdline")]])
    table.sort(c, function(a, b)
      return a > b
    end)
    return c
  end)(), "prefix completion")
  lua([[vim.ui.select = function(items, opts, choose) choose(items[4]) end]])
  cmd("Tap")
  eq("plain", state().id, "picked puzzle")
  cmd("Tap quit")
  cmd("Tap retry")
  cmd("Tap quit")
end)

test("loading: one invalid file is skipped with one warning", function()
  open("plain")
  local warnings = lua([[return vim.tbl_filter(function(n) return n.level == vim.log.levels.WARN end, _G.notes)]])
  eq(1, #warnings, "warnings")
  assert(warnings[1].msg:find("zz_invalid.json", 1, true) and warnings[1].msg:find("cursor"), warnings[1].msg)
end)

test("loading: validation, duplicate ids and missing folders", function()
  local a, b = tmp .. "/a", tmp .. "/b"
  vim.fn.mkdir(a, "p")
  vim.fn.mkdir(b, "p")
  local function write(path, t)
    vim.fn.writefile({ type(t) == "string" and t or vim.json.encode(t) }, path)
  end
  local good = { id = "dup", title = "first", prompt = "p", start = "a", target = "b", cursor = { line = 0, col = 0 } }
  write(a .. "/1.json", good)
  write(b .. "/1.json", vim.tbl_extend("force", good, { title = "second" }))
  write(b .. "/2.json", "{ not json")
  write(b .. "/3.json", vim.tbl_extend("force", good, { id = "same", target = "a  \n\n" }))
  write(b .. "/4.json", vim.tbl_extend("force", good, { id = "empty", prompt = "" }))
  write(b .. "/5.json", vim.tbl_extend("force", good, { id = "col", cursor = { line = 0, col = 1 } }))
  local got = lua([[
    local list = require("tap.puzzle").list({ ... })
    return vim.tbl_map(function(p) return p.id .. ":" .. p.title end, list)
  ]], a, tmp .. "/missing", b)
  eq({ "dup:first" }, got, "loaded")
  eq(5, #lua("return _G.notes"), "one warning per bad file")
end)

test("works without setup, from the data folder", function()
  local dir = tmp .. "/nvim/tap/puzzles"
  vim.fn.mkdir(dir, "p")
  vim.fn.writefile(vim.fn.readfile(fixtures .. "/plain.json"), dir .. "/plain.json")
  open("plain")
  typed("x", "ello world", 1)
end, { no_setup = true })

test("which-key exclusion is added once", function()
  lua([[
    _G.wk = { disable = { ft = {} } }
    package.loaded["which-key.config"] = _G.wk
  ]])
  open("plain")
  open("insert")
  eq({ "tappuzzle" }, lua("return _G.wk.disable.ft"), "disable.ft")
end)

test("count: command-line window keys count (q:)", function()
  solves("substitute", "q:i%s/foo/bar<CR>", 14)
end)

test("count: command-line window keys count (<C-f>)", function()
  solves("substitute", ":%s/foo/bar<C-f><CR>", 13)
end)

-- every key the child sees as typed, to know that input has been consumed
local function watch_keys()
  lua([[
    _G.seen = ""
    vim.on_key(function(_, typed) _G.seen = _G.seen .. vim.fn.keytrans(typed or "") end)
  ]])
end

local function saw(text)
  wait_for("key " .. text, function()
    return lua("return _G.seen"):find(text, 1, true) ~= nil
  end)
end

test("count: a command-line window opened from the target does not count", function()
  open("plain")
  watch_keys()
  input("<C-w>lq:ix<Esc>")
  saw("x<Esc>")
  eq(":", lua("return vim.fn.getcmdwintype()"), "command-line window")
  eq(2, state().count, "count")
end)

local function cursor()
  return lua("return vim.api.nvim_win_get_cursor(0)")
end

local function left_by(map, keys)
  lua(([[vim.keymap.set("%s", "<F5>", "<Cmd>Tap retry<CR>")]]):format(map))
  open("cursor")
  watch_keys()
  input(keys .. "<F5>")
  saw("<F5>")
  wait_for("normal mode", function()
    return state().mode == "n" and state().count == 0
  end)
  eq({ "alpha", "bravo", "charlie" }, state().lines, "text")
  eq({ 2, 3 }, cursor(), "cursor")
  input("x")
  wait_for("x", function()
    return state().count == 1 and state().lines[2] ~= "bravo"
  end)
  eq({ "alpha", "brao", "charlie" }, state().lines, "text after x")
end

test("retry from insert mode: normal mode, start cursor", function()
  left_by("i", "ix")
end)

test("retry from replace mode: normal mode, start cursor", function()
  left_by("i", "Rx")
end)

test("retry from visual mode: normal mode, start cursor", function()
  left_by("x", "vl")
end)

test("retry from select mode: normal mode, start cursor", function()
  left_by("s", "gh")
end)

test("retry from operator-pending mode (d): normal mode, start cursor", function()
  left_by("o", "ggd")
end)

test("retry from operator-pending mode (c): normal mode, start cursor", function()
  left_by("o", "ggc")
end)

local function open_from(map, keys)
  lua(([[vim.keymap.set("%s", "<F6>", "<Cmd>Tap cursor<CR>")]]):format(map))
  lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one two", "three" })]])
  watch_keys()
  input(keys .. "<F6>")
  saw("<F6>")
  wait_for("puzzle", function()
    local s = state()
    return s.open and s.mode == "n"
  end)
  eq({ 2, 3 }, cursor(), "cursor")
  input("x")
  wait_for("x", function()
    return state().count == 1 and state().lines[2] ~= "bravo"
  end)
  eq({ "alpha", "brao", "charlie" }, state().lines, "text after x")
end

test("open from insert mode: normal mode, start cursor", function()
  open_from("i", "iabc")
end)

test("open from visual mode: normal mode, start cursor", function()
  open_from("x", "vl")
end)

test("open from operator-pending mode: normal mode, start cursor", function()
  open_from("o", "d")
end)

test("retry from a forced-linewise operator: normal mode, start cursor", function()
  left_by("o", "ggdV")
end)

test("retry from an operator that errors: normal mode, start cursor", function()
  left_by("o", "ggg@")
end)

test("retry from a failing operator in the target window", function()
  lua([[vim.keymap.set("o", "<F5>", "<Cmd>Tap retry<CR>")]])
  open("cursor")
  watch_keys()
  input("<C-w>ld<F5>")
  saw("<F5>")
  wait_for("play window", function()
    return state().mode == "n" and lua([[return vim.api.nvim_get_current_win() == require("tap.session").current.play_win]])
  end)
  eq({ 2, 3 }, cursor(), "cursor")
end)

test("retry and the next key in one batch", function()
  lua([[vim.keymap.set("i", "<F5>", "<Cmd>Tap retry<CR>")]])
  open("cursor")
  input("ix<F5>x")
  wait_for("x", function()
    return state().mode == "n" and state().count == 1 and state().lines[2] ~= "bravo"
  end)
  eq({ "alpha", "brao", "charlie" }, state().lines, "text")
end)

local function result_open()
  return lua([[
    local s = require("tap.session").current
    return s ~= nil and s.float_win ~= nil and vim.api.nvim_get_current_win() == s.float_win
  ]])
end

test("solve while recording: recording stops, the first q is swallowed", function()
  open("macro")
  watch_keys()
  input("A;<Esc>jA;<Esc>jqaA;<Esc>")
  wait_for("result", result_open)
  eq("", lua("return vim.fn.reg_recording()"), "recording after the solve")
  input("q")
  saw("A;<Esc>q")
  eq(true, result_open(), "result still open after the first q")
  eq("", lua("return vim.fn.reg_recording()"), "recording after q")
  input("q")
  wait_for("close", function()
    return not state().open
  end)
end)

test("solve while recording: r clears the swallowed q", function()
  open("macro")
  input("A;<Esc>jA;<Esc>jqaA;<Esc>")
  wait_for("result", result_open)
  input("r")
  wait_for("retry", function()
    return not state().solved and state().count == 0
  end)
  input("A;<Esc>jA;<Esc>jA;<Esc>")
  wait_for("second result", result_open)
  input("q")
  wait_for("close", function()
    return not state().open
  end)
end)

test("command-line window: every :Tap form refuses with one message", function()
  open("plain")
  lua([[vim.ui.select = function() _G.selected = true end]])
  input("q:")
  wait_for("command-line window", function()
    return lua("return vim.fn.getcmdwintype()") == ":"
  end)
  for _, form in ipairs({ "Tap quit", "Tap retry", "Tap insert", "Tap nope", "Tap" }) do
    lua([[_G.notes, vim.v.errmsg = {}, ""]])
    input(":" .. form .. "<CR>")
    wait_for("message for " .. form, function()
      return lua("return #_G.notes > 0 or vim.v.errmsg ~= ''")
    end)
    eq("", lua("return vim.v.errmsg"), form .. " error")
    local notes = lua("return _G.notes")
    eq(1, #notes, form .. " messages")
    assert(notes[1].msg:find("command-line window", 1, true), notes[1].msg)
    eq("plain", state().id, form .. " session")
    eq(2, lua("return #vim.api.nvim_list_tabpages()"), form .. " tabs")
    eq(":", lua("return vim.fn.getcmdwintype()"), form .. " window")
    eq(vim.NIL, lua("return _G.selected"), form .. " select")
  end
  input(":q<CR>")
  wait_for("window closed", function()
    return lua("return vim.fn.getcmdwintype()") == ""
  end)
  cmd("Tap quit")
  eq(false, state().open, "quit afterwards")
  eq(1, lua("return #vim.api.nvim_list_tabpages()"), "tabs afterwards")
end)

local good = { id = "ok-1", title = "t", prompt = "p", start = "a", target = "b", cursor = { line = 0, col = 0 } }

-- load `good` with each override; returns the loaded ids and the number of warnings
local function load_each(overrides)
  local dir = tmp .. "/v"
  vim.fn.mkdir(dir, "p")
  for i, override in ipairs(overrides) do
    local puzzle = vim.tbl_extend("force", good, override)
    vim.fn.writefile({ vim.json.encode(puzzle) }, ("%s/%02d.json"):format(dir, i))
  end
  local ids = lua([[
    return vim.tbl_map(function(p) return p.id end, require("tap.puzzle").list({ ... }))
  ]], dir)
  return ids, #lua("return _G.notes")
end

test("loading: bad syntax and title are skipped with a warning", function()
  local ids, warnings = load_each({
    { id = "number", syntax = 5 },
    { id = "slash", syntax = "no/such x" },
    { id = "empty", syntax = "" },
    { id = "null", syntax = vim.NIL },
    { id = "newline", title = "a\nb" },
    { id = "return", title = "a\rb" },
    { id = "fine", syntax = "c.doxygen_x-1" },
  })
  eq({ "fine" }, ids, "loaded")
  eq(6, warnings, "warnings")
end)

test("loading: ids outside D016 are skipped with a warning", function()
  local overrides = {}
  for _, id in ipairs({ "Upper", "a_b", "a b", "a\n", "retry", "quit", "new", "edit", "today", "history", "import", "coach" }) do
    table.insert(overrides, { id = id })
  end
  table.insert(overrides, { id = "vg-0a9" })
  local ids, warnings = load_each(overrides)
  eq({ "vg-0a9" }, ids, "loaded")
  eq(12, warnings, "warnings")
end)

test("a failed save: one error, result still shown", function()
  -- a file where the data folder should be
  vim.fn.mkdir(tmp .. "/nvim", "p")
  vim.fn.writefile({}, tmp .. "/nvim/tap")
  open("repeat")
  input("x.")
  wait_for("result", result_open)
  local errors = lua([[return vim.tbl_filter(function(n) return n.level == vim.log.levels.ERROR end, _G.notes)]])
  eq(1, #errors, "error notifications")
  assert(errors[1].msg:find("could not save", 1, true), errors[1].msg)
  eq(0, #attempts(), "attempts")
end)

finish(failed == 0 and 0 or 1)
