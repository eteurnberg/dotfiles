#!/usr/bin/env bash
#
# Install-or-reload script for these dotfiles.
#
# Every step is idempotent -- each one either creates what's missing or
# refreshes what's already there -- so this is as much a "reload" as an
# "install" and is safe to re-run any time. Once it has run once it is also
# available as the `dotfiles` command from anywhere (see step_symlinks).
#
# Note that editing an already-tracked file needs no run at all: the tracked
# files are symlinked into place, so edits are live immediately. Re-running
# matters when adding a *new* tracked file, changing the Brewfile, or
# changing Neovim's plugin set.
#
# Usage:
#   ./install.sh                 run every step, in order
#   ./install.sh symlinks        run only the named step(s)
#   ./install.sh symlinks neovim run several, in the order given
#   ./install.sh apps            run an optional step (never run by default)
#   ./install.sh --list          list the steps
#   ./install.sh --help          this message
#
# Targeted like that, ordering is your responsibility -- see STEPS below for
# the dependencies between them. A plain full run is always correct.
#
# The optional steps (see OPTIONAL_STEPS) stay out of a full run: `apps`
# installs many GB of GUI applications, and `macos` rewrites system settings
# and restarts Dock/Finder. Both run only when named.
#
# Written for bash 3.2, which is what macOS still ships (so: no associative
# arrays, no `readlink -f`).

set -euo pipefail

