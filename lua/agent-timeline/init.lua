-- Show what the running Claude Code sessions have been doing in Kugutsu's right sidebar: one card
-- per session with its latest tool calls, Skill and Agent calls and compactions, read from the
-- transcripts under ~/.claude/projects.
local transcript = require("agent-timeline.transcript")

local M = {}

local ID = "agent-timeline"
local TITLE = "TIMELINE"
-- Bytes read from the end of a transcript seen for the first time
local TAIL_BYTES = 256 * 1024
-- Characters kept of the detail of an event; Kugutsu cuts it off to the width of the sidebar
local DETAIL_WIDTH = 200

local function default_projects_dir()
  local config = os.getenv("CLAUDE_CONFIG_DIR")
  if config and config ~= "" then
    return config .. "/projects"
  end
  return (os.getenv("HOME") or "~") .. "/.claude/projects"
end

local defaults = {
  -- Directory holding the transcripts of Claude Code (<project>/<session>.jsonl)
  projects_dir = false, -- resolved by default_projects_dir() at setup
  -- Refresh interval in milliseconds
  interval = 2000,
  -- A session counts as running while its transcript changed within this many minutes
  active_minutes = 10,
  -- Most sessions shown
  max_sessions = 5,
  -- Most events shown per session
  max_events = 8,
}

-- State of the current setup. `generation` changes on every setup, so results of commands
-- started by an earlier setup are ignored.
local state = {
  generation = 0,
  running = false,
  timers = {},
  -- path -> { offset, rest, skip_partial, cwd, events (newest first), last }
  sessions = {},
  -- Cards of the last successful refresh, kept when a later refresh fails
  cards = nil,
}

local function positive_integer(opts, key)
  local value = opts[key]
  if value ~= nil and (math.type(value) ~= "integer" or value <= 0) then
    error(string.format("agent-timeline: %s must be a positive integer", key), 4)
  end
end

local function validate(opts)
  if opts == nil then
    return {}
  end
  if type(opts) ~= "table" then
    error("agent-timeline: opts must be a table", 3)
  end
  for key in pairs(opts) do
    if defaults[key] == nil then
      error(string.format("agent-timeline: unknown option '%s'", tostring(key)), 3)
    end
  end
  if
    opts.projects_dir ~= nil and (type(opts.projects_dir) ~= "string" or opts.projects_dir == "")
  then
    error("agent-timeline: projects_dir must be a non-empty string", 3)
  end
  for _, key in ipairs({ "interval", "active_minutes", "max_sessions", "max_events" }) do
    positive_integer(opts, key)
  end
  return opts
end

local function expand(path)
  if path:sub(1, 1) == "~" then
    return (os.getenv("HOME") or "~") .. path:sub(2)
  end
  return path
end

-- Rendering ---------------------------------------------------------------

