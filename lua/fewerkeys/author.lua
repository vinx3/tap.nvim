local puzzle = require("fewerkeys.puzzle")

local M = {}

local labels = { "Title", "Prompt", "Syntax" }
local parts = { "form", "start", "target" }
local forms = 0

local key_order = {
  [""] = { "id", "title", "prompt", "syntax", "start", "target", "cursor", "source" },
  cursor = { "line", "col" },
  source = { "site", "url" },
}

local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

-- vim.json.encode() escapes "/" and cannot indent
local function quote(s)
  return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
    return escapes[c] or ("\\u%04x"):format(c:byte())
  end) .. '"'
end

local function ordered_keys(t, first)
  local keys, seen = {}, {}
  for _, key in ipairs(first) do
    if t[key] ~= nil then
      table.insert(keys, key)
      seen[key] = true
    end
  end
  local rest = vim.tbl_filter(function(key)
    return not seen[key]
  end, vim.tbl_keys(t))
  table.sort(rest)
  return vim.list_extend(keys, rest)
end

local function encode(value, indent, name)
  if type(value) == "string" then
    return quote(value)
  end
  if type(value) ~= "table" then
    return value == vim.NIL and "null" or vim.json.encode(value)
  end
  -- an empty JSON object decodes to vim.empty_dict(), which only its metatable tells from a list
  local is_list = getmetatable(value) ~= getmetatable(vim.empty_dict()) and vim.islist(value)
  local open, close = is_list and "[" or "{", is_list and "]" or "}"
  local inner, out = indent .. "  ", {}
  if is_list then
    for _, item in ipairs(value) do
      table.insert(out, inner .. encode(item, inner))
    end
  else
    for _, key in ipairs(ordered_keys(value, key_order[name] or {})) do
      table.insert(out, inner .. quote(key) .. ": " .. encode(value[key], inner, key))
    end
  end
  if #out == 0 then
    return open .. close
  end
  return open .. "\n" .. table.concat(out, ",\n") .. "\n" .. indent .. close
end

