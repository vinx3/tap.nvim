-- nvim --headless -u NONE -l tests/coach.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local tmp = vim.fn.tempname()
local data = tmp .. "/nvim/tap"
local puzzles = tmp .. "/puzzles"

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
  io.write(("%d passed, %d failed\n"):format(passed, failed + 1))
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
  if not vim.wait(3000, fn, 10) then
    error("timed out waiting for " .. what, 2)
  end
end

-- `-u` gives the child a config of its own, for the remapped keys
local function spawn(config)
  if ch then
    vim.fn.jobstop(ch)
  end
  ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", config or "NONE", "-n", "-i", "NONE" }, {
    rpc = true,
    env = { XDG_DATA_HOME = tmp },
  })
  lua([[
    local root, puzzles = ...
    vim.o.columns, vim.o.lines = 100, 40
    vim.opt.runtimepath:prepend(root)
    vim.cmd("runtime plugin/tap.lua")
    _G.notes = {}
    vim.notify = function(msg, level) table.insert(_G.notes, { msg = msg, level = level }) end
    require("tap").setup({ puzzle_dirs = { puzzles } })
  ]], root, puzzles)
end

local function test(name, fn)
  local ok, err = pcall(function()
    vim.fn.delete(tmp, "rf")
    vim.fn.mkdir(puzzles, "p")
    vim.fn.writefile({ vim.json.encode({
      id = "cut",
      title = "Cut",
      prompt = "Remove the first word.",
      start = "hello world",
      target = "world",
      cursor = { line = 0, col = 0 },
    }) }, puzzles .. "/cut.json")
    spawn()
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

local function rpc(method, params, deadline)
  local request = vim.json.encode({ method = method, params = params or vim.empty_dict(), deadline = deadline })
  local reply = lua("return require('tap.coach').rpc(...)", vim.base64.encode(request))
  return vim.json.decode(vim.base64.decode(reply))
end

local function solve()
  cmd("Tap cut")
  input("xxxxxx")
  wait_for("solve", function()
    return vim.fn.filereadable(data .. "/attempts.jsonl") == 1
  end)
end

local suggestion = { keys = "dw", explanation = "One operator\nand a motion.", count = 2, yours = 6 }

-- a suggestion for the newest attempt, as the server sends it
local function fresh()
  return vim.tbl_extend("force", suggestion, { stamp = rpc("context").result.stamp })
end

local function in_float()
  return lua("return vim.api.nvim_win_get_config(0).relative ~= ''")
end

local function solved_and_closed()
  solve()
  wait_for("result", in_float)
  input("q")
  wait_for("puzzle closed", function()
    return lua("return require('tap.session').current == nil")
  end)
end

local function wins()
  return lua("return #vim.api.nvim_tabpage_list_wins(0)")
end

test(":Tap writes server.json with this Neovim's address", function()
  cmd("Tap history")
  local stored = vim.json.decode(table.concat(vim.fn.readfile(data .. "/server.json")))
  eq(lua("return vim.v.servername"), stored.address, "address")
end)

test("completion and usage include coach", function()
  assert(vim.tbl_contains(lua([[return vim.fn.getcompletion("Tap ", "cmdline")]]), "coach"), "completion")
  cmd("Tap coach now")
  assert(lua("return _G.notes[#_G.notes].msg"):find("usage", 1, true))
end)

test("context: newest attempt, its puzzle and the copied options", function()
  eq(false, rpc("context").ok, "no attempt")
  solve()
  vim.fn.writefile({ "{damaged" }, data .. "/attempts.jsonl", "a")
  lua("vim.go.shiftwidth, vim.go.ignorecase = 3, true")
  local r = rpc("context")
  eq(true, r.ok, vim.inspect(r))
  local c = r.result
  eq({ "cut", "xxxxxx", 6, 6, 3, true }, { c.puzzle.id, c.keys, c.count, c.best.count, c.options.shiftwidth, c.options.ignorecase }, "context")
  eq({ 100, 40 }, { c.options.columns, c.options.lines }, "screen size")
  assert(c.progpath ~= "")
end)

test("context: changed boolean and number options, and strings as a new puzzle has them", function()
  solve()
  lua([[
    vim.go.showtabline, vim.go.joinspaces, vim.go.completeopt = 0, true, "menu,menuone,noselect"
    vim.go.foldmethod, vim.go.updatetime, vim.go.swapfile = "expr", 123, false
    vim.api.nvim_create_autocmd("FileType", {
      pattern = "tappuzzle",
      callback = function() vim.bo.commentstring = "// %s" end,
    })
    vim.api.nvim_create_autocmd("BufWinEnter", {
      callback = function() if vim.bo.filetype == "tappuzzle" then vim.wo.virtualedit = "block" end end,
    })
    -- the window the coach is asked from must not matter
    vim.cmd("new | setlocal nomodifiable shiftwidth=7 commentstring=x%s virtualedit=all")
  ]])
  local before = { wins(), lua("return #vim.api.nvim_list_bufs()") }
  local o = rpc("context").result.options
  eq({ 0, true, "menu,menuone,noselect" }, { o.showtabline, o.joinspaces, o.completeopt }, "changed")
  eq({ "// %s", "block", 8 }, { o.commentstring, o.virtualedit, o.shiftwidth or 8 }, "as a new puzzle")
  eq({}, { o.foldmethod, o.updatetime, o.swapfile, o.scroll, o.window, o.modifiable, o.buflisted }, "left out")
  eq(before, { wins(), lua("return #vim.api.nvim_list_bufs()") }, "nothing left open")
end)

test("context: the options about looks that move the cursor or narrow the text", function()
  solve()
  lua([[
    vim.go.list, vim.go.listchars, vim.go.signcolumn = true, "tab:> ", "yes"
    vim.go.foldcolumn, vim.go.statuscolumn, vim.go.splitkeep = "2", "%l ", "screen"
    -- the window the coach is asked from must not matter
    vim.cmd("new | setlocal nolist")
  ]])
  local o = rpc("context").result.options
  eq(
    { true, "tab:> ", "yes", "2", "%l ", "screen" },
    { o.list, o.listchars, o.signcolumn, o.foldcolumn, o.statuscolumn, o.splitkeep },
    "looks"
  )
  eq(nil, o.showmode, "showmode")
end)

test("context: from the command-line window, with nothing left open", function()
  solved_and_closed()
  lua("vim.go.shiftwidth = 3")
  input("q:")
  wait_for("command-line window", function()
    return lua("return vim.fn.getcmdwintype()") == ":"
  end)
  local before = { wins(), lua("return #vim.api.nvim_list_bufs()") }
  local r = rpc("context")
  eq(true, r.ok, vim.inspect(r))
  eq(3, r.result.options.shiftwidth, "options")
  eq(before, { wins(), lua("return #vim.api.nvim_list_bufs()") }, "nothing left open")
  input(":q<CR>")
end)

test("remapped keys: overrides of one or two keys, not Neovim's defaults", function()
  local config = tmp .. "/init.lua"
  vim.fn.writefile({
    "vim.g.mapleader = ' '",
    "vim.keymap.set('n', 's', '<Nop>', { desc = 'Flash' })",
    "vim.keymap.set('n', 'Y', 'yy', { desc = 'Yank the line' })",
    "vim.keymap.set({ 'x', 'o' }, 'il', 'iw')",
    "vim.keymap.set('n', '<C-s>', ':w<CR>')",
    "vim.keymap.set('n', '<leader>w', ':w<CR>')",
    "vim.keymap.set('n', 'abc', 'x')",
    "vim.keymap.set('n', '<Plug>(mine)', 'x')",
    "vim.keymap.set('i', 'jk', '<Esc>')",
  }, config)
  spawn(config)
  solve()
  local got = rpc("context").result.remapped_keys
  table.sort(got, function(a, b)
    return a.mode .. a.keys < b.mode .. b.keys
  end)
  eq({
    { mode = "n", keys = "<C-S>", desc = "" },
    { mode = "n", keys = "Y", desc = "Yank the line" },
    { mode = "n", keys = "s", desc = "Flash" },
    { mode = "o", keys = "il", desc = "" },
    { mode = "x", keys = "il", desc = "" },
  }, got, "remapped")
end)

test("show: a float with both counts, keys and explanation; q closes it", function()
  solved_and_closed()
  local params = fresh()
  local r = rpc("show", params)
  eq(true, r.ok, vim.inspect(r))
  eq(2, wins(), "float")
  local text = table.concat(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n")
  for _, part in ipairs({ "puzzle: Cut", "your keys: 6", "suggested: 2", "tested with your settings, not your key mappings", "dw", "One operator\nand a motion." }) do
    assert(text:find(part, 1, true), part .. " missing from " .. text)
  end
  rpc("show", params)
  eq(2, wins(), "a second suggestion replaces the first")
  input("q")
  wait_for("closed", function()
    return wins() == 1
  end)
end)

test("show: q close stays visible under a long explanation", function()
  solved_and_closed()
  lua("vim.o.lines = 15")
  local params = fresh()
  params.explanation = ("a long explanation "):rep(52)
  eq(true, rpc("show", params).ok, "shown")
  local config = lua([[local c = vim.api.nvim_win_get_config(0)
    return { footer = c.footer, row = c.row, height = c.height }]])
  assert(vim.inspect(config.footer):find("q close", 1, true), "no footer: " .. vim.inspect(config))
  assert(config.row + config.height + 2 <= 14, "off screen: " .. vim.inspect(config))
end)

test("show: busy while a puzzle is unsolved, works after the solve", function()
  solved_and_closed()
  local params = fresh()
  cmd("Tap cut")
  local r = rpc("show", params)
  eq(false, r.ok, "unsolved")
  assert(r.error:find("busy", 1, true), r.error)
  input("xxxxxx")
  wait_for("solve", in_float)
  eq(true, rpc("show", fresh()).ok, "solved")
end)

test("show: a request that arrives too late does nothing", function()
  solved_and_closed()
  eq(false, rpc("show", fresh(), 1).ok, "expired")
  eq(1, wins(), "no float")
end)

local function floats()
  return lua([[return #vim.tbl_filter(function(w)
    return vim.api.nvim_win_get_config(w).relative ~= ''
  end, vim.api.nvim_list_wins())]])
end

local function fake_coach(script)
  local dir = tmp .. "/coach"
  vim.fn.mkdir(dir .. "/node_modules", "p")
  vim.fn.mkdir(dir .. "/src", "p")
  vim.fn.writefile({ script or "sleep 30" }, dir .. "/src/coach.ts")
  lua("local c = require('tap.coach') c.dir, c.node = ..., 'sh'", dir)
end

local function mode()
  return vim.rpcrequest(ch, "nvim_get_mode").mode
end

local function typing_in_coach()
  solved_and_closed()
  fake_coach()
  cmd("Tap coach")
  local win = lua("return vim.api.nvim_get_current_win()")
  input("i")
  wait_for("terminal mode", function()
    return mode() == "t"
  end)
  local params = fresh()
  local r = rpc("show", params)
  eq(true, r.ok, vim.inspect(r))
  eq({ 1, win, "t" }, { floats(), lua("return vim.api.nvim_get_current_win()"), mode() }, "float without focus")
  return params, win
end

test("show: in the coach's own terminal the float opens without taking focus", function()
  local params = typing_in_coach()
  eq(true, rpc("show", params).ok, "next")
  eq(1, floats(), "the next suggestion replaces it")
  input("<C-\\><C-n>")
  wait_for("normal", function()
    return mode() == "nt"
  end)
  eq(1, floats(), "leaving terminal mode keeps it")
  input("q")
  wait_for("q in the split closes it", function()
    return floats() == 0
  end)
  eq({ "nt", "" }, { mode(), lua("return vim.fn.reg_recording()") }, "q does not start a macro")
  eq(true, rpc("show", params).ok, "again")
  cmd("wincmd p")
  wait_for("closed on leaving", function()
    return floats() == 0
  end)
end)

test("show: the unfocused float takes q when entered, and closes with its terminal", function()
  local params, term = typing_in_coach()
  input("<C-\\><C-n>")
  lua([[for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= '' then vim.api.nvim_set_current_win(w) end
  end]])
  eq(1, floats(), "entering it keeps it")
  input("q")
  wait_for("q", function()
    return floats() == 0
  end)
  lua("vim.api.nvim_set_current_win(...)", term)
  eq(true, rpc("show", params).ok, "again")
  lua("vim.api.nvim_win_close(..., true)", term)
  wait_for("closed with the terminal", function()
    return floats() == 0
  end)
end)

test("show: any other terminal is busy", function()
  solved_and_closed()
  cmd("terminal sleep 30")
  input("i")
  wait_for("terminal mode", function()
    return mode() == "t"
  end)
  local r = rpc("show", fresh())
  eq(false, r.ok, "other terminal")
  assert(r.error:find("busy", 1, true), r.error)
end)

local function screen()
  return table.concat(lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "\n")
end

test(":Tap coach says what to run when node_modules is missing", function()
  lua("require('tap.coach').dir = ...", tmp .. "/nowhere")
  cmd("Tap coach")
  local note = lua("return _G.notes[#_G.notes].msg")
  assert(note:find("npm install", 1, true) and note:find(tmp .. "/nowhere", 1, true), note)
  eq(1, wins(), "no split")
end)

test(":Tap coach with no node: one message and no split", function()
  local dir = tmp .. "/coach"
  vim.fn.mkdir(dir .. "/node_modules", "p")
  lua("local c = require('tap.coach') c.dir, c.node = ..., '/nonexistent/node'", dir)
  cmd("Tap coach")
  eq(1, lua("return #_G.notes"), "messages")
  assert(lua("return _G.notes[1].msg"):find("/nonexistent/node", 1, true))
  eq(1, wins(), "no split")
end)

test(":Tap coach opens the client in a terminal split, also from the result float", function()
  local dir = tmp .. "/coach"
  vim.fn.mkdir(dir .. "/node_modules", "p")
  vim.fn.mkdir(dir .. "/src", "p")
  vim.fn.writefile({ "echo started $1 $2" }, dir .. "/src/coach.ts")
  lua("local c = require('tap.coach') c.dir, c.node = ..., 'sh'", dir)
  solve()
  wait_for("result", function()
    return lua("return vim.api.nvim_win_get_config(0).relative ~= ''")
  end)
  cmd("Tap coach")
  eq("terminal", lua("return vim.bo.buftype"), "buftype")
  wait_for("client output", function()
    return screen():gsub("\n", ""):find("started --server " .. lua("return vim.v.servername"), 1, true) ~= nil
  end)
end)

local function refused(message)
  eq(message, lua("return _G.notes[#_G.notes].msg"), "message")
  eq(false, lua([[return vim.tbl_contains(vim.tbl_map(function(b)
    return vim.bo[b].buftype
  end, vim.api.nvim_list_bufs()), "terminal")]]), "no client")
end

local first = "tap: open a puzzle with :Tap first, then ask the coach"

test(":Tap coach with no puzzle open and no solve: one message and no split", function()
  fake_coach()
  cmd("Tap coach")
  eq(1, lua("return #_G.notes"), "messages")
  refused(first)
  eq(1, wins(), "no split")
end)

test(":Tap coach during an unsolved puzzle opens the client, before any solve too", function()
  fake_coach()
  cmd("Tap cut")
  input("x")
  local before = wins()
  cmd("Tap coach")
  eq("terminal", lua("return vim.bo.buftype"), "buftype")
  eq(0, lua("return #_G.notes"), "messages")
  eq(before + 1, wins(), "split")
end)

test(":Tap coach when the newest solve's puzzle is gone: one message and no split", function()
  solved_and_closed()
  fake_coach()
  assert(vim.uv.fs_unlink(puzzles .. "/cut.json"))
  cmd("Tap coach")
  eq(1, lua("return #_G.notes"), "messages")
  refused(first)
  eq(1, wins(), "no split")
end)

test(":Tap coach with an attempts file that cannot be read still opens the client", function()
  solved_and_closed()
  fake_coach()
  assert(vim.uv.fs_chmod(data .. "/attempts.jsonl", 0))
  cmd("Tap coach")
  eq("terminal", lua("return vim.bo.buftype"), "buftype")
  eq(0, lua("return #_G.notes"), "messages")
end)

-- a second puzzle, to have open while "cut" is the newest solve
local function add_two()
  vim.fn.writefile({ vim.json.encode({
    id = "two",
    title = "Two",
    prompt = "Keep the last word.",
    start = "one two three",
    target = "three",
    cursor = { line = 0, col = 0 },
  }) }, puzzles .. "/two.json")
end

local function session(field)
  return lua("local s = require('tap.session').current return s and s[...]", field)
end

local function typed(n)
  wait_for(n .. " keys", function()
    return lua("return #require('tap.session').current.keys") == n
  end)
end

local function solve_two(solves)
  input("d2w")
  wait_for("solve of two", function()
    local log = data .. "/attempts.jsonl"
    return vim.fn.filereadable(log) == 1 and #vim.fn.readfile(log) == solves
  end)
  wait_for("result", in_float)
end

test("context: an open unsolved puzzle, not the older solve", function()
  solved_and_closed()
  add_two()
  cmd("Tap two")
  local c = rpc("context").result
  eq({ "two", "", 0, 0, false }, { c.puzzle.id, c.keys, c.count, c.ms, c.solved }, "no key yet")
  input("xiab")
  typed(4)
  local function look()
    return { mode(), lua("return vim.api.nvim_get_current_win()"), wins(), lua("return #require('tap.session').current.keys") }
  end
  local before = look()
  c = rpc("context").result
  eq({ "two", "xiab", 4, false }, { c.puzzle.id, c.keys, c.count, c.solved }, "context")
  eq({ "abne two three", { line = 0, col = 2 }, "i" }, { c.text, c.cursor_now, c.mode }, "now")
  eq(before, look(), "nothing disturbed")
  input("<Esc>")
  typed(5)
  lua("vim.api.nvim_buf_set_lines(require('tap.session').current.buf, 0, -1, false, { ('é'):rep(12000) })")
  eq(10000, vim.fn.strchars(rpc("context").result.text), "cut to 10000 characters")
end)

test("context: a NUL in the text, as :s with \\n leaves it, reads ^@", function()
  add_two()
  cmd("Tap two")
  input(":s/ /\\n/<CR>")
  wait_for("the edit", function()
    return lua("return vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]") ~= "one two three"
  end)
  local r = rpc("context")
  eq({ true, "one^@two three" }, { r.ok, r.ok and r.result.text or r.error }, "text")
end)

test("context: once the open puzzle is solved, that solve", function()
  solved_and_closed()
  add_two()
  cmd("Tap two")
  solve_two(2)
  local c = rpc("context").result
  eq({ "two", "d2w", 3, true }, { c.puzzle.id, c.keys, c.count, c.solved }, "context")
  eq({}, { c.text, c.cursor_now, c.mode }, "no open puzzle")
end)

local function unsolved_in_coach()
  add_two()
  fake_coach()
  cmd("Tap two")
  input("x")
  typed(1)
  local play = session("play_win")
  cmd("Tap coach")
  local term = lua("return vim.api.nvim_get_current_win()")
  input("i")
  wait_for("terminal mode", function()
    return mode() == "t"
  end)
  local function to_play()
    input("<C-\\><C-n>")
    lua("vim.api.nvim_set_current_win(...)", play)
  end
  local function to_coach()
    lua("vim.api.nvim_set_current_win(...)", term)
    input("i")
    wait_for("terminal mode", function()
      return mode() == "t"
    end)
  end
  return term, to_play, to_coach
end

test("show: with a puzzle unsolved, only beside the coach's split and without focus", function()
  local term, to_play = unsolved_in_coach()
  local r = rpc("show", fresh())
  eq(true, r.ok, vim.inspect(r))
  eq({ 1, term, "t" }, { floats(), lua("return vim.api.nvim_get_current_win()"), mode() }, "float without focus")
  local text = lua([[for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_config(w).relative ~= '' then
      return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
    end
  end]])
  assert(text:find("your keys: 6 so far", 1, true), text)
  to_play()
  wait_for("closed on leaving", function()
    return floats() == 0
  end)
  r = rpc("show", fresh())
  eq(false, r.ok, "from the play window")
  assert(r.error:find("busy", 1, true), r.error)
end)

test("show: the stamp goes stale on a restart, a solve or a new puzzle, not on more keys", function()
  local _, to_play, to_coach = unsolved_in_coach()
  local old = fresh()
  local function stale(params, what)
    local r = rpc("show", params)
    eq(false, r.ok, what)
    assert(r.error:find("newer attempt", 1, true), what .. ": " .. r.error)
  end
  to_play()
  input("x")
  typed(2)
  to_coach()
  eq(true, rpc("show", old).ok, "after more keys")
  input("<C-\\><C-n>")
  cmd("Tap retry")
  to_coach()
  stale(old, "restarted")
  old = fresh()
  to_play()
  solve_two(1)
  to_coach()
  stale(old, "solved")
  input("<C-\\><C-n>")
  cmd("Tap two")
  to_coach()
  old = fresh()
  input("<C-\\><C-n>")
  cmd("Tap two")
  to_coach()
  stale(old, "replaced")
end)

test(":Tap coach again goes to the open split and sends Enter", function()
  solved_and_closed()
  fake_coach("while read x; do echo again; done")
  cmd("Tap coach")
  local win, before = lua("return vim.api.nvim_get_current_win()"), wins()
  cmd("wincmd p")
  cmd("Tap coach")
  eq({ before, win }, { wins(), lua("return vim.api.nvim_get_current_win()") }, "same split")
  wait_for("Enter", function()
    return screen():find("again", 1, true) ~= nil
  end)
end)

finish(failed == 0 and 0 or 1)