-- Icon and color (names of Kugutsu's `event` item) by event label. Other tools use OTHER_STYLE.
local STYLES = {
  Agent = { icon = "agent", color = "magenta" },
  Skill = { icon = "skill", color = "cyan" },
  Compact = { icon = "compact", color = "yellow" },
  Bash = { icon = "dot", color = "blue" },
  Edit = { icon = "dot", color = "green" },
  MultiEdit = { icon = "dot", color = "green" },
  Write = { icon = "dot", color = "green" },
  NotebookEdit = { icon = "dot", color = "green" },
  -- Tools that only look: dimmed, so the changes stand out
  Read = { icon = "dot" },
  Grep = { icon = "dot" },
  Glob = { icon = "dot" },
  WebFetch = { icon = "dot" },
  WebSearch = { icon = "dot" },
}
local OTHER_STYLE = { icon = "circle" }

--- The icon and color of an event, e.g. { icon = "agent", color = "magenta" }.
function M.style(label)
  return STYLES[label] or OTHER_STYLE
end

local function clock(time)
  return time and os.date("%H:%M", time) or nil
end

--- How long ago `time` was: "now", "5m ago", "2h ago", "3d ago".
function M.ago(time, now)
  local seconds = math.max(0, now - time)
  if seconds < 60 then
    return "now"
  elseif seconds < 3600 then
    return string.format("%dm ago", seconds // 60)
  elseif seconds < 86400 then
    return string.format("%dh ago", seconds // 3600)
  end
  return string.format("%dd ago", seconds // 86400)
end

local function event_item(event)
  local style = M.style(event.label)
  return {
    type = "event",
    icon = style.icon,
    color = style.color,
    label = event.label,
    text = transcript.first_line(event.detail, DETAIL_WIDTH),
    time = clock(event.time),
  }
end

-- The name shown for a session: the project of its cwd, or the directory of its transcript.
local function session_name(path, session)
  return transcript.project_name(session.cwd) or path:match("([^/]+)/[^/]+$") or path
end

--- Cards shown for `sessions` (path -> session) at `now`, the most recently active first.
function M.render(sessions, opts, now)
  local paths = {}
  for path in pairs(sessions) do
    paths[#paths + 1] = path
  end
  table.sort(paths, function(a, b)
    local la, lb = sessions[a].last or 0, sessions[b].last or 0
    if la ~= lb then
      return la > lb
    end
    return a < b
  end)

  local cards = {}
  for i = 1, math.min(#paths, opts.max_sessions) do
    local path = paths[i]
    local session = sessions[path]
    local heading = { type = "heading", text = session_name(path, session) }
    if session.last then
      heading.value = M.ago(session.last, now)
    end
    local items = { heading }
    for j = 1, math.min(#session.events, opts.max_events) do
      items[#items + 1] = event_item(session.events[j])
    end
    if #items == 1 then
      items[2] = { type = "text", text = "…" }
    end
    cards[#cards + 1] = { type = "card", items = items }
  end
  if #cards == 0 then
    cards[1] = { type = "card", items = { { type = "text", text = "No active sessions" } } }
  end
  return cards
end

local function show(items)
  local ok, err = pcall(kugutsu.sidebar.set, ID, { title = TITLE, items = items })
  if not ok then
    if tostring(err):find("unknown type 'event'", 1, true) then
      error("agent-timeline: the event item is missing; update Kugutsu to a newer version", 0)
    end
    error(err, 0)
  end
end

--- Short reason why a command failed, for one line in the sidebar.
local function failure(result)
  local reason = result.stderr:match("[^\n]*%S[^\n]*")
  if reason then
    reason = reason:gsub("^%s+", ""):gsub("%s+$", "")
  elseif result.code then
    reason = "exit code " .. result.code
  else
    reason = "killed by a signal"
  end
  return reason
end

--- Show an error in the first card. The sessions keep their last cards.
local function show_error(reason)
  local items = { { type = "card", items = { { type = "text", text = "Error: " .. reason } } } }
  for _, card in ipairs(state.cards or {}) do
    items[#items + 1] = card
  end
  show(items)
end

-- Reading transcripts -----------------------------------------------------

-- Complete lines appended to `path` since the last read. A line without its newline yet is kept
-- for the next read.
local function read_lines(path, session)
  local file = io.open(path, "rb")
  if not file then
    return {}
  end
  local size = file:seek("end")
  if session.offset == nil then
    session.offset = math.max(0, size - TAIL_BYTES)
    session.rest = ""
    -- Reading from the middle of the file starts in the middle of a line
    session.skip_partial = session.offset > 0
  elseif size < session.offset then
    -- The file was replaced or truncated: read it again
    session.offset = 0
    session.rest = ""
    session.skip_partial = false
    session.events = {}
    session.last = nil
  end
  if size == session.offset then
    file:close()
    return {}
  end
  file:seek("set", session.offset)
  local data = file:read(size - session.offset) or ""
  file:close()
  session.offset = session.offset + #data
  data = session.rest .. data

  local lines, rest_start = {}, 1
  for line, next_start in data:gmatch("([^\n]*)\n()") do
    lines[#lines + 1] = line
    rest_start = next_start
  end
  session.rest = data:sub(rest_start)
  if session.skip_partial and #lines > 0 then
    table.remove(lines, 1)
    session.skip_partial = false
  end
  return lines
end

local function add_event(session, event, max)
  table.insert(session.events, 1, event)
  if #session.events > max then
    table.remove(session.events)
  end
  if event.time and (session.last == nil or event.time > session.last) then
    session.last = event.time
  end
end

local function read_session(path, session)
  for _, line in ipairs(read_lines(path, session)) do
    -- Only decode lines that can hold an event (or the cwd, until it is known)
    local interesting = line:find('"tool_use"', 1, true) or line:find("compact_boundary", 1, true)
    if interesting or (session.cwd == nil and line:find('"cwd"', 1, true)) then
      local ok, entry = pcall(kugutsu.json.decode, line)
      if ok and type(entry) == "table" then
        if session.cwd == nil and type(entry.cwd) == "string" then
          session.cwd = entry.cwd
        end
        if interesting then
          for _, event in ipairs(transcript.events(entry)) do
            add_event(session, event, state.opts.max_events)
          end
        end
      end
    end
  end
end

--- Update the sessions from the output of `find` (one transcript path per line).
local function update(stdout)
  local active = {}
  for path in stdout:gmatch("[^\n]+") do
    active[path] = true
    local session = state.sessions[path]
    if session == nil then
      session = { events = {} }
      state.sessions[path] = session
    end
    read_session(path, session)
  end
  for path in pairs(state.sessions) do
    if not active[path] then
      state.sessions[path] = nil
    end
  end
end

-- Lifecycle ---------------------------------------------------------------

--- Arguments of the command that lists the running sessions' transcripts.
function M.find_cmd(opts)
  return {
    "find",
    opts.projects_dir,
    "-mindepth",
    "2",
    "-maxdepth",
    "2",
    "-name",
    "*.jsonl",
    "-mmin",
    "-" .. opts.active_minutes,
  }
end

--- Look for running sessions, read what they did since the last refresh and update the sidebar.
--- Skipped while the previous run is in progress.
function M.refresh()
  if state.running then
    return
  end
  local generation = state.generation
  state.running = true
  kugutsu.system(M.find_cmd(state.opts), function(result)
    if generation ~= state.generation then
      return
    end
    state.running = false
    -- find exits with 1 when some directory could not be read but still lists the others
    if result.code ~= 0 and result.stdout == "" then
      show_error(failure(result))
      return
    end
    local ok, err = pcall(update, result.stdout)
    if not ok then
      show_error(tostring(err))
      return
    end
    state.cards = M.render(state.sessions, state.opts, os.time())
    show(state.cards)
  end)
end

--- Hide or show the section. Map it to a key in your init.lua.
function M.toggle()
  kugutsu.sidebar.toggle(ID)
end

local function stop()
  for _, timer in ipairs(state.timers) do
    timer:stop()
  end
  state.timers = {}
end

--- Start refreshing. Calling it again replaces the previous options.
function M.setup(opts)
  for _, api in ipairs({ "sidebar", "timer", "system", "json" }) do
    if kugutsu[api] == nil then
      error(
        string.format(
          "agent-timeline: kugutsu.%s is missing; update Kugutsu to a newer version",
          api
        ),
        2
      )
    end
  end
  opts = validate(opts)
  stop()
  state.generation = state.generation + 1
  state.running = false
  state.sessions = {}
  state.cards = nil
  state.opts = {}
  for key, value in pairs(defaults) do
    if opts[key] ~= nil then
      state.opts[key] = opts[key]
    else
      state.opts[key] = value
    end
  end
  state.opts.projects_dir = expand(state.opts.projects_dir or default_projects_dir())

  show({ { type = "card", items = { { type = "text", text = "…" } } } })

  -- `plugin/agent-timeline.lua` calls setup() and the spec may call setup(opts) right after,
  -- so the first run waits a moment to start only with the final options.
  state.timers = {
    kugutsu.timer.after(1, M.refresh),
    kugutsu.timer.every(state.opts.interval, M.refresh),
  }
end

return M
