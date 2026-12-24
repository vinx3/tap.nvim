-- nvim --headless -u NONE -l tests/commands.lua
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

test("new from a visual selection: saved, loads, plays and solves with the saved cursor", function()
  lua([[
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "before", "local a = 1", "local b = 2", "after" })
    vim.bo.filetype = "lua"
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
  ]])
  input("Vj:FewerKeys new<CR>")
  wait_for("form", function()
    return form_bufs().target ~= nil
  end)
  local b = form_bufs()
  eq({ "Title: ", "Prompt: ", "Syntax: lua" }, get(b.form), "form")
  eq({ "local a = 1", "local b = 2" }, get(b.start), "start")
  eq({ "local a = 1", "local b = 2" }, get(b.target), "target")
  eq({ false, false, false }, modified(b), "modified on open")
  eq({ "", "lua", false }, lua([[
    local start = ...
    return { vim.bo[start].filetype, vim.bo[start].syntax, vim.bo[start].buftype == "nofile" }
  ]], b.start), "ordinary editing buffer")
  -- form on top, start below left, target below right
  local pos = lua([[
    local out = {}
    for _, buf in ipairs({ ... }) do table.insert(out, vim.api.nvim_win_get_position(vim.fn.win_findbuf(buf)[1])) end
    return out
  ]], b.form, b.start, b.target)
  assert(pos[1][1] < pos[2][1] and pos[2][1] == pos[3][1] and pos[2][2] < pos[3][2], vim.inspect(pos))

  focus(b.form)
  input("ggAChange The B!<Esc>jAMake b three.<Esc>")
  focus(b.target)
  input("2G$r3")
  focus(b.start)
  input("2G$")
  save(b)
  one_note("change-the-b", 2)
  eq({ "change-the-b.json" }, files(), "files")
  eq({ false, false, false }, modified(b), "modified after save")
  local text = read_file(mine .. "/change-the-b.json")
  eq([[{
  "id": "change-the-b",
  "title": "Change The B!",
  "prompt": "Make b three.",
  "syntax": "lua",
  "start": "local a = 1\nlocal b = 2\n",
  "target": "local a = 1\nlocal b = 3\n",
  "cursor": {
    "line": 1,
    "col": 10
  }
}
]], text, "file")

  cmd("tabclose")
  cmd("FewerKeys change-the-b")
  wait_for("puzzle", function()
    return session().open and session().count == 0
  end)
  eq({ 2, 10 }, session().cursor, "cursor")
  input("r3")
  wait_for("solve", function()
    return read_file(data .. "/attempts.jsonl") ~= nil
  end)
end)

test("new without a range: empty; saving again updates the same file under the same id", function()
  cmd("FewerKeys new")
  local b = form_bufs()
  eq({ "Title: ", "Prompt: ", "Syntax: " }, get(b.form), "form")
  eq({ "" }, get(b.start), "start")
  eq({ "" }, get(b.target), "target")
  fill("Héllo, wörld / one", "Say \"hi\"\tnow.", "", { "a/é\\" }, { "b" })
  save(b)
  clear_notes()
  eq({ "h-llo-w-rld-one.json" }, files(), "files")
  local text = read_file(mine .. "/h-llo-w-rld-one.json")
  assert(text:find('"title": "Héllo, wörld / one"', 1, true), text)
  assert(text:find([["start": "a/é\\\n"]], 1, true), text)
  assert(text:find([["prompt": "Say \"hi\"\tnow."]], 1, true), text)
  assert(not text:find('"syntax"', 1, true), text)

  fill("Another name", "Say hi.", "", { "a" }, { "b" })
  save(b)
  one_note("h-llo-w-rld-one")
  eq({ "h-llo-w-rld-one.json" }, files(), "files after second save")
  eq("Another name", decode(mine .. "/h-llo-w-rld-one.json").title, "title")
  eq("h-llo-w-rld-one", decode(mine .. "/h-llo-w-rld-one.json").id, "id")
end)

test("the start cursor is saved by :wa from another tab page", function()
  cmd("FewerKeys new")
  local b = fill("Far", "P.", "", { "abc", "def" }, { "b" })
  focus(b.start)
  input("2G$")
  wait_for("cursor", function()
    return vim.deep_equal(lua("return vim.api.nvim_win_get_cursor(0)"), { 2, 2 })
  end)
  cmd("tabfirst")
  input(":wa<CR>")
  wait_for("save message", function()
    return #notes() > 0
  end)
  eq({ line = 1, col = 2 }, decode(mine .. "/far.json").cursor, "cursor")
end)

