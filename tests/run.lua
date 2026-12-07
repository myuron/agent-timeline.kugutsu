-- Tests for lua/agent-timeline with a fake `kugutsu` global. Run from the repository root:
--   lua tests/run.lua
package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

-- Fake Kugutsu API ---------------------------------------------------------

-- Checks sidebar items like Kugutsu does (README "Items"), so a shape Kugutsu rejects
-- fails here too.
local ITEM_KEYS = {
  card = { type = true, items = true },
  stat = { type = true, label = true, value = true, note = true },
  heading = { type = true, text = true, value = true },
  bars = { type = true, bars = true, highlight = true },
  text = { type = true, text = true },
  event = { type = true, label = true, text = true, time = true, icon = true, color = true },
}

-- Names accepted by the `event` item
local ICONS = {}
for _, name in ipairs({
  "dot",
  "circle",
  "check",
  "alert",
  "agent",
  "skill",
  "compact",
  "terminal",
  "chat",
}) do
  ICONS[name] = true
end
local COLORS = {}
for _, name in ipairs({
  "red",
  "green",
  "yellow",
  "blue",
  "magenta",
  "cyan",
  "accent",
  "error",
  "chart_highlight",
}) do
  COLORS[name] = true
end

local function check_string(value, path, optional)
  if value == nil and optional then
    return
  end
  assert(type(value) == "string", path .. " must be a string")
end

