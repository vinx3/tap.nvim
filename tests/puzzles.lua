-- nvim --headless -u NONE -l tests/puzzles.lua [dir]
local root = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h:h")
package.path = root .. "/lua/?.lua;" .. package.path
local puzzle = require("fewerkeys.puzzle")
local dir = arg[1] or (root .. "/puzzles")

local passed, failed = 0, 0

local function check(ok, what)
  if ok then
    passed = passed + 1
  else
    failed = failed + 1
    io.write(("FAIL %s\n"):format(what))
  end
end

local reserved = { retry = true, quit = true, new = true, edit = true, today = true, history = true, import = true, coach = true }

local function words(s)
  return #vim.split(s, "%s+", { trimempty = true })
end

local function sentences(s)
  local _, n = (s .. " "):gsub("[.!?]%s", "")
  return n
end

local files = vim.fn.glob(dir .. "/*.json", true, true)
check(#files > 0, "no puzzle files in " .. dir)

local ids = {}
for _, path in ipairs(files) do
  local name = vim.fn.fnamemodify(path, ":t:r")
  local p, reason = puzzle.load(path)
  check(p, ("%s: does not load: %s"):format(name, reason))
  if p then
    check(p.id == name, name .. ": id differs from file name")
    check(p.id:match("^[a-z0-9-]+$") and not reserved[p.id], name .. ": bad or reserved id")
    check(not ids[p.id], name .. ": duplicate id")
    ids[p.id] = true

    local n = words(p.title)
    check(n >= 2 and n <= 5, name .. ": title must be 2 to 5 words")
    check(p.title:match("^%u") and not p.title:match("[\r\n]"), name .. ": title must be one capitalised line")

    check(vim.fn.strchars(p.prompt) <= 200, name .. ": prompt is over 200 characters")
    local s = sentences(p.prompt)
    check(s >= 1 and s <= 2 and p.prompt:match("[.!?]$"), name .. ": prompt must be 1 or 2 sentences")
    check(not p.prompt:match("[\r\n]"), name .. ": prompt must be one line")
  end
end

local warnings = {}
vim.notify = function(msg)
  table.insert(warnings, msg)
end
local listed = puzzle.list({ dir })
check(#warnings == 0, "list() warned: " .. table.concat(warnings, "; "))
check(#listed == #files, ("list() returned %d of %d files"):format(#listed, #files))

io.write(("\n%d passed, %d failed\n"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