test("invalid forms write nothing, say why once and stay modified", function()
  cmd("FewerKeys new")
  local cases = {
    { { "", "P.", "", { "a" }, { "b" } }, "title" },
    { { "T", "", "", { "a" }, { "b" } }, "prompt" },
    { { "T", "P.", "", { "a" }, { "a  ", "" } }, "already matches" },
    { { "T", "P.", "no such/x", { "a" }, { "b" } }, "syntax" },
    { { "T", "P.", "", { "" }, { "b" } }, "start" },
  }
  for _, case in ipairs(cases) do
    local b = fill(unpack(case[1]))
    save(b)
    one_note(case[2], 4)
    eq({}, files(), case[2] .. " files")
    eq({ true, true, true }, modified(b), case[2] .. " modified")
  end
  local b = form_bufs()
  set(b.form, { "no labels" })
  save(b)
  one_note("Title:", 4)
  eq({}, files(), "files")
  -- :wa writes all three, but the problem is named once
  input(":wa<CR>")
  wait_for("message", function()
    return #notes() > 0
  end)
  one_note("Title:", 4)
end)

test("a failed write leaves the old file intact", function()
  cmd("FewerKeys new")
  local b = fill("Keep", "P.", "", { "a" }, { "b" })
  save(b)
  clear_notes()
  local old = read_file(mine .. "/keep.json")
  vim.fn.system({ "chmod", "u-w", mine })
  set(b.target, { "c" })
  lua([[vim.v.errmsg = ""]])
  save(b)
  one_note("not saved", 4)
  eq("", lua("return vim.v.errmsg"), "errmsg")
  eq(old, read_file(mine .. "/keep.json"), "old file")
  eq({ "keep.json" }, files(), "no temporary file")
  eq(true, modified(b)[3], "still modified")
end)

test(":q warns with unsaved changes; closing the form leaves nothing behind", function()
  cmd("FewerKeys new")
  local b = form_bufs()
  focus(b.start)
  input("iab<Esc>")
  wait_for("all modified", function()
    return vim.deep_equal(modified(b), { true, true, true })
  end)
  for _, part in ipairs({ "start", "target", "form" }) do
    focus(b[part])
    local ok, err = pcall(cmd, "q")
    assert(not ok and tostring(err):find("E37"), part .. " :q " .. tostring(err))
  end
  cmd("tabclose!")
  wait_for("cleanup", function()
    return vim.deep_equal(leftovers(), { 0, 0, 1 })
  end)
  -- with nothing unsaved, closing one window closes the whole form
  for _, part in ipairs({ "start", "target", "form" }) do
    cmd("FewerKeys new")
    focus(form_bufs()[part])
    cmd("q")
    wait_for(part .. " cleanup", function()
      return vim.deep_equal(leftovers(), { 0, 0, 1 })
    end)
  end
  cmd("FewerKeys new")
  fill("Quit", "P.", "", { "a" }, { "b" })
  focus(form_bufs().target)
  input(":wq<CR>")
  wait_for("wq cleanup", function()
    return vim.deep_equal(leftovers(), { 0, 0, 1 })
  end)
  eq({ "quit-2.json" }, files(), "reserved title")
end)

test(":q still warns after one of two changes is undone", function()
  cmd("FewerKeys new")
  local b = fill("T", "P.", "", { "a" }, { "b" })
  save(b)
  focus(b.start)
  input("iz<Esc>")
  wait_for("all modified", function()
    return vim.deep_equal(modified(b), { true, true, true })
  end)
  set(b.form, { "Title: Unsaved", "Prompt: P.", "Syntax: " })
  focus(b.start)
  input("u")
  wait_for("undo", function()
    return get(b.start)[1] == "a"
  end)
  local ok, err = pcall(cmd, "q")
  assert(not ok and tostring(err):find("E37"), ":q " .. tostring(err))
  eq("Title: Unsaved", get(b.form)[1], "form kept")
  -- and saving still clears all three
  clear_notes()
  save(b)
  eq({ false, false, false }, modified(b), "modified after save")
end)

