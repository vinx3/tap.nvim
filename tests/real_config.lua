-- nvim --headless -u NONE -l tests/real_config.lua
-- Drives the user's own config. The plugin's data folder is redirected, so their attempts stay untouched.
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
local passed, failed, child = 0, 0, nil
local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")

local function finish(code)
  vim.fn.delete(tmp, "rf")
  if child then
    child.process:kill("sigterm")
  end
  io.write(("\n%d passed, %d failed\n"):format(passed, failed))
  os.exit(code)
end

vim.uv.new_timer():start(55000, 0, function()
  io.write("\nwatchdog: suite exceeded 55 seconds\n")
  failed = failed + 1
  io.write(("%d passed, %d failed\n"):format(passed, failed))
  os.exit(1)
end)

-- jobstart()'s RPC channel closes on the "redraw" events an attached UI receives, so speak msgpack-RPC directly
local function spawn()
  local stdin, stdout = vim.uv.new_pipe(), vim.uv.new_pipe()
  local unpack_next = vim.mpack.Unpacker()
  local self = { responses = {}, id = 0, stdin = stdin }
  self.process = assert(vim.uv.spawn(vim.v.progpath, {
    args = { "--embed", "-n", "-i", "NONE" },
    stdio = { stdin, stdout, nil },
  }, function()
    self.exited = true
  end))
  stdout:read_start(function(_, data)
    local pos = 1
    while data and pos <= #data do
      local message
      message, pos = unpack_next(data, pos)
      if message and message[1] == 1 then
        self.responses[message[2]] = { error = message[3], result = message[4] }
      end
    end
  end)
  return self
end

local function request(method, ...)
  child.id = child.id + 1
  local id = child.id
  child.stdin:write(vim.mpack.encode({ 0, id, method, { ... } }))
  vim.wait(10000, function()
    return child.responses[id] ~= nil or child.exited
  end, 5)
  local response = assert(child.responses[id], "no response to " .. method)
  if response.error ~= vim.NIL then
    error(vim.inspect(response.error), 2)
  end
  return response.result
end

local function lua(code, ...)
  return request("nvim_exec_lua", code, { ... })
end

local function input(keys)
  request("nvim_input", keys)
end

-- poll outside vim.wait(), because each check is itself a request that waits
local function poll(ms, fn)
  local deadline = vim.uv.now() + ms
  repeat
    if fn() then
      return true
    end
    vim.wait(20)
  until vim.uv.now() > deadline
  return false
end

