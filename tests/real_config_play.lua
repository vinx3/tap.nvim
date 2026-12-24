-- nvim --headless -u NONE -l tests/real_config_play.lua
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

test("user config loads, with the code from this folder", function()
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
      if what == "data" and debug.getinfo(2, "S").source:find(root .. "/lua/fewerkeys/", 1, true) then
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
    vim.cmd("runtime plugin/fewerkeys.lua")
    -- the config has its own copy of this plugin: test this one, and never write with the other
    for _, name in ipairs({ "fewerkeys", "fewerkeys.session", "fewerkeys.coach" }) do
      local module = require(name)
      local fn = module.setup or module.open
      assert(vim.startswith(debug.getinfo(fn, "S").source, "@" .. root .. "/lua/"), name .. " is not from " .. root)
    end
    _G.notes = {}
    vim.notify = function(msg, level) table.insert(_G.notes, { msg = msg, level = level }) end
    require("fewerkeys").setup({ puzzle_dirs = { root .. "/tests/fixtures" } })
  ]], root, tmp)
end)

if failed > 0 then
  finish(1)
end

local function notes()
  -- the config and the fixtures' one broken puzzle have warnings of their own
  return vim.tbl_filter(function(msg)
    return vim.startswith(msg, "fewerkeys: ") and not vim.startswith(msg, "fewerkeys: skipped")
  end, lua("return vim.tbl_map(function(n) return n.msg end, _G.notes)"))
end

local function play()
  lua([[_G.notes = {} vim.v.errmsg = ""]])
  request("nvim_command", "FewerKeys substitute")
  assert(
    poll(3000, function()
      return lua([[
        local s = require("fewerkeys.session").current
        return s ~= nil and #s.keys == 0 and vim.api.nvim_get_current_buf() == s.buf
      ]])
    end),
    "puzzle did not open"
  )
end

local function keys()
  return lua([[return table.concat(vim.tbl_map(function(k) return k.key end, require("fewerkeys.session").current.keys))]])
end

-- type, wait for a message, and give a late error or key the chance to show up
local function says(typed, message, logged)
  lua([[_G.notes = {} vim.v.errmsg = ""]])
  input(typed)
  poll(2000, function()
    return #notes() > 0
  end)
  vim.wait(200)
  eq({ message }, notes(), "notes")
  eq("", lua("return vim.v.errmsg"), "errmsg")
  eq("n", lua("return vim.api.nvim_get_mode().mode"), "mode")
  eq(logged, keys(), "keys")
end

local refusal = "fewerkeys: not solved: line 1 differs (no :w needed)"

test("the user's <C-s> in a puzzle: the message, no E382, its <Esc> runs", function()
  assert(
    poll(5000, function()
      return lua([[return vim.fn.maparg("<C-s>", "i"):lower()]]) == "<cmd>w<cr><esc>"
    end),
    "the config has no <C-s> save mapping"
  )
  play()
  says("iz<C-s>", refusal, "iz<C-S>")
  play()
  says("x<C-s>", refusal, "x<C-S>")
end)

test("a :FewerKeys command typed in the user's config is not counted", function()
  play()
  input("l")
  says(":FewerKeys nothing<CR>", "fewerkeys: unknown puzzle id: nothing", "l")
end)

finish(failed == 0 and 0 or 1)
