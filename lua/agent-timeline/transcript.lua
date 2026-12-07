-- Turns entries of Claude Code's transcripts (~/.claude/projects/*/*.jsonl) into timeline events.
-- Pure functions: no `kugutsu` calls, so they can be tested alone.
local M = {}

-- The first line of `text`, trimmed and cut to `max` characters (UTF-8 aware).
function M.first_line(text, max)
  if type(text) ~= "string" then
    return nil
  end
  local line = text:match("^%s*([^\r\n]*)") or ""
  line = line:gsub("%s+$", "")
  max = max or 80
  if utf8.len(line) and utf8.len(line) > max then
    line = line:sub(1, utf8.offset(line, max + 1) - 1) .. "…"
  end
  if line == "" then
    return nil
  end
  return line
end

-- `path` relative to `cwd` when it is inside it.
function M.relative(path, cwd)
  if type(path) ~= "string" then
    return nil
  end
  if cwd and path:sub(1, #cwd + 1) == cwd .. "/" then
    return path:sub(#cwd + 2)
  end
  return path
end

local function string_field(input, key)
  local value = input[key]
  if type(value) == "string" then
    return value
  end
end

-- One line that says what a tool call does, e.g. `src/main.rs` for Read.
function M.summary(name, input, cwd)
  if type(input) ~= "table" then
    return nil
  end
  local path = string_field(input, "file_path") or string_field(input, "notebook_path")
  if path then
    return M.first_line(M.relative(path, cwd))
  end
  if name == "Bash" then
    return M.first_line(string_field(input, "command"))
  end
  if name == "Grep" then
    local pattern = string_field(input, "pattern")
    local where = string_field(input, "path")
    if pattern and where then
      return M.first_line(pattern .. " in " .. M.relative(where, cwd))
    end
    return M.first_line(pattern)
  end
  for _, key in ipairs({ "pattern", "url", "query", "description", "prompt", "skill" }) do
    local value = string_field(input, key)
    if value then
      return M.first_line(value)
    end
  end
  -- Anything else: the first string field, in key order so it is stable.
  local keys = {}
  for key, value in pairs(input) do
    if type(key) == "string" and type(value) == "string" then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  if keys[1] then
    return M.first_line(input[keys[1]])
  end
end

local TODO_STATUS = { pending = "pending", in_progress = "in_progress", completed = "done" }

-- Seconds to add to a UTC wall-clock time read by `os.time` (which assumes local time) at `t`.
local function utc_offset(t)
  local localtime = os.date("*t", t)
  local utc = os.date("!*t", t)
  utc.isdst = localtime.isdst
  return os.difftime(os.time(localtime), os.time(utc))
end

-- Epoch seconds of an ISO 8601 UTC timestamp such as `2026-12-07T11:54:13.197Z`.
function M.parse_time(iso)
  if type(iso) ~= "string" then
    return nil
  end
  local year, month, day, hour, min, sec = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not year then
    return nil
  end
  local naive = os.time({
    year = tonumber(year),
    month = tonumber(month),
    day = tonumber(day),
    hour = tonumber(hour),
    min = tonumber(min),
    sec = tonumber(sec),
  })
  return math.floor(naive + utc_offset(naive))
end

-- The last part of `cwd`, e.g. `kugutsu` for `/home/me/src/kugutsu`.
function M.project_name(cwd)
  if type(cwd) ~= "string" then
    return nil
  end
  local name = cwd:gsub("/+$", ""):match("([^/]+)$")
  return name
end

-- `231109` -> `231k`
local function tokens(n)
  if type(n) ~= "number" then
    return "?"
  end
  if n < 1000 then
    return tostring(math.floor(n))
  end
  return string.format("%dk", math.floor(n / 1000 + 0.5))
end

local function tool_event(block, cwd)
  local name = block.name
  local input = type(block.input) == "table" and block.input or {}
  if name == "Skill" then
    return { label = "Skill", detail = M.first_line(string_field(input, "skill")) }
  end
  if name == "Agent" or name == "Task" then
    local kind = string_field(input, "subagent_type")
    local description = string_field(input, "description")
    local detail = description
    if kind and description then
      detail = kind .. ": " .. description
    elseif kind then
      detail = kind
    end
    return { label = "Agent", detail = M.first_line(detail) }
  end
  return { label = name, detail = M.summary(name, input, cwd) }
end

-- Timeline events of one transcript entry: its tool calls (Skill and Agent calls are labelled as
-- such) and compactions. Entries of subagents (sidechains) give none.
function M.events(entry)
  local events = {}
  if type(entry) ~= "table" or entry.isSidechain == true then
    return events
  end
  local time = M.parse_time(entry.timestamp)
  if entry.type == "assistant" and type(entry.message) == "table" then
    local content = entry.message.content
    for _, block in ipairs(type(content) == "table" and content or {}) do
      if type(block) == "table" and block.type == "tool_use" and type(block.name) == "string" then
        local event = tool_event(block, entry.cwd)
        event.time = time
        events[#events + 1] = event
      end
    end
  elseif entry.type == "system" and entry.subtype == "compact_boundary" then
    local meta = type(entry.compactMetadata) == "table" and entry.compactMetadata or {}
    local detail = string.format("%s→%s", tokens(meta.preTokens), tokens(meta.postTokens))
    if type(meta.trigger) == "string" then
      detail = meta.trigger .. " " .. detail
    end
    events[#events + 1] = { time = time, label = "Compact", detail = detail }
  end
  return events
end

return M