-- write `value` as JSON, through a temporary file so that a failure leaves the old file alone
function M.write(path, value)
  local uv = vim.uv
  path = uv.fs_realpath(path) or path
  local tmp = ("%s.%d.tmp"):format(path, uv.os_getpid())
  local text = encode(value, "", "") .. "\n"
  local ok, err = pcall(function()
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local fd = assert(uv.fs_open(tmp, "w", 420))
    local written, write_err = uv.fs_write(fd, text)
    assert(uv.fs_close(fd))
    assert(written == #text, write_err or "short write")
    local stat = uv.fs_stat(path)
    if stat then
      assert(uv.fs_chmod(tmp, stat.mode % 4096))
    end
    assert(uv.fs_rename(tmp, path))
  end)
  if not ok then
    uv.fs_unlink(tmp)
  end
  return ok, err
end

local function new_dir()
  return vim.fn.stdpath("data") .. "/fewerkeys/puzzles"
end

-- a slug of the title that no puzzle and no file in a puzzle folder uses
local function new_id(title, dirs)
  local slug = title:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-", ""):gsub("%-$", "")
  if slug == "" then
    slug = "puzzle"
  end
  local all = vim.list_extend({ new_dir() }, dirs)
  local taken = {}
  for _, p in ipairs(puzzle.list(all, true)) do
    taken[p.id] = true
  end
  local function free(id)
    -- reserved words fail validation
    local probe = { id = id, title = "t", prompt = "p", start = "a", target = "b", cursor = { line = 0, col = 0 } }
    if taken[id] or puzzle.validate(probe) then
      return false
    end
    for _, dir in ipairs(all) do
      if vim.uv.fs_stat(vim.fs.joinpath(dir, id .. ".json")) then
        return false
      end
    end
    return true
  end
  local id, n = slug, 1
  while not free(id) do
    n = n + 1
    id = slug .. "-" .. n
  end
  return id
end

local function get_lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function one_line(text)
  return (text:gsub("[\r\n]+", " "))
end

local function read_form(buf)
  local lines = get_lines(buf)
  while #lines > #labels and lines[#lines] == "" do
    table.remove(lines)
  end
  local values = {}
  for i, label in ipairs(labels) do
    local value = #lines == #labels and lines[i]:match("^" .. label .. ":(.*)$")
    if not value then
      return nil, "the form needs one line each for Title:, Prompt: and Syntax:"
    end
    values[label:lower()] = vim.trim(value)
  end
  return values
end

-- the buffer as puzzle text, keeping the old string while its lines are unchanged
local function text_of(buf, old)
  local lines = get_lines(buf)
  if old and vim.deep_equal(lines, puzzle.split_lines(old)) then
    return old
  end
  if #lines == 1 and lines[1] == "" then
    return ""
  end
  return table.concat(lines, "\n") .. "\n"
end

-- the window the puzzle's cursor is taken from
local function start_window(f)
  local function shows_start(win)
    return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == f.bufs.start
  end
  local current = vim.api.nvim_get_current_win()
  if shows_start(current) then
    return current
  end
  return vim.iter(f.used):find(shows_start) or vim.fn.win_findbuf(f.bufs.start)[1]
end

local function start_cursor(f)
  local win = start_window(f)
  if not win then
    return f.cursor
  end
  local row, col = unpack(vim.api.nvim_win_get_cursor(win))
  local line = vim.api.nvim_buf_get_lines(f.bufs.start, row - 1, row, false)[1]
  -- <Esc> will move left one character; f.inside, because :wa switches windows to write
  if f.inside and col > 0 and vim.api.nvim_get_mode().mode:match("^[iR]") then
    col = vim.fn.byteidx(line, vim.fn.charidx(line, col - 1))
  end
  -- a save from insert mode can leave the cursor past the last character
  col = math.min(col, math.max(#line - 1, 0))
  if col > 0 then
    col = col + vim.str_utf_start(line, col + 1)
  end
  return { line = row - 1, col = col }
end

local function read_file(path)
  local file = io.open(path, "rb")
  if not file then
    return nil
  end
  local text = file:read("*a")
  file:close()
  return text
end

local function build(f)
  local values, reason = read_form(f.bufs.form)
  if not values then
    return nil, reason
  end
  local data = vim.tbl_extend("force", {}, f.raw)
  local old_prompt = f.raw.prompt
  data.title = values.title
  data.prompt = old_prompt and values.prompt == vim.trim(one_line(old_prompt)) and old_prompt or values.prompt
  data.syntax = values.syntax ~= "" and values.syntax or nil
  data.start = text_of(f.bufs.start, f.raw.start)
  data.target = text_of(f.bufs.target, f.raw.target)
  data.cursor = start_cursor(f)
  data.id = f.id or new_id(values.title, f.dirs)
  reason = puzzle.validate(data)
  if reason then
    return nil, reason
  end
  return data
end

-- why the puzzle file must not be overwritten without :w!
local function blocked(f)
  if not f.path or not vim.uv.fs_stat(f.path) then
    return
  end
  if read_file(f.path) ~= f.disk then
    return f.path .. " has changed on disk (:w! overwrites it)"
  end
  if vim.fn.filewritable(f.path) == 0 then
    return f.path .. " is read-only (:w! overwrites it)"
  end
end

local function refuse(f, reason)
  -- :wa writes all three buffers, name the problem once
  if not f.reported then
    f.reported = true
    vim.schedule(function()
      f.reported = false
    end)
    vim.notify("fewerkeys: not saved: " .. reason, vim.log.levels.ERROR)
  end
end

local function save(f, force)
  local data, reason = build(f)
  local path = data and (f.path or vim.fs.joinpath(new_dir(), data.id .. ".json"))
  if data then
    reason = not force and blocked(f) or nil
    if not reason then
      local ok, err = M.write(path, data)
      reason = not ok and tostring(err) or nil
    end
  end
  if reason then
    return refuse(f, reason)
  end
  f.id, f.path, f.raw, f.cursor = data.id, path, data, data.cursor
  f.disk, f.seen = read_file(path), start_cursor(f)
  f.saving = true
  for _, part in ipairs(parts) do
    vim.bo[f.bufs[part]].modified = false
  end
  f.saving = false
  vim.notify(("fewerkeys: saved %s to %s"):format(f.id, path), vim.log.levels.INFO)
end

local function make_buffer(name, lines, syntax)
  local buf = vim.api.nvim_create_buf(false, false)
  vim.api.nvim_buf_set_name(buf, name)
  vim.bo[buf].buftype = "acwrite"
  -- wiping on hide is what makes :q refuse while there are unsaved changes
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  local undolevels = vim.bo[buf].undolevels
  vim.bo[buf].undolevels = -1
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].undolevels = undolevels
  vim.bo[buf].modified = false
  if syntax and syntax ~= "" then
    vim.bo[buf].syntax = syntax
  end
  return buf
end

-- :saveas renames the buffer before writing it, which leaves a buffer under each name
local function restore_name(buf, name)
  if not vim.api.nvim_buf_is_valid(buf) or vim.api.nvim_buf_get_name(buf) == name then
    return
  end
  local function wipe(other_name)
    for _, other in ipairs(vim.api.nvim_list_bufs()) do
      if other ~= buf and vim.api.nvim_buf_get_name(other) == other_name then
        vim.api.nvim_buf_delete(other, { force = true })
      end
    end
  end
  local wrong = vim.api.nvim_buf_get_name(buf)
  wipe(name)
  vim.api.nvim_buf_set_name(buf, name)
  wipe(wrong)
end

-- the three buffers live and die together, and share their unsaved state
local function watch(f)
  local group = vim.api.nvim_create_augroup("fewerkeys_author_" .. f.number, {})
  local closed = false
  -- BufModifiedSet only fires for the current buffer; this also sees changes made from elsewhere
  local function attach(buf)
    vim.api.nvim_buf_attach(buf, false, {
      on_lines = function()
        if closed then
          return true
        end
        for _, each in pairs(f.bufs) do
          if vim.api.nvim_buf_is_valid(each) then
            vim.bo[each].modified = true
          end
        end
      end,
      -- :e unloads the buffer, which detaches
      on_detach = function()
        vim.schedule(function()
          if not closed and vim.api.nvim_buf_is_loaded(buf) then
            attach(buf)
          end
        end)
      end,
    })
  end
  -- which start window was used last, and whether the user is in one now
  vim.api.nvim_create_autocmd({ "BufEnter", "WinEnter" }, {
    group = group,
    buffer = f.bufs.start,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      f.used = vim.tbl_filter(function(other)
        return other ~= win
      end, f.used)
      table.insert(f.used, 1, win)
      f.inside = true
    end,
  })
  vim.api.nvim_create_autocmd({ "BufLeave", "WinLeave" }, {
    group = group,
    buffer = f.bufs.start,
    callback = function()
      f.inside = false
    end,
  })
  -- a moved start cursor is unsaved too; mark it at once, because :x checks before any event of its own
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    buffer = f.bufs.start,
    callback = function()
      if not closed and not vim.deep_equal(start_cursor(f), f.seen) then
        for _, each in pairs(f.bufs) do
          vim.bo[each].modified = true
        end
      end
    end,
  })
  -- :hide, and :wq or :x to another name (refused below, but they still close the window), wipe a
  -- "wipe" buffer however unsaved it is, so keep the buffers for that one command
  local function discards(line)
    local ok, parsed = pcall(vim.api.nvim_parse_cmd, line, {})
    local quits = ok and (parsed.cmd == "wq" or parsed.cmd == "xit" or parsed.cmd == "exit")
    return line:match("%f[%a]hid%a?%f[%A]") or (quits and #parsed.args > 0)
  end
  vim.api.nvim_create_autocmd("CmdlineLeave", {
    group = group,
    callback = function()
      if closed or not discards(vim.fn.getcmdline()) or not vim.bo[f.bufs.form].modified then
        return
      end
      f.cursor = start_cursor(f)
      for _, each in pairs(f.bufs) do
        vim.bo[each].bufhidden = "hide"
      end
      vim.schedule(function()
        for _, each in pairs(f.bufs) do
          if vim.api.nvim_buf_is_valid(each) then
            vim.bo[each].bufhidden = "wipe"
          end
        end
      end)
    end,
  })
  for _, part in ipairs(parts) do
    local buf = f.bufs[part]
    local name = vim.api.nvim_buf_get_name(buf)
    attach(buf)
    -- the File events are writes of a range or appends
    vim.api.nvim_create_autocmd({ "BufWriteCmd", "FileWriteCmd", "FileAppendCmd" }, {
      group = group,
      buffer = buf,
      callback = function(ev)
        if ev.event == "BufWriteCmd" and ev.match == name and vim.api.nvim_buf_get_name(buf) == name then
          return save(f, vim.v.cmdbang == 1)
        end
        refuse(f, "a puzzle form can only be written whole, with :w and no file name")
        vim.schedule(function()
          restore_name(buf, name)
        end)
      end,
    })
    vim.api.nvim_create_autocmd("BufModifiedSet", {
      group = group,
      buffer = buf,
      callback = function()
        if closed or f.saving then
          return
        end
        -- this also marks a buffer again when undo cleans it while another still has changes
        for _, other in pairs(f.bufs) do
          if vim.bo[other].modified then
            for _, each in pairs(f.bufs) do
              vim.bo[each].modified = true
            end
            return
          end
        end
      end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", {
      group = group,
      buffer = buf,
      callback = function()
        if closed then
          return
        end
        closed = true
        -- other buffers cannot be wiped from inside this autocommand
        vim.schedule(function()
          vim.api.nvim_del_augroup_by_id(group)
          for _, other in pairs(f.bufs) do
            if vim.api.nvim_buf_is_valid(other) then
              pcall(vim.api.nvim_buf_delete, other, { force = true })
            end
          end
        end)
      end,
    })
  end
end

local function open(f, values)
  forms = forms + 1
  f.number = forms
  local prefix = ("fewerkeys://%d/"):format(forms)
  local form = {}
  for _, label in ipairs(labels) do
    table.insert(form, label .. ": " .. (values[label:lower()] or ""))
  end
  f.bufs = {
    form = make_buffer(prefix .. "form", form),
    start = make_buffer(prefix .. "start", values.start, values.syntax),
    target = make_buffer(prefix .. "target", values.target, values.syntax),
  }

  vim.cmd("tab sbuffer " .. f.bufs.start)
  local start_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_cursor(start_win, { f.cursor.line + 1, f.cursor.col })
  local target_win = vim.api.nvim_open_win(f.bufs.target, false, { split = "right", win = start_win })
  local form_win = vim.api.nvim_open_win(f.bufs.form, true, { split = "above", win = -1, height = 4 })
  vim.wo[start_win][0].winbar = " start (leave the cursor where play begins)"
  vim.wo[target_win][0].winbar = " target"
  vim.wo[form_win][0].winbar = " puzzle (:w saves)"
  vim.wo[form_win][0].winfixheight = true
  f.used = { start_win }
  f.seen = start_cursor(f)
  watch(f)
end

function M.new(range, dirs)
  local lines, syntax = { "" }, ""
  if range then
    lines = vim.api.nvim_buf_get_lines(0, range[1] - 1, range[2], false)
    for _, name in ipairs({ vim.bo.syntax, vim.bo.filetype }) do
      if name ~= "fewerkeys" and name:match("^[A-Za-z0-9_.-]+$") then
        syntax = name
        break
      end
    end
  end
  open(
    { raw = {}, dirs = dirs, cursor = { line = 0, col = 0 } },
    { syntax = syntax, start = lines, target = lines }
  )
end

function M.edit(p, dirs)
  -- decode again: `p` carries fields that do not belong in the file
  local disk = read_file(p.path)
  local raw = vim.json.decode(table.concat(vim.fn.readfile(p.path), "\n"))
  open({ raw = raw, dirs = dirs, id = p.id, path = p.path, disk = disk, cursor = raw.cursor }, {
    title = raw.title,
    prompt = one_line(raw.prompt),
    syntax = raw.syntax,
    start = p.start_lines,
    target = p.target_lines,
  })
end

return M
