#!/bin/zsh
set -e

ask() { read -q "?$1 [y/N] " && echo || { echo; return 1; } }

command -v brew >/dev/null || { echo "Homebrew not found. Install it from brew.sh first."; exit 1; }

need() { # need <command> <brew package> [--cask]
  command -v "$1" >/dev/null && { echo "✓ $1"; return; }
  if ask "$1 is missing. Install $2 with Homebrew?"; then
    brew install $3 "$2"
  else
    echo "$1 is required, stopping."; exit 1
  fi
}

need tmux tmux
need bun oven-sh/bun/bun
need op 1password-cli --cask
need claude claude-code --cask

echo "Pulling the bot token from 1Password..."
mkdir -p ~/.claude/channels/discord
echo "DISCORD_BOT_TOKEN=$(op read 'op://Private/Discord/provenance emu bot token')" > ~/.claude/channels/discord/.env
chmod 600 ~/.claude/channels/discord/.env

TMUX_BIN=$(command -v tmux)
PLIST=~/Library/LaunchAgents/com.joematt.claude-discord.plist
cat > $PLIST <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.joematt.claude-discord</string>
<key>ProgramArguments</key><array>
<string>$TMUX_BIN</string><string>new-session</string><string>-d</string><string>-s</string><string>discord</string>
<string>claude --channels plugin:discord@claude-plugins-official</string>
</array>
<key>EnvironmentVariables</key><dict><key>PATH</key><string>$HOME/.local/bin:$HOME/.bun/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string></dict>
<key>WorkingDirectory</key><string>$HOME</string>
<key>RunAtLoad</key><true/>
<key>AbandonProcessGroup</key><true/>
</dict></plist>
EOF

launchctl bootout gui/$(id -u) $PLIST 2>/dev/null || true
launchctl bootstrap gui/$(id -u) $PLIST
echo "Bot started. Watch it with: tmux attach -t discord  (Ctrl+B then D to leave)"

