# Cron Monitor

A native macOS menu bar app that auto-discovers your cron jobs, launchd agents, Homebrew services, and MCP server configs — then shows their health at a glance.

Green = all healthy. Yellow = something is overdue. Red = something failed.

<!-- ![screenshot](screenshot.png) -->

## Install

```bash
git clone https://github.com/Suyashpoddar/-cron-monitor.git
cd -cron-monitor
./install.sh
```

Requires Xcode Command Line Tools (`xcode-select --install`).

No Xcode project, no Swift Package Manager, no dependencies. Just one Swift file compiled with `swiftc`.

## Uninstall

```bash
./uninstall.sh
```

## What It Monitors

Cron Monitor discovers everything automatically. No configuration needed.

### Cron Jobs
- **User crontab** (`crontab -l`) — parses schedule and tracks last run via stamp files
- **Periodic scripts** (`/etc/periodic/daily|weekly|monthly`) — if present

### Launch Agents and Daemons
- **User LaunchAgents** (`~/Library/LaunchAgents/*.plist`) — checks PID and exit status via `launchctl`
- **System LaunchAgents** (`/Library/LaunchAgents/*.plist`) — shown in a submenu
- **System LaunchDaemons** (`/Library/LaunchDaemons/*.plist`) — shown in a submenu

### Homebrew Services
- **`brew services list`** — discovers all Homebrew-managed services, deduplicates with LaunchAgent plists

### MCP Servers
Discovers Model Context Protocol server configs from:
- **Claude Desktop** — `~/Library/Application Support/Claude/claude_desktop_config.json`
- **Claude Code** — `~/.claude.json` (global + per-project), `~/.claude/.mcp.json`
- **Cursor** — `~/.cursor/mcp.json`, `~/.cursor/config/mcp_servers.json`

Only server names and transport types are read. API keys and tokens are never accessed or logged.

## How It Works

- Single Swift file (`main.swift`), compiled to a native binary
- Runs as a macOS menu bar accessory app (no Dock icon)
- **Discovery** runs every 5 minutes: shells out to `crontab -l` and `brew services list`, reads plist files and JSON configs
- **Status checks** run every 60 seconds: reads stamp files, queries `launchctl list`, scans log files
- macOS notifications fire on new failures only (no repeat alerts)
- Click the menu bar icon to see all discovered items grouped by source

### Status Icons

| Icon | Meaning |
|------|---------|
| Green checkmark | All jobs healthy |
| Yellow clock | A job hasn't run when expected |
| Red exclamation | A job failed or isn't running |

## Configuration

Cron Monitor works out of the box with zero configuration. For advanced use:

### Custom cron log path

If your cron jobs write errors to a log file, tell Cron Monitor where to find it:

```bash
mkdir -p ~/.cron-monitor
echo '{"cronLogPath": "path/to/your/cron.log"}' > ~/.cron-monitor/config.json
```

Relative paths are resolved from `$HOME`. Absolute paths work too.

### Cron job stamp files

For cron jobs to show "last run" times, append a timestamp write to your crontab entries:

```
0 1 * * * /path/to/your-script.sh && date +%s > ~/.cron-stamps/your-script.last_run
```

Cron Monitor reads `~/.cron-stamps/*.last_run` files automatically. Jobs without stamp files still appear — they just show "No stamp file" instead of a last-run time.

### System services

System LaunchAgents and LaunchDaemons appear in a collapsed "System Services" submenu to reduce noise. They're checked via `launchctl list` — some may show "System service" status since they run in a different launchd domain.

### Notifications

Cron Monitor uses `osascript` to send macOS notifications when a job fails. On macOS 13+, notifications from non-bundled apps may not appear unless you grant permission in System Settings > Notifications. The menu bar icon (the core feature) always works regardless of notification settings.

## Building from source

```bash
swiftc -O -o cron-monitor main.swift -framework Cocoa
./cron-monitor
```

## License

MIT