test("ids: same title, another folder, and reserved words get a suffix", function()
  add("same")
  for _, title in ipairs({ "Same", "Same", "Edit", "???" }) do
    cmd("FewerKeys new")
    local b = fill(title, "P.", "", { "a" }, { "b" })
    save(b)
    cmd("tabclose")
  end
  eq({ "edit-2.json", "puzzle.json", "same-2.json", "same-3.json" }, files(), "files")
  eq("same-3", decode(mine .. "/same-3.json").id, "id")
end)

test("edit keeps source, unknown fields, id and file; an untouched save changes no bytes", function()
  local first = vim.fn.glob(root .. "/puzzles/*.json", true, true)[1]
  local file, shipped, own = vim.fs.basename(first), read_file(first), decode(first)
  write_file(shared .. "/" .. file, shipped)
  cmd("FewerKeys edit " .. own.id)
  local b = form_bufs()
  eq("Title: " .. own.title, get(b.form)[1], "title")
  eq(vim.split((own.start:gsub("\n$", "")), "\n", { plain = true }), get(b.start), "start")
  save(b)
  one_note(own.id, 2)
  eq(shipped, read_file(shared .. "/" .. file), "bytes")
  cmd("tabclose")
  for _, path in ipairs(vim.fn.glob(root .. "/puzzles/*.json", true, true)) do
    local name = vim.fs.basename(path)
    write_file(shared .. "/" .. name, read_file(path))
    cmd("FewerKeys edit " .. (name:gsub("%.json$", "")))
    local bufs = form_bufs()
    clear_notes()
    save(bufs)
    eq(read_file(path), read_file(shared .. "/" .. name), name)
    cmd("tabclose")
    wait_for("closed", function()
      return form_bufs().start == nil
    end)
  end
  vim.fn.delete(shared, "rf")
  clear_notes()

  add("odd-file", {
    source = { site = "s", url = "u" },
    zeta = { 1, 2.5, true, vim.NIL },
    alpha = { nested = vim.empty_dict(), list = {}, text = "é" },
    prompt = "Two\nlines.",
    start = "one\ntwo",
    target = "one",
    cursor = { line = 1, col = 2 },
  })
  cmd("FewerKeys edit odd-file")
  b = form_bufs()
  eq("Prompt: Two lines.", get(b.form)[2], "prompt")
  eq({ 2, 2 }, lua("return vim.api.nvim_win_get_cursor(vim.fn.win_findbuf(...)[1])", b.start), "stored cursor")
  set(b.form, { "Title: New title", "Prompt: Two lines.", "Syntax: text" })
  save(b)
  clear_notes()
  local text = read_file(shared .. "/odd-file.json")
  eq({
    id = "odd-file",
    title = "New title",
    prompt = "Two\nlines.",
    syntax = "text",
    start = "one\ntwo",
    target = "one",
    cursor = { line = 1, col = 2 },
    source = { site = "s", url = "u" },
    zeta = { 1, 2.5, true, vim.NIL },
    alpha = { nested = vim.empty_dict(), list = {}, text = "é" },
  }, vim.json.decode(text), "contents")
  assert(text:find('"nested": {}', 1, true) and text:find('"list": []', 1, true), text)
  local at = 0
  for _, key in ipairs({ "id", "title", "prompt", "syntax", "start", "target", "cursor", "source", "alpha", "zeta" }) do
    local found = text:find('\n  "' .. key .. '":', 1, true)
    assert(found and found > at, "key order: " .. key)
    at = found
  end
  assert(not text:find("odd-file.json", 1, true) and not text:find('"path"', 1, true), "path written")
  eq({}, files(), "nothing in the new-puzzle folder")
  eq(1, #vim.fn.glob(shared .. "/*", true, true), "files in the edited folder")
end)

-- local noon (or another time) on a day of March 2026 in the child's time zone
local function at(day, hour, min, sec)
  return lua("local d, h, m, s = ... return os.time({ year = 2026, month = 3, day = d, hour = h, min = m, sec = s })",
    day, hour or 12, min or 0, sec or 0)
end

local function set_now(epoch)
  lua("local t = ... require('fewerkeys.stats').now = function() return t end", epoch)
end

local function today()
  if session().open then
    cmd("FewerKeys quit")
  end
  cmd("FewerKeys today")
  wait_for("today", function()
    return session().open
  end)
  return session().id
end

test("daily: stable all day and after adding puzzles, no repeat until all are used", function()
  for _, id in ipairs({ "a", "b", "c" }) do
    add(id)
  end
  set_now(at(1, 0, 0, 0))
  local first = today()
  add("d")
  add("e")
  set_now(at(1, 23, 59, 59))
  eq(first, today(), "same day")
  local seen = { [first] = true }
  for day = 2, 5 do
    set_now(at(day))
    local id = today()
    assert(not seen[id], "repeated " .. id)
    seen[id] = true
  end
  -- all used: the least recently used comes first
  set_now(at(6))
  eq(first, today(), "least recently used")
  local stored = decode(data .. "/daily.json")
  -- a stored pick that no longer exists is replaced
  vim.fn.delete(shared .. "/" .. first .. ".json")
  local again = today()
  assert(again ~= first, "kept a deleted pick")
  eq(again, decode(data .. "/daily.json").days["2026-03-06"], "stored")
  eq(stored.days["2026-03-05"], decode(data .. "/daily.json").days["2026-03-05"], "history kept")
end)

test("daily: a damaged daily.json is reported once and replaced", function()
  add("a")
  for _, bad in ipairs({ "{nope", "[1,2]", '{"days":{"2026-03-01":5}}' }) do
    write_file(data .. "/daily.json", bad)
    set_now(at(1))
    clear_notes()
    today()
    one_note("daily.json", 3)
    today()
    eq({}, notes(), "second time")
    eq("a", decode(data .. "/daily.json").days["2026-03-01"], "replaced")
  end
end)

for _, tz in ipairs({ "America/Sao_Paulo", "Asia/Tokyo" }) do
  test("daily: changes at local midnight in " .. tz, function()
    add("a")
    add("b")
    eq(tz == "Asia/Tokyo" and "+0900" or "-0300", lua("return os.date('%z')"), "time zone")
    set_now(at(1, 23, 59, 59))
    local first = today()
    set_now(at(2, 0, 0, 0))
    assert(today() ~= first, "same pick after midnight")
    local days = decode(data .. "/daily.json").days
    eq(first, days["2026-03-01"], "first date")
    assert(days["2026-03-02"], "second date")
  end, tz)
end

local function attempt(id, epoch, count, ms)
  return vim.json.encode({
    puzzle_id = id,
    solved_at = lua("return os.date('!%Y-%m-%dT%H:%M:%SZ', ...)", epoch),
    ms = ms or 1000,
    count = count or 3,
    keys = {},
  })
end

local function streak()
  return lua([[return require("fewerkeys.stats").streak()]])
end

for _, tz in ipairs({ "America/Sao_Paulo", "Asia/Tokyo" }) do
  test("streak in " .. tz, function()
    local days = { ["2026-03-01"] = "a", ["2026-03-02"] = "b", ["2026-03-03"] = "c", ["2026-03-04"] = "d" }
    write_file(data .. "/daily.json", vim.json.encode({ days = days }))
    local function check(want, log, what)
      write_file(data .. "/attempts.jsonl", table.concat(log, "\n") .. "\n")
      eq(want, streak(), what)
    end
    -- late and early in the local day, where the UTC date differs
    local a, b, c, d = at(1, 23, 30), at(2, 0, 30), at(3, 23, 30), at(4, 0, 30)
    set_now(at(4))
    check(0, {}, "no log")
    check(1, { attempt("d", d) }, "today only")
    check(4, { attempt("a", a), attempt("b", b), attempt("c", c), attempt("d", d) }, "several days")
    check(1, { attempt("a", a), attempt("b", b), attempt("d", d) }, "a gap")
    check(3, { attempt("a", a), attempt("b", b), attempt("c", c) }, "today not yet solved")
    check(1, { attempt("a", a), attempt("b", at(3)), attempt("c", c) }, "daily solved a day late")
    check(1, { attempt("a", a), attempt("c", b), attempt("c", c) }, "another puzzle solved instead")
    check(0, { attempt("a", a) }, "old")
  end, tz)
end

test("history: exact numbers from a log with damaged lines; <CR> plays, q closes", function()
  add("a")
  add("b", { title = "Bee" })
  add("c")
  write_file(data .. "/daily.json", vim.json.encode({ days = { ["2026-03-04"] = "a" } }))
  set_now(at(4))
  write_file(data .. "/attempts.jsonl", table.concat({
    attempt("a", at(2), 9, 4000),
    "{broken",
    attempt("a", at(4), 7, 9000),
    "42",
    attempt("a", at(3), 12, 2500),
    '{"puzzle_id":"a","solved_at":"yesterday","ms":1,"count":1}',
    '{"puzzle_id":"c","solved_at":"2026-03-04T12:00:00Z","ms":1}',
    attempt("gone", at(4), 1, 1),
    attempt("b", at(1), 5, 1200),
    "",
  }, "\n") .. "\n")
  cmd("FewerKeys history")
  one_note("4 damaged lines", 3)
  local function lines()
    return vim.tbl_map(function(l)
      return (l:gsub("%s+", " "))
    end, lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"))
  end
  eq({
    "current streak: 1",
    "solved: 2 of 3",
    "",
    "Title a best 7 keys best 2.5s 3 solves 2026-03-04",
    "gone (removed) best 1 keys best 0.0s 1 solve 2026-03-04",
    "Bee best 5 keys best 1.2s 1 solve 2026-03-01",
  }, lines(), "history")
  eq({ false, "nofile", 2 }, lua("return { vim.bo.modifiable, vim.bo.buftype, #vim.api.nvim_list_wins() }"), "window")
  input("q")
  wait_for("closed", function()
    return lua("return #vim.api.nvim_list_wins()") == 1
  end)
  cmd("FewerKeys history")
  clear_notes()
  input("5G<CR>")
  wait_for("message for the removed puzzle", function()
    return #notes() > 0
  end)
  one_note("fewerkeys: this puzzle was removed", 3)
  eq({ 2, false }, { lua("return #vim.api.nvim_list_wins()"), session().open }, "the window stays")
  input("gg<CR>")
  input("4G<CR>")
  wait_for("play a", function()
    return session().open and session().id == "a"
  end)
  eq(0, lua([[return #vim.tbl_filter(function(b) return vim.api.nvim_buf_get_name(b):match("history") end,
    vim.api.nvim_list_bufs())]]), "history buffer")

  clear_notes()
  lua([[vim.ui.select = function(items, opts) _G.shown = vim.tbl_map(opts.format_item, items) end]])
  cmd("FewerKeys")
  eq({ "Title a  best 7 keys", "Bee  best 5 keys", "Title c  new" }, lua("return _G.shown"), "picker")
  eq({}, notes(), "picker messages")
end)

test("wrong arguments and completion", function()
  add("a")
  add("b")
  for _, form in ipairs({ "edit", "edit a b", "new x", "today x", "history x", "retry x", "quit x" }) do
    cmd("FewerKeys " .. form)
    one_note("usage", 4)
  end
  cmd("FewerKeys edit nope")
  one_note("nope", 4)
  cmd("FewerKeys nope again")
  one_note("nope again", 4)
  local function complete(line)
    return lua("return vim.fn.getcompletion(..., 'cmdline')", line)
  end
  eq({ "a", "b", "retry", "quit", "new", "edit", "today", "history", "coach" }, complete("FewerKeys "), "all")
  eq({ "a", "b" }, complete("FewerKeys edit "), "ids after edit")
  eq({ "b" }, complete("FewerKeys edit b"), "prefix after edit")
  eq({}, complete("FewerKeys today "), "nothing after today")
  eq({ "a", "b" }, complete("Few edit "), "ids after an abbreviated edit")
  eq({ "b" }, complete("F edit b"), "one letter is enough")
  eq({}, complete("Fewer today "), "nothing after an abbreviated today")
end)

test("every form refuses inside the command-line window", function()
  add("a")
  lua([[vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one" })]])
  input("q:")
  wait_for("cmdwin", function()
    return lua("return vim.fn.getcmdwintype()") == ":"
  end)
  for _, form in ipairs({ "FewerKeys new", "1,1FewerKeys new", "FewerKeys edit a", "FewerKeys today", "FewerKeys history", "FewerKeys", "FewerKeys a" }) do
    lua([[_G.notes, vim.v.errmsg = {}, ""]])
    input(":" .. form .. "<CR>")
    wait_for("message for " .. form, function()
      return lua("return #_G.notes > 0 or vim.v.errmsg ~= ''")
    end)
    eq("", lua("return vim.v.errmsg"), form .. " error")
    one_note("command-line window")
    eq({ ":", 1 }, lua("return { vim.fn.getcmdwintype(), #vim.api.nvim_list_tabpages() }"), form)
  end
  eq(nil, read_file(data .. "/daily.json"), "no pick stored")
end)

finish(failed == 0 and 0 or 1)
