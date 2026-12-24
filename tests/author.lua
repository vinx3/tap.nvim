-- nvim --headless -u NONE -l tests/author.lua
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local tmp = vim.fn.tempname()
local mine = tmp .. "/nvim/fewerkeys/puzzles"
local shared = tmp .. "/shared"
local data = tmp .. "/nvim/fewerkeys"

local passed, failed, ch = 0, 0, nil

local function finish(code)
  if ch then
    pcall(vim.fn.jobstop, ch)
  end
  vim.fn.system({ "chmod", "-R", "u+w", tmp })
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
  if not vim.wait(2000, fn, 10) then
    error("timed out waiting for " .. what, 2)
  end
end

local function spawn(tz)
  if ch then
    vim.fn.jobstop(ch)
  end
  ch = vim.fn.jobstart({ vim.v.progpath, "--embed", "--headless", "-u", "NONE", "-n", "-i", "NONE" }, {
    rpc = true,
    env = { XDG_DATA_HOME = tmp, TZ = tz or "UTC" },
  })
  lua([[
    local root, shared, mine = ...
    vim.o.columns, vim.o.lines = 100, 40
    vim.opt.runtimepath:prepend(root)
    vim.cmd("syntax on")
    vim.cmd("runtime plugin/fewerkeys.lua")
    _G.notes = {}
    vim.notify = function(msg, level) table.insert(_G.notes, { msg = msg, level = level }) end
    require("fewerkeys").setup({ puzzle_dirs = { shared, mine } })
  ]], root, shared, mine)
end

