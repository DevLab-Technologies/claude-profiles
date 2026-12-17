#!/bin/sh
# Installs claude-profile to ~/.local/bin and loads it from your shell startup file.
# Usage: sh cli/install.sh            (from a clone)
set -eu

src_dir=$(cd "$(dirname "$0")" && pwd)
bin_dir="${XDG_BIN_HOME:-$HOME/.local/bin}"
mkdir -p "$bin_dir"
cp "$src_dir/claude-profile" "$bin_dir/claude-profile"
chmod +x "$bin_dir/claude-profile"
echo "Installed $bin_dir/claude-profile"

add_line() {  # add_line <file> <line>
    touch "$1"
    if grep -qF "$2" "$1"; then
        echo "Already set up in $1"
    else
        printf '\n# claude-profile: claude-<profile> commands for Claude Code\n%s\n' "$2" >> "$1"
        echo "Added setup to $1"
    fi
}

case "$(basename "${SHELL:-sh}")" in
    zsh)  add_line "$HOME/.zshrc" 'eval "$("$HOME/.local/bin/claude-profile" init zsh)"' ;;
    bash) add_line "$HOME/.bashrc" 'eval "$("$HOME/.local/bin/claude-profile" init bash)"' ;;
    fish)
        mkdir -p "$HOME/.config/fish/conf.d"
        printf '%s\n' "\"$HOME/.local/bin/claude-profile\" init fish | source" > "$HOME/.config/fish/conf.d/claude-profile.fish"
        echo "Added $HOME/.config/fish/conf.d/claude-profile.fish"
        ;;
    *) echo "Add this to your shell startup file: eval \"\$(claude-profile init sh)\"" ;;
esac

case ":$PATH:" in
    *":$bin_dir:"*) ;;
    *) echo "Note: $bin_dir is not on your PATH. Add it to use claude-profile directly." ;;
esac
echo "Open a new terminal, then: claude-profile add work"
