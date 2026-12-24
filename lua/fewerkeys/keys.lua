local M = {}

local ignored = { "Mouse", "Release>", "Drag>", "ScrollWheel", "FocusGained>", "FocusLost>", "Ignore>" }

local function is_ignored(token)
  for _, name in ipairs(ignored) do
    if token:sub(1, 1) == "<" and token:find(name) then
      return true
    end
  end
  return false
end

-- split a raw `typed` string from vim.on_key() into one entry per key
function M.split(typed)
  local text, out, i = vim.fn.keytrans(typed), {}, 1
  while i <= #text do
    -- keytrans renders a literal "<" as <lt>, so "<" always opens a token; "<M->>" ends in two ">"
    local token = text:match("^<[^<>]-%->>", i) or text:match("^<[^<>]+>", i)
    token = token or text:match("^[^\128-\191][\128-\191]*", i) or text:sub(i, i)
    i = i + #token
    if not is_ignored(token) then
      table.insert(out, token)
    end
  end
  return out
end

-- append the keys in `typed` to session.keys; `now` is in milliseconds
function M.record(session, typed, now)
  for _, key in ipairs(M.split(typed)) do
    session.started = session.started or now
    table.insert(session.keys, { key = key, ms_since_first_key = math.floor(now - session.started) })
  end
end

return M
