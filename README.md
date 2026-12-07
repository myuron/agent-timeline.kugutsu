# agent-timeline.kugutsu

Show what the running [Claude Code](https://claude.com/claude-code) sessions have been doing in the right sidebar of [Kugutsu](https://github.com/myuron/kugutsu): one card per session, with its latest tool calls, Skill calls, subagent calls and compactions, newest first.

```
TIMELINE
╭──────────────────────────────────────────╮
│ kugutsu                           2m ago │
│ ● Bash     cargo test              21:01 │
│ ● Edit     src/sidebar.rs          21:00 │
│ ◆ Agent    Explore: Find the hoo…  20:58 │
│ ★ Skill    code-review             20:57 │
│ ↻ Compact  auto 231k→12k           20:55 │
╰──────────────────────────────────────────╯
╭──────────────────────────────────────────╮
│ dotfiles                         21m ago │
│ ● Read     home.nix                20:42 │
╰──────────────────────────────────────────╯
```

The plugin reads the transcripts Claude Code writes to `~/.claude/projects/<project>/<session>.jsonl`, so Claude Code needs no hooks or other setup. Every 2 seconds it lists the transcripts changed within the last 10 minutes (these are the running sessions) and reads only what was appended since the last refresh. A transcript seen for the first time is read from its last 256 KiB.

- Cards are sorted by their latest event, and named after the last part of the session's working directory. The heading shows how long ago the latest event was.
- `Agent` rows are calls of subagents (`Agent` / `Task`) with their type and description. What subagents do themselves is not shown.
- `Compact` rows show how the conversation was compacted (`auto` or `manual`) and the tokens before and after.
- Each row is a Kugutsu `event` item, with an icon colored by the kind of event, so they follow the theme:

  | Rows | Icon | Color |
  | --- | --- | --- |
  | `Agent` | `agent` | `magenta` |
  | `Skill` | `skill` | `cyan` |
  | `Compact` | `compact` | `yellow` |
  | `Bash` | `dot` | `blue` |
  | `Edit`, `MultiEdit`, `Write`, `NotebookEdit` | `dot` | `green` |
  | `Read`, `Grep`, `Glob`, `WebFetch`, `WebSearch` | `dot` | dimmed |
  | Other tools (e.g. MCP tools) | `circle` | dimmed |

- A session disappears when its transcript has not changed for `active_minutes`. Without sessions, the card shows `No active sessions`.

## Requirements

- Kugutsu with `kugutsu.sidebar` items, `kugutsu.timer`, `kugutsu.system` and `kugutsu.json`. An older Kugutsu without these APIs shows `agent-timeline: kugutsu.sidebar is missing; update Kugutsu to a newer version` in the status line
- Kugutsu with the `event` item of sidebar sections ([myuron/kugutsu#148](https://github.com/myuron/kugutsu/issues/148)). An older Kugutsu shows `agent-timeline: the event item is missing; update Kugutsu to a newer version` in the status line
- `find` on `PATH` (GNU or BSD)

## Usage

Add the plugin to `~/.config/kugutsu/init.lua`:

```lua
kugutsu.plugins.setup({ "myuron/agent-timeline.kugutsu" })
```

Then resolve and clone it:

```sh
kugutsu lock
kugutsu install
```

Reload the configuration with `Ctrl-b` `r` (or restart Kugutsu).

### Toggling the section

The plugin does not map any key. Map the toggle yourself:

```lua
kugutsu.keymap.set("<prefix>t", function()
  require("agent-timeline").toggle()
end, { desc = "Toggle agent timeline" })
```

A hidden section keeps being refreshed and stays hidden across `reload_config`. The right sidebar disappears when no section is visible.

### Options

```lua
kugutsu.plugins.setup({
  { "myuron/agent-timeline.kugutsu", opts = { max_sessions = 3, max_events = 12 } },
})
```

| Option | Default | Description |
| --- | --- | --- |
| `projects_dir` | `$CLAUDE_CONFIG_DIR/projects`, or `~/.claude/projects` | Directory of Claude Code's transcripts. A leading `~` means the home directory |
| `interval` | `2000` | Refresh interval in milliseconds. A refresh is skipped while the previous one is still in progress |
| `active_minutes` | `10` | A session counts as running while its transcript changed within this many minutes |
| `max_sessions` | `5` | Most sessions shown |
| `max_events` | `8` | Most events shown per session |

Unknown options and values of the wrong type are errors.

### Errors

When `find` fails (e.g. `projects_dir` does not exist), the first card shows `Error:` and the first line of its stderr. The sessions keep their last cards, and the next refresh tries again.

## Development

```sh
nix develop          # or direnv allow
lua tests/run.lua    # tests with a fake kugutsu API
nix flake check      # tests and formatting
nix fmt
```

Inside the devShell, `KUGUTSU_CONFIG` points to `./init.lua` (ignored by Git), so Kugutsu started there loads this checkout with `{ dir = "." }`:

```sh
nix develop -c nix run github:myuron/kugutsu
```

## License

[MIT](LICENSE)