local function write_file(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then
    return nil
  end
  local text = f:read("*a")
  f:close()
  return text
end

local function decode(path)
  return vim.json.decode((assert(read_file(path), "missing " .. path)))
end

local function add(id, extra)
  local p = vim.tbl_extend("force", {
    id = id,
    title = "Title " .. id,
    prompt = "Delete the x.",
    start = "x" .. id .. "\n",
    target = id .. "\n",
    cursor = { line = 0, col = 0 },
  }, extra or {})
  write_file(shared .. "/" .. id .. ".json", vim.json.encode(p))
end

local function files()
  local out = vim.fn.glob(mine .. "/*", true, true)
  return vim.tbl_map(function(f)
    return vim.fs.basename(f)
  end, out)
end

local function notes()
  return lua("return _G.notes")
end

local function clear_notes()
  lua("_G.notes = {}")
end

local function one_note(part, level)
  local n = notes()
  eq(1, #n, "messages " .. vim.inspect(n))
  assert(n[1].msg:find(part, 1, true) and not n[1].msg:find("traceback"), n[1].msg)
  if level then
    eq(level, n[1].level, "level of " .. n[1].msg)
  end
  clear_notes()
end

local function test(name, fn, tz)
  local ok, err = pcall(function()
    vim.fn.system({ "chmod", "-R", "u+w", tmp })
    vim.fn.delete(tmp, "rf")
    vim.fn.mkdir(shared, "p")
    spawn(tz)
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

-- the authoring buffers, by the last part of their names
local function form_bufs()
  return lua([[
    local out = {}
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      local part = vim.api.nvim_buf_get_name(b):match("fewerkeys://%d+/(%a+)$")
      if part then out[part] = b end
    end
    return out
  ]])
end

local function get(buf)
  return lua("return vim.api.nvim_buf_get_lines(..., 0, -1, false)", buf)
end

local function set(buf, lines)
  lua("vim.api.nvim_buf_set_lines((...), 0, -1, false, select(2, ...))", buf, lines)
end

local function modified(bufs)
  local out = {}
  for _, part in ipairs({ "form", "start", "target" }) do
    table.insert(out, lua("return vim.bo[...].modified", bufs[part]))
  end
  return out
end

local function focus(buf)
  lua("vim.api.nvim_set_current_win(vim.fn.win_findbuf(...)[1])", buf)
end

local function fill(title, prompt, syntax, start, target)
  local b = form_bufs()
  set(b.form, { "Title: " .. title, "Prompt: " .. prompt, "Syntax: " .. syntax })
  set(b.start, start)
  set(b.target, target)
  return b
end

local function save(b)
  focus(b.form)
  input(":w<CR>")
  wait_for("save message", function()
    return #notes() > 0
  end)
end

local function session()
  return lua([[
    local s = require("fewerkeys.session").current
    if not s then return { open = false } end
    return { open = true, id = s.puzzle.id, solved = s.solved, count = #s.keys,
      cursor = vim.api.nvim_win_get_cursor(s.play_win),
      lines = vim.api.nvim_buf_get_lines(s.buf, 0, -1, false) }
  ]])
end

local function leftovers()
  return lua([[
    local bufs = vim.tbl_filter(function(b) return vim.api.nvim_buf_get_name(b):match("fewerkeys://") end, vim.api.nvim_list_bufs())
    local au = vim.tbl_filter(function(a) return (a.group_name or ""):match("^fewerkeys") end, vim.api.nvim_get_autocmds({}))
    return { #bufs, #au, #vim.api.nvim_list_tabpages() }
  ]])
end

local function feed(keys)
  input(keys)
  -- a request is answered only after the typed keys have run
  lua("return 1")
end

-- a saved puzzle "keep" with start "a" and target "b", its form still open
local function saved(start)
  cmd("FewerKeys new")
  local b = fill("Keep", "P.", "", start or { "a" }, { "b" })
  save(b)
  clear_notes()
  eq({ false, false, false }, modified(b), "modified after save")
  return b, mine .. "/keep.json"
end

local function open_form()
  local n = 0
  for _ in pairs(form_bufs()) do
    n = n + 1
  end
  return n
end

local function refused(command)
  local ok, err = pcall(cmd, command)
  assert(not ok and (tostring(err):find("E37") or tostring(err):find("E445")), command .. " " .. tostring(err))
  eq(3, open_form(), command .. " buffers kept")
end

-- change the target from the start window, as `dp` does in diff mode
local function diff_put(b)
  for _, part in ipairs({ "start", "target" }) do
    focus(b[part])
    cmd("diffthis")
  end
  focus(b.start)
  feed("1Gdp")
  eq({ "a" }, get(b.target), "target after dp")
end

test("a change made from another window is unsaved: :q and :tabclose warn", function()
  local b, path = saved()
  diff_put(b)
  refused("q")
  refused("tabclose")
  save(b)
  one_note("not saved", 4) -- start now equals target
  eq("b\n", decode(path).target, "file")
end)

test("a change made from another window is saved by :x", function()
  local b, path = saved()
  focus(b.start)
  lua("vim.fn.setbufline(..., 1, 'c')", b.target)
  input(":x<CR>")
  wait_for("saved", function()
    return decode(path).target == "c\n" and open_form() == 0
  end)
end)

test("setbufline() on the target, then :q warns", function()
  local b = saved()
  focus(b.start)
  lua("vim.fn.setbufline(..., 1, 'c')", b.target)
  refused("q")
end)

test("a form reloaded with :e still notices changes from another window", function()
  local b = saved()
  focus(b.target)
  feed(":e<CR>")
  focus(b.start)
  lua("vim.fn.setbufline(..., 1, 'c')", b.target)
  refused("q")
end)

test("writing to another name is refused and changes nothing", function()
  local b, path = saved()
  set(b.target, { "changed", "more" })
  local old = read_file(path)
  local copy = tmp .. "/copy.json"
  local name = lua("return vim.api.nvim_buf_get_name(...)", b.target)
  for _, command in ipairs({ "w " .. copy, "w! " .. copy, "saveas " .. copy, "saveas! " .. copy,
    "1,1w! " .. copy, "w >> " .. copy, "1,1w!", "wq " .. copy, "x " .. copy, "1,1wq!", "1,1x!" }) do
    clear_notes()
    focus(b.target)
    feed(":" .. command .. "<CR>")
    wait_for("refusal of " .. command, function()
      return #notes() > 0 and lua("return vim.api.nvim_buf_get_name(...)", b.target) == name
    end)
    assert(notes()[1].msg:find("not saved", 1, true), command .. ": " .. notes()[1].msg)
    one_note("not saved", 4)
    eq(old, read_file(path), command .. " original")
    eq(nil, read_file(copy), command .. " copy")
    eq(true, modified(b)[3], command .. " still modified")
    eq(3, open_form(), command .. " buffers")
    eq({ "changed", "more" }, get(b.target), command .. " text")
    if #lua("return vim.fn.win_findbuf(...)", b.target) == 0 then
      cmd("sbuffer " .. b.target)
    end
  end
  -- and the form still saves, without extra buffers left behind
  save(b)
  one_note("saved keep", 2)
  eq("changed\nmore\n", decode(path).target, "saved afterwards")
  cmd("tabclose")
  wait_for("cleanup", function()
    return leftovers()[1] == 0
  end)
end)

test(":hide with unsaved changes keeps the text", function()
  for _, command in ipairs({ "hide", "hid", "silent! hide" }) do
    cmd("FewerKeys new")
    local b = fill("Hidden " .. #files(), "P.", "", { "a", "bc" }, { "b" })
    focus(b.start)
    feed("2G$")
    feed(":" .. command .. "<CR>")
    eq(3, open_form(), command .. " buffers kept")
    eq({ "b" }, get(b.target), command .. " target")
    eq({ true, true, true }, modified(b), command .. " modified")
    cmd("sbuffer " .. b.start)
    refused("q")
    save(b)
    clear_notes()
    local path = vim.fn.glob(mine .. "/*", true, true)
    eq({ line = 1, col = 1 }, decode(path[#path]).cursor, "cursor at the time of hiding")
    cmd("tabonly")
    for _, buf in pairs(b) do
      lua("vim.api.nvim_buf_delete(..., { force = true })", buf)
      break
    end
    wait_for("cleanup", function()
      return open_form() == 0
    end)
  end
end)

test(":hide with nothing unsaved still closes the whole form", function()
  local b = saved()
  focus(b.start)
  feed(":hide<CR>")
  wait_for("cleanup", function()
    return vim.deep_equal(leftovers(), { 0, 0, 1 })
  end)
end)

for _, case in ipairs({ { ":x<CR>", "start" }, { ":x<CR>", "form" }, { "ZZ", "start" }, { ":wq<CR>", "start" }, { ":xa<CR>", "form" } }) do
  local keys, from = case[1], case[2]
  test(("moving only the start cursor is saved by %s in %s"):format(keys, from), function()
    local b, path = saved({ "abc", "def" })
    focus(b.start)
    feed("2G$")
    focus(b[from])
    input(keys)
    wait_for("cursor saved", function()
      return vim.deep_equal(decode(path).cursor, { line = 1, col = 2 })
    end)
  end)
end

test(":x with nothing changed or moved writes nothing", function()
  local b, path = saved()
  write_file(path, "untouched")
  focus(b.start)
  input(":x<CR>")
  wait_for("closed", function()
    return open_form() == 0
  end)
  eq("untouched", read_file(path), "file")
  eq({}, notes(), "messages")
end)

test("a file changed by something else is not overwritten without !", function()
  local b, path = saved()
  write_file(path, "theirs")
  set(b.target, { "c" })
  save(b)
  one_note("changed on disk", 4)
  eq("theirs", read_file(path), "kept")
  eq(true, modified(b)[3], "still modified")
  refused("q")
  for _, command in ipairs({ "wq", "x" }) do
    feed(":" .. command .. "<CR>")
    eq(3, open_form(), command .. " buffers kept")
    eq({ "c" }, get(b.target), command .. " text")
  end
  clear_notes()
  focus(b.form)
  feed(":w!<CR>")
  eq("c\n", decode(path).target, "forced")
  clear_notes()
  set(b.target, { "d" })
  save(b)
  one_note("saved", 2)
end)

test("an edited file changed since it was opened is not overwritten", function()
  add("a")
  local path = shared .. "/a.json"
  cmd("FewerKeys edit a")
  local b = form_bufs()
  write_file(path, "theirs")
  set(b.target, { "c" })
  save(b)
  one_note("changed on disk", 4)
  eq("theirs", read_file(path), "kept")
end)

test("a read-only file is not overwritten without !", function()
  local b, path = saved()
  local old = read_file(path)
  vim.fn.system({ "chmod", "444", path })
  set(b.target, { "c" })
  save(b)
  one_note("read-only", 4)
  eq(old, read_file(path), "kept")
  eq(true, modified(b)[3], "still modified")
  feed(":w!<CR>")
  eq("c\n", decode(path).target, "forced")
  eq("r--r--r--", vim.fn.getfperm(path), "mode kept")
end)

test("a failed rename leaves the old file and no temporary file", function()
  local b, path = saved()
  local old = read_file(path)
  lua([[vim.uv.fs_rename = function() return nil, "EPERM: injected" end]])
  set(b.target, { "c" })
  save(b)
  one_note("injected", 4)
  eq(old, read_file(path), "old file")
  eq({ "keep.json" }, files(), "no temporary file")
  eq(true, modified(b)[3], "still modified")
end)

test("an unreadable daily.json is left alone, reported once, and a puzzle is still picked", function()
  add("a")
  add("b")
  local path = data .. "/daily.json"
  local text = '{"days":{"2026-03-01":"a"}}'
  write_file(path, text)
  vim.fn.system({ "chmod", "000", path })
  local function today()
    cmd("FewerKeys today")
    wait_for("today", function()
      return session().open
    end)
    local id = session().id
    cmd("FewerKeys quit")
    return id
  end
  local first = today()
  eq(first, today(), "same pick")
  one_note("daily.json", 3)
  eq(0, lua([[return require("fewerkeys.stats").streak()]]), "streak")
  vim.fn.system({ "chmod", "644", path })
  eq(text, read_file(path), "kept")
end)

-- the saved form with a second start window to the right, its cursor moved to 1,1
local function split_start()
  local b, path = saved({ "abc", "def" })
  cmd("set splitright")
  focus(b.start)
  feed(":vsplit<CR>")
  feed("jl")
  return b, path
end

for _, case in ipairs({ { ":w<CR>" }, { ":w<CR>", "form" }, { ":w<CR>", "target" }, { ":wa<CR>" } }) do
  local keys, from = case[1], case[2]
  test(("a cursor moved in a second start window is saved by %s in %s"):format(keys, from or "that window"), function()
    local b, path = split_start()
    eq({ true, true, true }, modified(b), "modified after the move")
    if from then
      focus(b[from])
    end
    feed(keys)
    eq({ line = 1, col = 1 }, decode(path).cursor, "cursor")
    eq({ false, false, false }, modified(b), "modified after save")
  end)
end

test("with the last used start window closed, the one used before it gives the cursor", function()
  local b, path = split_start()
  feed(":vsplit<CR>")
  feed("l")
  local last = lua("return vim.api.nvim_get_current_win()")
  focus(b.form)
  lua("vim.api.nvim_win_close(..., false)", last)
  save(b)
  eq({ line = 1, col = 1 }, decode(path).cursor, "cursor")
end)

for _, case in ipairs({
  { "mid line", "abcd", "3|i", 1 },
  { "column 0", "abcd", "i", 0 },
  { "the end of a line", "abcd", "A", 3 },
  { "after a multi-byte character", "a\195\169bc", "fbi", 1 },
  { "the end of a multi-byte line", "ab\195\169", "A", 2 },
  { "after a combining character", "ae\204\129bc", "fbi", 1 },
  { "mid line, with :wa", "abcd", "3|i", 1, "wa" },
}) do
  local name, line, keys, col, write = unpack(case)
  test("a save from insert mode keeps the cursor <Esc> leaves: " .. name, function()
    local b, path = saved({ line })
    lua([[vim.keymap.set("i", "<C-s>", "<cmd>" .. ... .. "<cr><esc>")]], write or "w")
    focus(b.start)
    feed(keys)
    feed("<C-s>")
    eq("n", lua("return vim.api.nvim_get_mode().mode"), "mode")
    eq({ 1, col }, lua("return vim.api.nvim_win_get_cursor(0)"), "cursor in the window")
    eq({ line = 0, col = col }, decode(path).cursor, "cursor in the file")
    eq({ false, false, false }, modified(b), "modified")
  end)
end

test("a save from insert mode in the form does not shift the start cursor", function()
  local b, path = saved({ "abcd" })
  focus(b.start)
  feed("3|")
  focus(b.form)
  feed("A<Cmd>w<CR><Esc>")
  eq({ line = 0, col = 2 }, decode(path).cursor, "cursor")
end)

test("the cursor of a hidden start window is saved from the form", function()
  local b, path = saved({ "abc", "def" })
  focus(b.start)
  feed("jl")
  feed(":hide<CR>")
  eq({}, lua("return vim.fn.win_findbuf(...)", b.start), "start windows")
  save(b)
  eq({ line = 1, col = 1 }, decode(path).cursor, "cursor")
end)

test("after a save, moving back to the earlier cursor is unsaved", function()
  local b, path = saved({ "abc", "def" })
  focus(b.start)
  feed("j")
  feed(":w<CR>")
  eq({ line = 1, col = 0 }, decode(path).cursor, "cursor")
  feed("k")
  eq({ true, true, true }, modified(b), "modified")
end)

finish(failed == 0 and 0 or 1)