# Resolve this script's own location *through* symlinks. When invoked as
# ~/.local/bin/dotfiles, BASH_SOURCE[0] is that symlink, so a plain dirname
# would yield ~/.local/bin rather than the repo and every symlink target
# below would be wrong. Plain readlink (no -f) because BSD and GNU differ.
SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SOURCE" ]; do
    SOURCE_DIR="$(cd -P "$(dirname "$SOURCE")" && pwd)"
    SOURCE="$(readlink "$SOURCE")"
    [[ $SOURCE != /* ]] && SOURCE="$SOURCE_DIR/$SOURCE"
done
DOTFILES_DIRECTORY="$(cd -P "$(dirname "$SOURCE")" && pwd)"
export DOTFILES_DIRECTORY

# Variables, make any wanted changes here
# .zshenv exports these, but a first run on a fresh machine comes from bash
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
ZSH_CONFIG_DIR="$XDG_CONFIG_HOME/zsh"  # .zshenv sets ZDOTDIR to this
GIT_CONFIG_DIR="$XDG_CONFIG_HOME/git"

TPM_LOCATION=~/.config/tmux/plugins/tpm
OH_MY_ZSH_LOCATION="$XDG_DATA_HOME/oh-my-zsh"
LEGACY_OH_MY_ZSH_LOCATION=~/.oh-my-zsh
OH_MY_ZSH_THEME_LOCATION="$OH_MY_ZSH_LOCATION/custom/themes/powerlevel10k"
# Cleared by step_zsh -- see there for why
STALE_POWERLEVEL9K_LOCATION="$OH_MY_ZSH_LOCATION/custom/themes/powerlevel9k"
ZSH_CUSTOM_PLUGINS_DIR="$OH_MY_ZSH_LOCATION/custom/plugins"
ZSH_CUSTOM_COMPLETIONS_DIR="$OH_MY_ZSH_LOCATION/custom/completions"

FONTS_DIR="$DOTFILES_DIRECTORY/fonts"
PITSTOP_DIRECTORY="${PITSTOP_DIRECTORY:-$HOME/dev/pitstop}"

# Tracked files that live directly in ~. The rest go under ~/.config, see
# step_symlinks.
dotfiles=(".vimrc" ".zshenv")

# Where pre-existing real files get moved before being replaced by a symlink
BACKUP_DIR="${HOME}/.dotfiles_backup/$(date +%Y%m%d%H%M%S)"

# The steps, in the order a full run executes them. Dependencies:
#   bootstrap -> packages (installs the brew that Brewfile install needs)
#   packages -> neovim   (needs nvim installed)
#   packages -> tmux     (tpm's plugin install needs the tmux binary)
#   symlinks -> xdg      (the moved files land in directories symlinks creates)
#   symlinks -> neovim   (Lazy sync reads ~/.config/nvim)
#   symlinks -> tmux     (tpm reads the plugin list from ~/.config/tmux/tmux.conf,
#                         and picks its plugin directory by that file's presence)
#   omz      -> zsh      (plugins live under $OH_MY_ZSH_LOCATION/custom)
#   omz      -> completions (they land under $OH_MY_ZSH_LOCATION/custom)
STEPS=(bootstrap packages omz zsh completions fonts symlinks xdg tmux neovim shell)

# Runnable by name, but never part of a full run -- see the header. Both also
# depend on bootstrap, for the same reason packages does.
OPTIONAL_STEPS=(apps macos)

step_description() {
    case "$1" in
        bootstrap)   echo "Install the Xcode Command Line Tools and Homebrew" ;;
        packages)    echo "Install Homebrew packages listed in Brewfile" ;;
        omz)         echo "Install oh-my-zsh" ;;
        zsh)         echo "Install the powerlevel10k theme and third-party zsh plugins" ;;
        completions) echo "Generate zsh completions for tools that emit their own" ;;
        tmux)        echo "Install Tmux Plugin Manager (tpm) and the plugins tmux.conf declares" ;;
        fonts)       echo "Install Powerline fonts" ;;
        symlinks)    echo "Symlink tracked config into place, plus the 'dotfiles' command" ;;
        xdg)         echo "Move untracked config, history and caches from ~ into the XDG directories" ;;
        neovim)      echo "Install/sync lazy.nvim-managed Neovim plugins" ;;
        shell)       echo "Make zsh the login shell" ;;
        apps)        echo "Install the GUI applications listed in Brewfile.apps" ;;
        macos)       echo "Apply the macOS system settings in macos/defaults.sh" ;;
        *)           echo "(no description)" ;;
    esac
}

# Symlink $1 to $2, backing up whatever currently lives at $2 first if it's a
# real file/directory rather than an already-existing symlink
link_dotfile() {
    local src="$1"
    local dest="$2"

    if [ -e "$dest" ] && [ ! -L "$dest" ]; then
        mkdir -p "$BACKUP_DIR"
        mv -v "$dest" "$BACKUP_DIR/"
    fi

    # -n matters when $dest is already a symlink pointing at a directory
    # (nvim/ is): without it ln follows the link and drops the new symlink
    # *inside* the target, so re-running this script would create a
    # self-referential nvim/nvim. Harmless for file symlinks, required for
    # directory ones, and supported by both BSD and GNU ln.
    ln -sfnv "$src" "$dest"
}

# Clear $1, a path a tracked file used to be linked to: a symlink is removed,
# a real file is backed up.
retire_dotfile() {
    local stale="$1"

    if [ -L "$stale" ]; then
        rm -v "$stale"
    elif [ -e "$stale" ]; then
        mkdir -p "$BACKUP_DIR"
        mv -v "$stale" "$BACKUP_DIR/"
    fi
}

# Move $1 to $2 unless $2 already exists, in which case $1 is left for a
# manual merge rather than overwritten.
move_to_xdg() {
    local src="$1"
    local dest="$2"

    [ -e "$src" ] || return 0
    if [ -e "$dest" ]; then
        echo "Both $src and $dest exist -- merge them by hand, then delete $src." >&2
        return 0
    fi
    mkdir -p "$(dirname "$dest")"
    mv -v "$src" "$dest"
}

# Install the two things every later step assumes but nothing else provides.
# The only step that can prompt for a password.
step_bootstrap() {
    if command -v brew >/dev/null 2>&1; then
        return 0
    fi

    # In practice always already installed -- cloning this repo needs git, and
    # invoking git is itself what triggers the Command Line Tools install -- so
    # this is a guard against a confusing failure further down, not a real
    # install path. `xcode-select --install` drives a GUI installer and can't be
    # waited on from here.
    if ! xcode-select -p >/dev/null 2>&1; then
        echo "The Xcode Command Line Tools aren't installed -- run 'xcode-select --install', let it finish, then re-run this." >&2
        return 1
    fi

    NONINTERACTIVE=1 /bin/bash -c \
        "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"

    # .zprofile puts brew on PATH for login shells, but it was never sourced by
    # *this* process, so without this the packages step in the same run still
    # wouldn't find brew.
    if [ -x /opt/homebrew/bin/brew ]; then
        eval "$(/opt/homebrew/bin/brew shellenv)"
    fi
}

# Install Homebrew-managed packages listed in Brewfile, if Homebrew itself
# is available. --no-upgrade keeps this idempotent -- it only installs
# what's missing, matching every other step below, rather than upgrading
# already-installed packages on every re-run.
step_packages() {
    if command -v brew >/dev/null 2>&1; then
        brew bundle install --no-upgrade --file="$DOTFILES_DIRECTORY/Brewfile"
    else
        echo "Homebrew not found -- skipping Brewfile install. See README for the manual package list." >&2
    fi
    register_notifier
}

# terminal-notifier's bottle is adhoc-signed, so macOS silently denies it
# notification permission until its bundle is registered and launched once.
# Without this the Claude Code notification hook installs cleanly, then never fires.
register_notifier() {
    local lsregister notifier_app
    lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    [ -x "$lsregister" ] || return 0

    notifier_app="$(brew --prefix terminal-notifier 2>/dev/null)/terminal-notifier.app"
    [ -d "$notifier_app" ] || return 0

    "$lsregister" -f "$notifier_app" 2>/dev/null
    open -g "$notifier_app" 2>/dev/null
}

# Install oh-my-zsh, if not installed already. An install at the old ~
# location is moved instead, along with the theme and plugins under custom/.
step_omz() {
    move_to_xdg "$LEGACY_OH_MY_ZSH_LOCATION" "$OH_MY_ZSH_LOCATION"

    # KEEP_ZSHRC stops the installer replacing .zshrc with its template; the
    # symlinks step links the tracked one into $ZSH_CONFIG_DIR.
    if [ ! -d "$OH_MY_ZSH_LOCATION" ]; then
        ZSH="$OH_MY_ZSH_LOCATION" ZDOTDIR="$ZSH_CONFIG_DIR" KEEP_ZSHRC=yes \
            sh -c "$(curl -fsSL https://raw.github.com/ohmyzsh/ohmyzsh/master/tools/install.sh)" "" --unattended
    fi
}

# Install oh-my-zsh theme powerlevel10k, plus the third-party plugins
# referenced in .zshrc's plugins=(), if not already installed. Plugin
# entries are "install dir name|git url".
step_zsh() {
    # Clear the powerlevel9k checkout left by the older config. Upstream's last
    # release was 2020 and it now redirects to powerlevel10k, which reads the
    # same POWERLEVEL9K_* parameters -- so this is a swap, not a reconfigure.
    # Guarded on .git so a hand-written theme of that name is never destroyed.
    if [ -d "$STALE_POWERLEVEL9K_LOCATION/.git" ]; then
        rm -rf "$STALE_POWERLEVEL9K_LOCATION"
        echo "Removed the superseded powerlevel9k checkout."
    fi

    # --depth=1: this is a vendored checkout nothing reads history from, and
    # powerlevel10k's is large enough to be worth not fetching. Note the theme
    # also fetches a gitstatusd binary into ~/.cache on the first prompt it
    # draws, so a fresh machine's first shell needs the network once more.
    if [ ! -d "$OH_MY_ZSH_THEME_LOCATION" ]; then
        git clone --depth=1 https://github.com/romkatv/powerlevel10k.git "$OH_MY_ZSH_THEME_LOCATION"
    fi

    local zsh_plugins entry plugin_dir plugin_url
    zsh_plugins=(
        "zsh-autosuggestions|https://github.com/zsh-users/zsh-autosuggestions"
        "zsh-syntax-highlighting|https://github.com/zsh-users/zsh-syntax-highlighting"
        "zsh-completions|https://github.com/zsh-users/zsh-completions"
        "you-should-use|https://github.com/MichaelAquilina/zsh-you-should-use.git"
    )
    for entry in "${zsh_plugins[@]}"; do
        plugin_dir="${entry%%|*}"
        plugin_url="${entry#*|}"
        if [ ! -d "$ZSH_CUSTOM_PLUGINS_DIR/$plugin_dir" ]; then
            git clone --depth 1 "$plugin_url" "$ZSH_CUSTOM_PLUGINS_DIR/$plugin_dir"
        fi
    done
}

# Generate completions for tools that emit their own but ship no file. Not
# tracked in the repo: the output is large and pinned to the local tool version.
step_completions() {
    mkdir -p "$ZSH_CUSTOM_COMPLETIONS_DIR"

    local refresh_cache=0

    # Needs the .NET 10 SDK; on failure the oh-my-zsh plugin's completion stays.
    # Temp file so a failed run can't truncate a working _dotnet, unprefixed so
    # compinit can't load it mid-run. The sed drops MSBuild-style specs (/v=,
    # /nologo), which _arguments rejects -- taking the whole spec list with them.
    if command -v dotnet >/dev/null 2>&1; then
        if dotnet completions script zsh 2>/dev/null \
            | sed -E "/^[[:space:]]*'\\/[A-Za-z?]/d" > "$ZSH_CUSTOM_COMPLETIONS_DIR/.dotnet.tmp"; then
            mv "$ZSH_CUSTOM_COMPLETIONS_DIR/.dotnet.tmp" "$ZSH_CUSTOM_COMPLETIONS_DIR/_dotnet"
            refresh_cache=1
        else
            rm -f "$ZSH_CUSTOM_COMPLETIONS_DIR/.dotnet.tmp"
            echo "'dotnet completions' failed (it needs the .NET 10 SDK or newer) -- keeping the oh-my-zsh plugin's completion." >&2
        fi
    else
        echo "dotnet not found -- skipping its completion." >&2
    fi

    # oh-my-zsh only rebuilds the dump when $fpath or its own git revision
    # changes, so a new file in an already-listed dir needs this to be noticed.
    if [ "$refresh_cache" -eq 1 ]; then
        rm -f "$XDG_CACHE_HOME"/zsh/zcompdump*
        echo "Cleared the zsh completion cache -- run 'reload' or open a new shell to pick the new completions up."
    fi
}

# Install Tmux Plugin Manager and the plugins tmux.conf declares, if not
# installed already. Runs after symlinks: tpm decides where to keep plugins by
# looking for ~/.config/tmux/tmux.conf, and reads the plugin list out of it, so
# the symlink has to exist first or this installs nothing into the wrong place.
step_tmux() {
    if [ ! -d "$TPM_LOCATION" ]; then
        git clone https://github.com/tmux-plugins/tpm "$TPM_LOCATION"
    fi

    # install_plugins is itself idempotent -- it skips plugins already checked
    # out -- but it needs a tmux server to read the @plugin options, so it can
    # only run once tmux itself is installed.
    if command -v tmux >/dev/null 2>&1; then
        "$TPM_LOCATION/bin/install_plugins"
    else
        echo "tmux not found -- skipping plugin install. Run '$TPM_LOCATION/bin/install_plugins' once tmux is available." >&2
    fi
}

# Install powerline fonts, if not installed already
step_fonts() {
    if [ ! -d "$FONTS_DIR" ]; then
        git clone https://github.com/powerline/fonts "$FONTS_DIR"
        "$FONTS_DIR/install.sh"
    fi
}

step_symlinks() {
    local dotfile stale

    for dotfile in "${dotfiles[@]}"; do
        link_dotfile "$DOTFILES_DIRECTORY/${dotfile}" "${HOME}/${dotfile}"
    done

    # Claude Code's config lives in its own repo, pitstop, which links itself
    # into ~/.claude
    if [ -x "$PITSTOP_DIRECTORY/install.sh" ]; then
        "$PITSTOP_DIRECTORY/install.sh"
    else
        echo "pitstop not found at $PITSTOP_DIRECTORY -- skipping Claude Code config." >&2
    fi

    # Symlink lazygit's config file specifically, since ~/.config/lazygit could
    # hold other runtime state alongside it
    mkdir -p "${HOME}/.config/lazygit"
    link_dotfile "$DOTFILES_DIRECTORY/lazygit-config.yml" "${HOME}/.config/lazygit/config.yml"

    # Symlink Ghostty's config file specifically, since ~/.config/ghostty could
    # hold other runtime state (themes, cache) alongside it
    mkdir -p "${HOME}/.config/ghostty"
    link_dotfile "$DOTFILES_DIRECTORY/ghostty-config" "${HOME}/.config/ghostty/config"

    # Same per-file treatment for tmux: ~/.config/tmux also holds tpm's plugin
    # checkouts, which must stay untracked.
    #
    # Clear the two ~/.tmux* entries left behind by the older layout first.
    # tmux searches ~/.tmux.conf *before* ~/.config/tmux/tmux.conf, so a stale
    # one keeps winning and the move would silently have no effect.
    for stale in "${HOME}/.tmux.conf" "${HOME}/.tmuxline_snapshot.conf"; do
        retire_dotfile "$stale"
    done
    mkdir -p "${HOME}/.config/tmux"
    link_dotfile "$DOTFILES_DIRECTORY/tmux.conf" "${HOME}/.config/tmux/tmux.conf"
    link_dotfile "$DOTFILES_DIRECTORY/tmux/layouts" "${HOME}/.config/tmux/layouts"
    link_dotfile "$DOTFILES_DIRECTORY/tmux/scripts" "${HOME}/.config/tmux/scripts"
    link_dotfile "$DOTFILES_DIRECTORY/tmux/agent-status.conf" "${HOME}/.config/tmux/agent-status.conf"

    # zsh reads these from $ZDOTDIR, which ~/.zshenv sets. .zshenv is linked
    # here as well because nested shells inherit ZDOTDIR and look for it here.
    for stale in "${HOME}/.zprofile" "${HOME}/.zshrc"; do
        retire_dotfile "$stale"
    done
    mkdir -p "$ZSH_CONFIG_DIR"
    for dotfile in ".zshenv" ".zprofile" ".zshrc"; do
        link_dotfile "$DOTFILES_DIRECTORY/${dotfile}" "${ZSH_CONFIG_DIR}/${dotfile}"
    done

    # git reads ~/.gitconfig ahead of the XDG file, and `git config --global`
    # writes to it whenever it exists, so the old link has to go entirely.
    for stale in "${HOME}/.gitconfig" "${HOME}/.gitignore_global"; do
        retire_dotfile "$stale"
    done
    mkdir -p "$GIT_CONFIG_DIR"
    link_dotfile "$DOTFILES_DIRECTORY/.gitconfig" "${GIT_CONFIG_DIR}/config"
    link_dotfile "$DOTFILES_DIRECTORY/.gitignore_global" "${GIT_CONFIG_DIR}/ignore"

    # Symlink the whole nvim/ directory as one unit, unlike the per-file
    # treatment above -- Neovim's XDG layout keeps all plugin/cache/state data
    # under ~/.local/share/nvim and ~/.local/state/nvim, never inside
    # ~/.config/nvim itself, so nothing untracked can ever need to coexist
    # there the way Claude Code's or lazygit's runtime data does.
    mkdir -p "${HOME}/.config"
    link_dotfile "$DOTFILES_DIRECTORY/nvim" "${HOME}/.config/nvim"

    # Make this script runnable from anywhere as `dotfiles`. ~/.local/bin is
    # already first on PATH via .zshenv, so this needs no PATH change -- and
    # unlike a shell alias it works from non-interactive shells too.
    mkdir -p "${HOME}/.local/bin"
    link_dotfile "$DOTFILES_DIRECTORY/install.sh" "${HOME}/.local/bin/dotfiles"

    if [ -d "$BACKUP_DIR" ]; then
        echo "Backed up pre-existing files to $BACKUP_DIR"
    fi
}

# Move what tools left in ~ before .zshenv pointed them at the XDG
# directories. A no-op once done, and on a fresh machine.
step_xdg() {
    move_to_xdg "${HOME}/.gitconfig.local" "${GIT_CONFIG_DIR}/config.local"
    move_to_xdg "${HOME}/.zshrc.local" "${ZSH_CONFIG_DIR}/.zshrc.local"

    # Shells still open from before the move keep appending to the old file
    # when they exit, so this merges rather than refusing like move_to_xdg.
    local old_history="${HOME}/.zsh_history"
    local new_history="${XDG_STATE_HOME}/zsh/history"
    if [ -f "$old_history" ]; then
        mkdir -p "$(dirname "$new_history")"
        if [ -f "$new_history" ]; then
            cat "$old_history" "$new_history" > "${new_history}.merge"
            mv "${new_history}.merge" "$new_history"
            rm -v "$old_history"
        else
            mv -v "$old_history" "$new_history"
        fi
    fi

    # Caches -- regenerated on demand, so nothing to keep
    rm -fv "${HOME}"/.zcompdump*
    if [ -d "${HOME}/.npm" ] && [ ! -L "${HOME}/.npm" ]; then
        rm -rf "${HOME}/.npm"
        echo "Removed ~/.npm (npm's cache is now under $XDG_CACHE_HOME/npm)."
    fi

    # Precreated so the AWS and Azure CLIs, which .zshenv points here, find a
    # home for their config on first use.
    mkdir -p "$XDG_CONFIG_HOME/aws" "$XDG_CONFIG_HOME/azure"
}

# Install/sync lazy.nvim-managed Neovim plugins, if nvim is installed. Runs
# headless so a fresh machine bootstraps fully non-interactively -- no
# manual :Lazy sync needed on a new box.
step_neovim() {
    if command -v nvim >/dev/null 2>&1; then
        nvim --headless "+Lazy! sync" +qa
    fi
}

# Change shell to zsh if not changed already. chsh requires the target to
# be listed in /etc/shells -- true automatically for the system zsh, but
# not for one just brewed above, so check first rather than hard-failing
# under set -e; fixing /etc/shells needs sudo, too invasive to do silently.
step_shell() {
    local zsh_bin
    zsh_bin="$(command -v zsh)"
    if [ "$SHELL" != "$zsh_bin" ]; then
        if grep -qxF "$zsh_bin" /etc/shells 2>/dev/null; then
            chsh -s "$zsh_bin"
        else
            echo "NOTE: $zsh_bin isn't listed in /etc/shells, so chsh was skipped." >&2
            echo "Run: sudo sh -c \"echo $zsh_bin >> /etc/shells\" && chsh -s $zsh_bin" >&2
        fi
    fi
}

# Install the GUI applications in Brewfile.apps. Same --no-upgrade contract as
# step_packages; kept a separate step, and out of STEPS, because this pulls
# down many GB that not every machine wants.
step_apps() {
    if command -v brew >/dev/null 2>&1; then
        if ! brew bundle install --no-upgrade --file="$DOTFILES_DIRECTORY/Brewfile.apps"; then
            echo "If an adopted app failed with 'chgrp: ... Operation not permitted', give your terminal" >&2
            echo "App Management access (System Settings > Privacy & Security), restart it, then re-run this." >&2
            return 1
        fi
    else
        echo "Homebrew not found -- skipping Brewfile.apps install. Run './install.sh bootstrap' first." >&2
    fi
}

# Apply the tracked macOS system settings. Out of STEPS because it restarts
# Dock and Finder and overwrites anything changed in System Settings since the
# last run -- neither belongs in a step people run to pick up a new dotfile.
step_macos() {
    if [ "$(uname)" = "Darwin" ]; then
        "$DOTFILES_DIRECTORY/macos/defaults.sh"
    else
        echo "Not macOS -- skipping system settings." >&2
    fi
}

# Prints the header comment above (lines 3-28) as the usage text, so the
# two can't drift apart. Keep the range in step if that block moves.
usage() {
    sed -n '3,28p' "$0" | sed 's/^# \{0,1\}//'
}

list_steps() {
    local step
    echo "Steps, in the order a full run executes them:"
    for step in "${STEPS[@]}"; do
        printf '  %-11s %s\n' "$step" "$(step_description "$step")"
    done
    echo
    echo "Optional steps, run only when named:"
    for step in "${OPTIONAL_STEPS[@]}"; do
        printf '  %-11s %s\n' "$step" "$(step_description "$step")"
    done
}

is_valid_step() {
    local candidate="$1" step
    for step in "${STEPS[@]}" "${OPTIONAL_STEPS[@]}"; do
        [ "$step" = "$candidate" ] && return 0
    done
    return 1
}

run_step() {
    echo "==> $1: $(step_description "$1")"
    "step_$1"
}

main() {
    local requested=()
    local arg step

    for arg in "$@"; do
        case "$arg" in
            -h|--help) usage; return 0 ;;
            -l|--list) list_steps; return 0 ;;
            -*)
                echo "Unknown option: $arg" >&2
                echo "Try --help." >&2
                return 1
                ;;
            *)
                if ! is_valid_step "$arg"; then
                    echo "Unknown step: $arg" >&2
                    echo "Valid steps: ${STEPS[*]}" >&2
                    echo "Optional steps: ${OPTIONAL_STEPS[*]}" >&2
                    return 1
                fi
                requested+=("$arg")
                ;;
        esac
    done

    # No steps named: run them all, in STEPS order.
    if [ ${#requested[@]} -eq 0 ]; then
        requested=("${STEPS[@]}")
    fi

    for step in "${requested[@]}"; do
        run_step "$step"
    done
}

main "$@"