local function check_items(items, path, in_card)
  assert(type(items) == "table" and #items > 0, path .. " must be a non-empty list")
  for i, item in ipairs(items) do
    local p = string.format("%s[%d]", path, i)
    local keys = ITEM_KEYS[item.type]
    assert(keys, p .. ".type is unknown: " .. tostring(item.type))
    for key in pairs(item) do
      assert(keys[key], p .. ": unknown key " .. tostring(key))
    end
    if item.type == "card" then
      assert(not in_card, p .. ": a card cannot be inside a card")
      check_items(item.items, p .. ".items", true)
    elseif item.type == "stat" then
      check_string(item.label, p .. ".label")
      check_string(item.value, p .. ".value")
      check_string(item.note, p .. ".note", true)
    elseif item.type == "heading" then
      check_string(item.text, p .. ".text")
      check_string(item.value, p .. ".value", true)
    elseif item.type == "event" then
      check_string(item.label, p .. ".label")
      assert(item.label ~= "", p .. ".label must not be empty")
      check_string(item.text, p .. ".text", true)
      check_string(item.time, p .. ".time", true)
      assert(item.icon == nil or ICONS[item.icon], p .. ".icon is unknown: " .. tostring(item.icon))
      assert(
        item.color == nil or COLORS[item.color],
        p .. ".color is unknown: " .. tostring(item.color)
      )
    elseif item.type == "text" then
      check_string(item.text, p .. ".text")
    elseif item.type == "bars" then
      assert(type(item.bars) == "table" and #item.bars > 0, p .. ".bars must be a non-empty list")
      for j, bar in ipairs(item.bars) do
        local b = string.format("%s.bars[%d]", p, j)
        check_string(bar.label, b .. ".label")
        check_string(bar.text, b .. ".text", true)
        assert(
          type(bar.value) == "number" and bar.value >= 0 and bar.value < math.huge,
          b .. ".value must be a finite non-negative number"
        )
      end
      if item.highlight ~= nil then
        assert(
          math.type(item.highlight) == "integer"
            and item.highlight >= 1
            and item.highlight <= #item.bars,
          p .. ".highlight is out of range"
        )
      end
    end
  end
end

local fake

local function reset()
  fake = {
    sections = {},
    hidden = {},
    timers = {},
    commands = {},
    -- line -> decoded value, since the fake has no JSON parser
    json = {},
  }
  kugutsu = {
    sidebar = {
      set = function(id, section)
        assert(type(section.title) == "string", "title must be a string")
        assert(section.lines == nil, "this plugin uses items")
        check_items(section.items, "items", false)
        fake.sections[id] = section
      end,
      toggle = function(id)
        assert(fake.sections[id], "unknown section " .. id)
        fake.hidden[id] = not fake.hidden[id]
      end,
    },
    timer = {},
    system = function(cmd, callback)
      fake.commands[#fake.commands + 1] = { cmd = cmd, callback = callback }
    end,
    json = {
      decode = function(text)
        local value = fake.json[text]
        if value == nil then
          error("invalid JSON")
        end
        return value
      end,
    },
  }
  local function timer(kind)
    return function(ms, fn)
      local t = { kind = kind, ms = ms, fn = fn, stopped = false }
      function t:stop()
        self.stopped = true
      end
      fake.timers[#fake.timers + 1] = t
      return t
    end
  end
  kugutsu.timer.after = timer("after")
  kugutsu.timer.every = timer("every")
  package.loaded["agent-timeline"] = nil
  package.loaded["agent-timeline.transcript"] = nil
  return require("agent-timeline")
end

local function fire(kind)
  for _, t in ipairs(fake.timers) do
    if t.kind == kind and not t.stopped then
      t.fn()
    end
  end
end

-- Test runner --------------------------------------------------------------

local failures, count = 0, 0
local function test(name, fn)
  count = count + 1
  local ok, err = pcall(fn)
  if ok then
    print("ok   " .. name)
  else
    failures = failures + 1
    print("FAIL " .. name .. "\n     " .. tostring(err))
  end
end

local function eq(actual, expected)
  if actual ~= expected then
    error(string.format("expected %q, got %q", tostring(expected), tostring(actual)), 2)
  end
end

local function raises(fn, pattern)
  local ok, err = pcall(fn)
  if ok then
    error("expected an error", 2)
  end
  if not tostring(err):find(pattern, 1, true) then
    error(string.format("expected error containing %q, got %q", pattern, tostring(err)), 2)
  end
end

-- Fixtures and helpers -----------------------------------------------------

local CWD = "/home/me/src/kugutsu"
local TS = "2026-12-07T11:54:13.197Z"

local function tool_entry(name, input, extra)
  local entry = {
    type = "assistant",
    timestamp = TS,
    cwd = CWD,
    message = {
      content = {
        { type = "text", text = "hi" },
        { type = "tool_use", name = name, input = input },
      },
    },
  }
  for key, value in pairs(extra or {}) do
    entry[key] = value
  end
  return entry
end

local function compact_entry()
  return {
    type = "system",
    subtype = "compact_boundary",
    timestamp = TS,
    compactMetadata = { trigger = "auto", preTokens = 231109, postTokens = 12346 },
  }
end

-- A transcript line for `entry`: unique text with the markers the plugin looks for, registered
-- in the fake JSON decoder.
local serial = 0
local function line(entry)
  serial = serial + 1
  local markers = {}
  if entry.type == "assistant" then
    markers[#markers + 1] = '"tool_use"'
  end
  if entry.subtype == "compact_boundary" then
    markers[#markers + 1] = "compact_boundary"
  end
  if entry.cwd then
    markers[#markers + 1] = '"cwd"'
  end
  local text = string.format("{%d %s}", serial, table.concat(markers, " "))
  fake.json[text] = entry
  return text
end

local files = {}
local function transcript_file()
  local path = os.tmpname()
  files[#files + 1] = path
  return path
end

local function append(path, text)
  local file = assert(io.open(path, "ab"))
  file:write(text)
  file:close()
end

local function lines(...)
  local out = {}
  for _, entry in ipairs({ ... }) do
    out[#out + 1] = line(entry) .. "\n"
  end
  return table.concat(out)
end

local function shown()
  return fake.sections["agent-timeline"].items
end

--- One line per item of the card, joined by newlines: the text, or for an event
--- "icon/color label | text | time".
local function texts(card)
  local out = {}
  for _, item in ipairs(card.items) do
    if item.type == "event" then
      out[#out + 1] = string.format(
        "%s/%s %s | %s | %s",
        item.icon,
        tostring(item.color),
        item.label,
        tostring(item.text),
        tostring(item.time)
      )
    else
      out[#out + 1] = item.text
    end
  end
  return table.concat(out, "\n")
end

local function found(command, ...)
  command.callback({ code = 0, stdout = table.concat({ ... }, "\n") .. "\n", stderr = "" })
end

local function at(iso)
  return require("agent-timeline.transcript").parse_time(iso)
end

local function clock(iso)
  return os.date("%H:%M", at(iso))
end

-- Tests: transcript --------------------------------------------------------

test("parse_time reads UTC timestamps", function()
  reset()
  eq(at("1970-01-01T00:00:00Z"), 0)
  eq(at("2026-12-07T11:54:13.197Z"), 1796644453)
  eq(at("2026-07-01T00:00:00Z"), 1782864000)
  eq(at("garbage"), nil)
  eq(at(nil), nil)
end)

test("events: tool calls with a summary", function()
  reset()
  local t = require("agent-timeline.transcript")
  local read = t.events(tool_entry("Read", { file_path = CWD .. "/src/main.rs" }))
  eq(#read, 1)
  eq(read[1].label, "Read")
  eq(read[1].detail, "src/main.rs")
  eq(read[1].time, at(TS))
  eq(t.events(tool_entry("Bash", { command = "cargo test\nmore" }))[1].detail, "cargo test")
end)

test("events: Skill and Agent calls", function()
  reset()
  local t = require("agent-timeline.transcript")
  local skill = t.events(tool_entry("Skill", { skill = "code-review", args = "high" }))[1]
  eq(skill.label, "Skill")
  eq(skill.detail, "code-review")
  local agent =
    t.events(tool_entry("Agent", { subagent_type = "Explore", description = "Find hooks" }))[1]
  eq(agent.label, "Agent")
  eq(agent.detail, "Explore: Find hooks")
  eq(t.events(tool_entry("Task", { description = "Find hooks" }))[1].detail, "Find hooks")
end)

test("events: compactions", function()
  reset()
  local event = require("agent-timeline.transcript").events(compact_entry())[1]
  eq(event.label, "Compact")
  eq(event.detail, "auto 231k→12k")
end)

test("events: none for subagents and other entries", function()
  reset()
  local t = require("agent-timeline.transcript")
  eq(#t.events(tool_entry("Read", {}, { isSidechain = true })), 0)
  eq(#t.events({ type = "user", message = { content = "hi" } }), 0)
  eq(#t.events({ type = "system", subtype = "turn_duration" }), 0)
  eq(#t.events("x"), 0)
end)

test("project_name is the last part of the cwd", function()
  reset()
  local t = require("agent-timeline.transcript")
  eq(t.project_name("/home/me/src/kugutsu"), "kugutsu")
  eq(t.project_name("/home/me/src/kugutsu/"), "kugutsu")
  eq(t.project_name(nil), nil)
end)

test("ago is relative to now", function()
  local timeline = reset()
  eq(timeline.ago(1000, 1059), "now")
  eq(timeline.ago(1000, 1060), "1m ago")
  eq(timeline.ago(1000, 1000 + 3599), "59m ago")
  eq(timeline.ago(1000, 1000 + 7200), "2h ago")
  eq(timeline.ago(1000, 1000 + 3 * 86400), "3d ago")
  -- a clock that went backwards
  eq(timeline.ago(1000, 900), "now")
end)

test("style picks an icon and a color by kind of event", function()
  local timeline = reset()
  local function style(label)
    local s = timeline.style(label)
    return s.icon .. "/" .. tostring(s.color)
  end
  eq(style("Agent"), "agent/magenta")
  eq(style("Skill"), "skill/cyan")
  eq(style("Compact"), "compact/yellow")
  eq(style("Bash"), "dot/blue")
  eq(style("Edit"), "dot/green")
  eq(style("Write"), "dot/green")
  eq(style("Read"), "dot/nil")
  eq(style("mcp__github__create_issue"), "circle/nil")
end)

test("an old Kugutsu without the event item is reported", function()
  local timeline = reset()
  local path = transcript_file()
  append(path, lines(tool_entry("Read", {})))
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  kugutsu.sidebar.set = function(_, section)
    for _, card in ipairs(section.items) do
      for i, item in ipairs(card.items or {}) do
        if item.type == "event" then
          error(string.format("items[1].items[%d].type: unknown type 'event'", i))
        end
      end
    end
  end
  raises(function()
    found(fake.commands[1], path)
  end, "agent-timeline: the event item is missing; update Kugutsu")
end)

-- Tests: lifecycle ---------------------------------------------------------

test("setup shows a placeholder and finds transcripts changed recently", function()
  local timeline = reset()
  timeline.setup({ projects_dir = "/p", active_minutes = 7 })
  eq(texts(shown()[1]), "…")
  eq(#fake.commands, 0)
  fire("after")
  eq(
    table.concat(fake.commands[1].cmd, " "),
    "find /p -mindepth 2 -maxdepth 2 -name *.jsonl -mmin -7"
  )
end)

test("projects_dir defaults to ~/.claude/projects and expands ~", function()
  local timeline = reset()
  timeline.setup()
  fire("after")
  local dir = fake.commands[1].cmd[2]
  local config = os.getenv("CLAUDE_CONFIG_DIR")
  if config and config ~= "" then
    eq(dir, config .. "/projects")
  else
    eq(dir, os.getenv("HOME") .. "/.claude/projects")
  end
  timeline.setup({ projects_dir = "~/x" })
  fire("after")
  eq(fake.commands[2].cmd[2], os.getenv("HOME") .. "/x")
end)

test("a refresh shows one card per session with its latest events first", function()
  local timeline = reset()
  local path = transcript_file()
  append(
    path,
    lines(
      { type = "user", cwd = CWD, timestamp = TS },
      tool_entry("Read", { file_path = CWD .. "/a.rs" }),
      tool_entry("Bash", { command = "cargo test" }),
      compact_entry()
    )
  )
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], path)
  local card = shown()[1]
  eq(card.items[1].type, "heading")
  eq(card.items[1].text, "kugutsu")
  eq(card.items[1].value, timeline.ago(at(TS), os.time()))
  local c = clock(TS)
  eq(
    texts(card),
    table.concat({
      "kugutsu",
      "compact/yellow Compact | auto 231k→12k | " .. c,
      "dot/blue Bash | cargo test | " .. c,
      "dot/nil Read | a.rs | " .. c,
    }, "\n")
  )
end)

test("later refreshes read only the appended lines, keeping a partial line", function()
  local timeline = reset()
  local path = transcript_file()
  append(path, lines(tool_entry("Read", { file_path = CWD .. "/a.rs" })))
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], path)

  local text = line(tool_entry("Edit", { file_path = CWD .. "/b.rs" }))
  append(path, text:sub(1, 3))
  fire("every")
  found(fake.commands[2], path)
  eq(#shown()[1].items, 2)

  append(path, text:sub(4) .. "\n")
  fire("every")
  found(fake.commands[3], path)
  eq(#shown()[1].items, 3)
  eq(shown()[1].items[2].label, "Edit")
  eq(shown()[1].items[2].text, "b.rs")
  eq(shown()[1].items[3].label, "Read")
  eq(shown()[1].items[3].text, "a.rs")
end)

test("events are capped at max_events", function()
  local timeline = reset()
  local path = transcript_file()
  local entries = {}
  for i = 1, 5 do
    entries[i] = tool_entry("Bash", { command = "echo " .. i })
  end
  append(path, lines(table.unpack(entries)))
  timeline.setup({ projects_dir = "/p", max_events = 3 })
  fire("after")
  found(fake.commands[1], path)
  eq(#shown()[1].items, 4)
  eq(shown()[1].items[2].text, "echo 5")
  eq(shown()[1].items[4].text, "echo 3")
end)

test("sessions are sorted by their latest event and capped at max_sessions", function()
  local timeline = reset()
  local old, new, empty = transcript_file(), transcript_file(), transcript_file()
  append(old, lines(tool_entry("Read", {}, { cwd = "/x/old", timestamp = "2026-12-07T10:00:00Z" })))
  append(new, lines(tool_entry("Read", {}, { cwd = "/x/new", timestamp = "2026-12-07T11:00:00Z" })))
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], old, new, empty)
  eq(#shown(), 3)
  eq(shown()[1].items[1].text, "new")
  eq(shown()[2].items[1].text, "old")
  -- a session without events yet is named after its transcript's directory
  eq(shown()[3].items[1].value, nil)
  eq(shown()[3].items[2].text, "…")

  timeline.setup({ projects_dir = "/p", max_sessions = 1 })
  fire("after")
  found(fake.commands[2], old, new)
  eq(#shown(), 1)
  eq(shown()[1].items[1].text, "new")
end)

test("only the end of a large transcript is read the first time", function()
  local timeline = reset()
  local path = transcript_file()
  append(path, lines(tool_entry("Read", { file_path = "/first" })))
  append(path, string.rep("x", 300 * 1024) .. "\n")
  append(path, lines(tool_entry("Read", { file_path = "/last" })))
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], path)
  eq(#shown()[1].items, 2)
  eq(shown()[1].items[2].text, "/last")
end)

test("sessions that stopped are removed; none shows a message", function()
  local timeline = reset()
  local path = transcript_file()
  append(path, lines(tool_entry("Read", {})))
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], path)
  eq(shown()[1].items[1].text, "kugutsu")
  fire("every")
  fake.commands[2].callback({ code = 0, stdout = "", stderr = "" })
  eq(#shown(), 1)
  eq(texts(shown()[1]), "No active sessions")
end)

test("a truncated transcript is read again from the start", function()
  local timeline = reset()
  local path = transcript_file()
  append(
    path,
    lines(tool_entry("Read", { file_path = "/a" }), tool_entry("Read", { file_path = "/b" }))
  )
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], path)
  local file = assert(io.open(path, "wb"))
  file:write(lines(tool_entry("Read", { file_path = "/c" })))
  file:close()
  fire("every")
  found(fake.commands[2], path)
  eq(#shown()[1].items, 2)
  eq(shown()[1].items[2].text, "/c")
end)

test("errors replace the first card and keep the last sessions", function()
  local timeline = reset()
  local path = transcript_file()
  append(path, lines(tool_entry("Read", {})))
  timeline.setup({ projects_dir = "/p" })
  fire("after")
  found(fake.commands[1], path)
  fire("every")
  fake.commands[2].callback({
    code = 1,
    stdout = "",
    stderr = "find: '/p': No such file or directory\n",
  })
  eq(texts(shown()[1]), "Error: find: '/p': No such file or directory")
  eq(shown()[2].items[1].text, "kugutsu")

  -- find lists what it could read even when it exits with 1
  fire("every")
  fake.commands[3].callback({ code = 1, stdout = path .. "\n", stderr = "Permission denied" })
  eq(shown()[1].items[1].text, "kugutsu")
end)

test("skips a refresh while the previous run is in progress", function()
  local timeline = reset()
  timeline.setup({ interval = 5000 })
  eq(fake.timers[2].ms, 5000)
  fire("after")
  fire("every")
  eq(#fake.commands, 1)
  fake.commands[1].callback({ code = 0, stdout = "", stderr = "" })
  fire("every")
  eq(#fake.commands, 2)
end)

test("setup again stops the previous timers and ignores its running command", function()
  local timeline = reset()
  timeline.setup()
  fire("after")
  local old = fake.commands[1]
  timeline.setup({ interval = 1000 })
  eq(fake.timers[1].stopped, true)
  eq(fake.timers[2].stopped, true)
  fire("after")
  eq(#fake.commands, 2)
  old.callback({ code = 0, stdout = "", stderr = "" })
  eq(texts(shown()[1]), "…")
end)

test("toggle hides and shows the section", function()
  local timeline = reset()
  timeline.setup()
  timeline.toggle()
  eq(fake.hidden["agent-timeline"], true)
  timeline.toggle()
  eq(fake.hidden["agent-timeline"], false)
end)

test("invalid options are errors", function()
  local timeline = reset()
  raises(function()
    timeline.setup("x")
  end, "opts must be a table")
  raises(function()
    timeline.setup({ keymap = "<prefix>t" })
  end, "unknown option 'keymap'")
  raises(function()
    timeline.setup({ projects_dir = "" })
  end, "projects_dir must be a non-empty string")
  for _, key in ipairs({ "interval", "active_minutes", "max_sessions", "max_events" }) do
    raises(function()
      timeline.setup({ [key] = 0 })
    end, key .. " must be a positive integer")
    raises(function()
      timeline.setup({ [key] = 1.5 })
    end, key .. " must be a positive integer")
  end
end)

test("an old Kugutsu without the required API is reported", function()
  local timeline = reset()
  kugutsu.sidebar = nil
  raises(function()
    timeline.setup()
  end, "kugutsu.sidebar is missing; update Kugutsu")
end)

for _, path in ipairs(files) do
  os.remove(path)
end

print(string.format("\n%d tests, %d failures", count, failures))
os.exit(failures == 0 and 0 or 1)
