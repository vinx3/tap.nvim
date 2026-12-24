local M = {}

-- a single trailing newline ends the last line, as in a text file
local function split_lines(text)
  return vim.split((text:gsub("\r\n", "\n"):gsub("\n$", "")), "\n", { plain = true })
end

local function normalize(lines)
  local out = vim.tbl_map(function(line)
    return (line:gsub("%s+$", ""))
  end, lines)
  while #out > 0 and out[#out] == "" do
    table.remove(out)
  end
  return out
end

function M.matches(lines, target_lines)
  return vim.deep_equal(normalize(lines), normalize(target_lines))
end

-- ids are :FewerKeys arguments, so they must not collide with its subcommands
local reserved = {}
for _, word in ipairs({ "retry", "quit", "new", "edit", "today", "history", "import", "coach" }) do
  reserved[word] = true
end

M.split_lines = split_lines

local function validate(p)
  if type(p) ~= "table" then
    return "not a JSON object"
  end
  for _, field in ipairs({ "id", "title", "prompt", "start", "target" }) do
    if type(p[field]) ~= "string" or p[field] == "" then
      return field .. " must be a non-empty string"
    end
  end
  if not p.id:match("^[a-z0-9-]+$") or reserved[p.id] then
    return "id must be lowercase letters, digits or '-', and not a :FewerKeys subcommand"
  end
  if p.title:match("[\r\n]") then
    return "title must be a single line"
  end
  if p.syntax ~= nil and not (type(p.syntax) == "string" and p.syntax:match("^[A-Za-z0-9_.-]+$")) then
    return "syntax must be a filetype name"
  end
  local lines = split_lines(p.start)
  local line, col = vim.tbl_get(p, "cursor", "line"), vim.tbl_get(p, "cursor", "col")
  if type(line) ~= "number" or type(col) ~= "number" or line % 1 ~= 0 or col % 1 ~= 0 then
    return "cursor must have integer line and col"
  end
  if line < 0 or line >= #lines or col < 0 or col >= math.max(#lines[line + 1], 1) then
    return "cursor is outside start"
  end
  if M.matches(lines, split_lines(p.target)) then
    return "start already matches target"
  end
end

M.validate = validate

-- `path` is where the puzzle came from and is not part of the file
function M.load(path)
  local ok, p = pcall(function()
    return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
  end)
  if not ok then
    return nil, "invalid JSON"
  end
  local reason = validate(p)
  if reason then
    return nil, reason
  end
  p.path = path
  p.start_lines = split_lines(p.start)
  p.target_lines = split_lines(p.target)
  return p
end

function M.list(dirs, quiet)
  local list, seen = {}, {}
  local function warn(path, reason)
    if not quiet then
      vim.notify(("fewerkeys: skipped %s: %s"):format(path, reason), vim.log.levels.WARN)
    end
  end
  for _, dir in ipairs(dirs) do
    local names = {}
    for name in vim.fs.dir(dir) do
      if name:match("%.json$") then
        table.insert(names, name)
      end
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local path = vim.fs.joinpath(dir, name)
      local p, reason = M.load(path)
      if not p then
        warn(path, reason)
      elseif seen[p.id] then
        warn(path, "duplicate id " .. p.id)
      else
        seen[p.id] = true
        table.insert(list, p)
      end
    end
  end
  return list
end

return M