local function eq(expected, actual, what)
  if not vim.deep_equal(expected, actual) then
    error(("%s: expected %s, got %s"):format(what, vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function state()
  return lua([[
    local s = require("tap.session").current
    return {
      keys = vim.tbl_map(function(k) return k.key end, s.keys),
      line = vim.api.nvim_buf_get_lines(s.buf, 0, 1, false)[1],
      mode = vim.api.nvim_get_mode().mode,
    }
  ]])
end

local function guiw(gap)
  if gap == 0 then
    input("gUiw")
  else
    for key in ("gUiw"):gmatch(".") do
      input(key)
      vim.wait(gap)
    end
  end
  local s
  poll(3000, function()
    s = state()
    return s.line == "HELLO world" and s.mode == "n" and #s.keys >= 4
  end)
  -- which-key re-feeds after its own delay, so give a late extra key the chance to show up
  vim.wait(500)
  s = state()
  eq("HELLO world", s.line, "edit")
  eq({ "g", "U", "i", "w" }, s.keys, "keys")
end

local function which_key_attached()
  return lua([[
    return #vim.tbl_filter(function(m)
      return (m.desc or ""):find("which-key-trigger", 1, true) ~= nil
    end, vim.api.nvim_buf_get_keymap(0, "n")) > 0
  ]])
end

local function type_keys(keys, gap)
  if gap == 0 then
    return input(table.concat(keys))
  end
  for _, key in ipairs(keys) do
    input(key)
    vim.wait(gap)
  end
end

-- one entry per key, as typed
local function tokens(text)
  local out, i = {}, 1
  while i <= #text do
    local token = text:match("^<[%a%-]+>", i) or text:sub(i, i)
    table.insert(out, token)
    i = i + #token
  end
  return out
end

local function logged(keys)
  local names = { [" "] = "<Space>", ["<C-f>"] = "<C-F>", ["<C-w>"] = "<C-W>" }
  return vim.tbl_map(function(k)
    return names[k] or k
  end, keys)
end

local function attempts()
  local path = tmp .. "/tap/attempts.jsonl"
  if vim.fn.filereadable(path) == 0 then
    return {}
  end
  return vim.tbl_map(vim.json.decode, vim.fn.readfile(path))
end

local function play(id)
  request("nvim_command", "Tap " .. id)
  assert(
    poll(3000, function()
      return lua([[
        local s = require("tap.session").current
        return s ~= nil and s.puzzle.id == ... and #s.keys == 0 and vim.api.nvim_get_current_buf() == s.buf
      ]], id)
    end),
    "puzzle did not open: " .. id
  )
end

local function solves(text, gap)
  play("substitute")
  local before, keys = #attempts(), tokens(text)
  type_keys(keys, gap)
  poll(3000, function()
    return #attempts() > before
  end)
  vim.wait(500)
  local got = lua([[
    local s = require("tap.session").current
    return {
      keys = vim.tbl_map(function(k) return k.key end, s.keys),
      lines = vim.api.nvim_buf_get_lines(s.buf, 0, -1, false),
      target = s.puzzle.target_lines,
      solved = s.solved,
    }
  ]])
  eq(logged(keys), got.keys, "keys")
  eq(#keys, #got.keys, "count")
  eq(got.target, got.lines, "text")
  eq(true, got.solved, "solved")
  eq(before + 1, #attempts(), "attempts")
  eq(#keys, attempts()[before + 1].count, "saved count")
  eq(got.keys, vim.tbl_map(function(k) return k.key end, attempts()[before + 1].keys), "saved keys")
end

local function vim_buffer_edits()
  request("nvim_command", "tabfirst")
  lua([[vim.api.nvim_set_current_buf(_G.vimbuf); vim.api.nvim_buf_set_lines(0, 0, -1, false, { "hello world" })]])
  input("gg0")
  assert(poll(3000, which_key_attached), "which-key is not active in the vim buffer")
  type_keys(tokens("gUiw"), 400)
  vim.wait(500)
  eq({ "HELLO world" }, lua("return vim.api.nvim_buf_get_lines(0, 0, -1, false)"), "vim buffer text")
  eq("n", lua("return vim.api.nvim_get_mode().mode"), "mode")
end

local function test(name, fn)
  local ok, err = pcall(fn)
  if ok then
    passed = passed + 1
    io.write("ok   " .. name .. "\n")
  else
    failed = failed + 1
    io.write("FAIL " .. name .. "\n     " .. tostring(err):gsub("\n", "\n     ") .. "\n")
  end
end

test("user config loads with which-key", function()
  child = spawn()
  request("nvim_ui_attach", 120, 40, { ext_linegrid = true })
  assert(
    poll(20000, function()
      return lua([[return package.loaded["which-key.config"] ~= nil and require("which-key.config").loaded == true]])
    end),
    "which-key did not load"
  )
  lua([[
    local root, tmp = ...
    local stdpath = vim.fn.stdpath
    -- only the plugin is redirected, the rest of the config still needs the real data folder
    vim.fn.stdpath = function(what)
      if what == "data" and debug.getinfo(2, "S").source:find(root .. "/lua/tap/", 1, true) then
        return tmp
      end
      return stdpath(what)
    end
    -- the config syncs yanks and deletes to the system clipboard: keep the user's own contents
    local clip = { {}, "v" }
    local function copy(lines, regtype) clip = { lines, regtype } end
    local function paste() return clip end
    vim.g.clipboard = { name = "test", copy = { ["+"] = copy, ["*"] = copy }, paste = { ["+"] = paste, ["*"] = paste } }
    vim.g.loaded_clipboard_provider = nil
    vim.cmd("runtime autoload/provider/clipboard.vim")
    vim.opt.runtimepath:prepend(root)
    vim.cmd("runtime plugin/tap.lua")
    -- the config has its own copy of this plugin: test this one, and never write with the other
    for _, name in ipairs({ "tap", "tap.session", "tap.coach" }) do
      local module = require(name)
      local fn = module.setup or module.open
      assert(vim.startswith(debug.getinfo(fn, "S").source, "@" .. root .. "/lua/"), name .. " is not from " .. root)
    end
    _G.notes = {}
    vim.notify = function(msg, level) table.insert(_G.notes, { msg = msg, level = level }) end
    require("tap").setup({ puzzle_dirs = { root .. "/tests/fixtures" } })
  ]], root, tmp)
  -- a vim file the user had open before the puzzle
  request("nvim_command", "enew | setlocal buftype=nofile filetype=vim")
  lua("_G.vimbuf = vim.api.nvim_get_current_buf()")
  assert(poll(3000, which_key_attached), "which-key did not attach to the vim buffer")
  request("nvim_command", "Tap plain")
  assert(
    poll(3000, function()
      return lua("return vim.bo.filetype") == "tappuzzle"
    end),
    "puzzle did not open"
  )
end)

if failed > 0 then
  finish(1)
end

test("gUiw = 4 at full speed", function()
  guiw(0)
end)

test("gUiw = 4 with 400 ms between keys", function()
  request("nvim_command", "Tap retry")
  guiw(400)
end)

test("an unsolved puzzle says what is missing, in the winbar and on :w", function()
  play("substitute")
  local function winbar()
    return lua([[return vim.wo[require("tap.session").current.play_win].winbar]])
  end
  input("x")
  assert(
    poll(1000, function()
      return winbar():match("s%%< line 1 differs$") ~= nil
    end),
    "winbar: " .. winbar()
  )
  lua([[_G.notes = {} vim.v.errmsg = ""]])
  input(":w<CR>")
  poll(1000, function()
    return lua("return #_G.notes") > 0
  end)
  eq(
    { "tap: not solved: line 1 differs (no :w needed)" },
    lua("return vim.tbl_map(function(n) return n.msg end, _G.notes)"),
    "notes"
  )
  eq("", lua("return vim.v.errmsg"), "errmsg")
end)

for _, case in ipairs({
  { "<C-f>", ":%s/foo/BAR<C-f>guiw<CR>", 17 },
  { "q:", "q:i%s/foo/xx bar<Esc>0fxdw<CR>", 23 },
  -- enters the window in normal mode and uses a which-key prefix there
  { "q: then g", "q:i%s/foo/BAR<Esc>guiw<CR>", 19 },
}) do
  for _, gap in ipairs({ 0, 400 }) do
    test(("%s: %d keys, %d ms between keys"):format(case[1], case[3], gap), function()
      eq(case[3], #tokens(case[2]), "length of the sequence")
      solves(case[2], gap)
    end)
  end
end

-- the search windows have no filetype of their own
for open, close in pairs({ ["q/"] = ":q<CR>", ["q?"] = "<C-w>c" }) do
  test(open .. ": prefix keys count once, " .. close .. " closes", function()
    play("substitute")
    local keys = tokens(open .. "ifoo<Esc>guiw" .. close)
    type_keys(keys, 400)
    vim.wait(500)
    eq("", lua("return vim.fn.getcmdwintype()"), "window closed")
    eq(logged(keys), state().keys, "keys")
  end)
end

local function cmdwin_settings()
  input("q:")
  assert(
    poll(3000, function()
      return lua("return vim.fn.getcmdwintype()") == ":"
    end),
    "command-line window did not open"
  )
  local got = lua([==[
    return {
      syntax = vim.bo.syntax,
      iskeyword = vim.bo.iskeyword,
      keywordprg = vim.bo.keywordprg,
      commentstring = vim.bo.commentstring,
      section = vim.fn.maparg("]]", "n"),
    }
  ]==])
  input(":q<CR>")
  assert(
    poll(3000, function()
      return lua("return vim.fn.getcmdwintype()") == ""
    end),
    "command-line window did not close"
  )
  return got
end

test("the puzzle's command-line window keeps the vim settings", function()
  play("substitute")
  local during = cmdwin_settings()
  request("nvim_command", "tabfirst")
  eq(cmdwin_settings(), during, "settings")
  request("nvim_command", "tablast")
end)

test("a vim buffer opened before the puzzle edits during it", function()
  vim_buffer_edits()
end)

test(":Ta, typed in the user's config, runs the command", function()
  lua("_G.notes = {}")
  input(":Ta nothing<CR>")
  assert(
    poll(3000, function()
      return lua([[return #vim.tbl_filter(function(n) return n.msg == "tap: unknown puzzle id: nothing" end, _G.notes) == 1]])
    end),
    "no answer from :Ta"
  )
end)

test("quit removes the on_key callback", function()
  local open = lua("return vim.on_key()")
  request("nvim_command", "Tap quit")
  eq(open - 1, lua("return vim.on_key()"), "callbacks")
end)

test("after the puzzle, vim buffers and command-line windows keep which-key", function()
  vim_buffer_edits()
  eq(false, lua([[return vim.tbl_contains(require("which-key.config").disable.ft, "vim")]]), "vim excluded")
  request("nvim_command", "enew | setlocal buftype=nofile filetype=vim")
  assert(poll(3000, which_key_attached), "which-key did not attach to a new vim buffer")
  input("q:")
  assert(poll(3000, which_key_attached), "which-key did not attach to an ordinary command-line window")
  eq("vim", lua("return vim.bo.filetype"), "filetype")
  input(":q<CR>")
end)

test("the coach split during a puzzle: not counted, then solve, retry and quit", function()
  play("substitute")
  lua([[
    local tmp = ...
    vim.fn.mkdir(tmp .. "/coach/node_modules", "p")
    vim.fn.mkdir(tmp .. "/coach/src", "p")
    vim.fn.writefile({ "sleep 30" }, tmp .. "/coach/src/coach.ts")
    local c = require("tap.coach")
    c.dir, c.node = tmp .. "/coach", "sh"
    _G.notes = {}
    vim.v.errmsg = ""
  ]], tmp)
  input(":Tap coach<CR>")
  assert(poll(3000, function()
    return lua("return vim.bo.buftype") == "terminal"
  end), "no split")
  input("i")
  assert(poll(3000, function()
    return lua("return vim.api.nvim_get_mode().mode") == "t"
  end), "not typing in the split")
  input("why xyz<CR>")
  input("<C-\\><C-n>")
  vim.wait(300)
  local function where()
    return lua([[
      local s = require("tap.session").current
      local win = vim.api.nvim_get_current_win()
      return win == s.play_win and "play" or win == s.target_win and "target" or win == s.header_win and "header" or "other"
    ]])
  end
  -- the two ways back that the README gives, each from the split
  local split = lua("return vim.api.nvim_get_current_win()")
  local function reaches(wanted, what)
    poll(3000, function()
      return where() == wanted
    end)
    eq(wanted, where(), what)
  end
  input("<C-w>p")
  reaches("play", "back with <C-w>p")
  eq({}, state().keys, "keys")
  lua("vim.api.nvim_set_current_win(...)", split)
  input("<C-w>h")
  poll(3000, function()
    return where() ~= "other"
  end)
  local landed = where()
  io.write("     <C-w>h from the split goes to: " .. landed .. "\n")
  input(landed == "header" and "<C-w>j" or landed == "target" and "<C-w>h" or "")
  reaches("play", "back with <C-w>h")
  eq({}, state().keys, "keys")
  local before = #attempts()
  type_keys(tokens(":%s/foo/bar/g<CR>"), 0)
  assert(poll(3000, function()
    return #attempts() > before
  end), "not solved: " .. state().line)
  input("r")
  assert(poll(3000, function()
    return lua("local s = require('tap.session').current return not s.solved and s.float_win == nil")
  end), "no retry")
  input(":Tap quit<CR>")
  assert(poll(3000, function()
    return lua("return require('tap.session').current == nil")
  end), "no quit")
  eq({ "", {} }, lua("return { vim.v.errmsg, _G.notes }"), "errors")
end)

finish(failed == 0 and 0 or 1)
