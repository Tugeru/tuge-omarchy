#!/usr/bin/env bash
set -Eeuo pipefail

usage() {
  cat <<'USAGE'
Usage: ./install.sh [--dry-run|-n]

Link repository-managed configuration into ~/.config and ~/.zshrc.

The installer also ensures the zsh completion packages are installed.

If Ardia is installed, select the Omarchy palette and enable its systemd
user watcher. Sidebar syncing requires Ardia's in-app CLI.

Options:
  -n, --dry-run  Show planned package installs, backups, and symlinks without changing anything.
  -h, --help     Show this help.
USAGE
}

dry_run=0
while (($#)); do
  case "$1" in
    -n|--dry-run)
      dry_run=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s\n\n' "$1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
source_root="$repo_root/config"
config_root="${HOME:?}/.config"
backup_root="${HOME:?}/.local/state/tuge-omarchy/backups/$(date -u +%Y%m%dT%H%M%S%N)"

# Every entry is mirrored under config/ and linked to the same relative path
# below ~/.config. Keep this list explicit so browser profiles and runtime state
# can never be imported accidentally.
managed_paths=(
  'hypr'
  'omarchy/shell.json'
  'omarchy/shell.toml'
  'omarchy/extensions'
  'omarchy/hooks'
  'omarchy/themes'
  'alacritty'
  'foot'
  'kitty'
  'ghostty'
  'btop'
  'lazygit'
  'nvim'
  'tmux'
  'opencode'
  'herdr'
  'starship.toml'
  'mimeapps.list'
  'xdg-terminals.list'
)

required_packages=(
  zsh-autosuggestions
  zsh-syntax-highlighting
  zsh-completions
)

# Entries use source-relative-path:home-relative-target-path.
home_managed_paths=(
  'zshrc:.zshrc'
)

printf 'Repository: %s\n' "$repo_root"
printf 'Mode:       %s\n' "$([[ $dry_run -eq 1 ]] && printf 'dry-run' || printf 'install')"

# Validate every source before changing any destination.
for rel in "${managed_paths[@]}"; do
  source="$source_root/$rel"
  if [[ ! -e "$source" && ! -L "$source" ]]; then
    printf 'Missing repository source: %s\n' "$source" >&2
    exit 1
  fi
done

for mapping in "${home_managed_paths[@]}"; do
  IFS=: read -r source_rel target_rel <<<"$mapping"
  source="$repo_root/$source_rel"
  if [[ ! -e "$source" && ! -L "$source" ]]; then
    printf 'Missing repository source: %s\n' "$source" >&2
    exit 1
  fi
done

if ((dry_run == 1)); then
  printf '[packages] omarchy pkg add %s\n' "${required_packages[*]}"
elif ! command -v omarchy >/dev/null 2>&1; then
  printf 'Required command not found: omarchy\n' >&2
  exit 1
else
  printf '[packages] ensuring zsh completion packages are installed\n'
  omarchy pkg add "${required_packages[@]}"
fi

link_managed_path() {
  local source="$1"
  local target="$2"
  local backup_rel="$3"
  local desired current backup

  desired=$(readlink -f -- "$source")

  if [[ -L "$target" ]]; then
    current=$(readlink -f -- "$target" 2>/dev/null || true)
    if [[ "$current" == "$desired" ]]; then
      printf '[skip]  %s already links to repository\n' "$target"
      return
    fi
  fi

  if [[ -e "$target" || -L "$target" ]]; then
    backup="$backup_root/$backup_rel"
    printf '[backup] %s -> %s\n' "$target" "$backup"
    if ((dry_run == 0)); then
      mkdir -p -- "$(dirname -- "$backup")"
      mv -- "$target" "$backup"
    fi
  fi

  printf '[link]   %s -> %s\n' "$target" "$source"
  if ((dry_run == 0)); then
    mkdir -p -- "$(dirname -- "$target")"
    ln -s -- "$source" "$target"
  fi
}

for rel in "${managed_paths[@]}"; do
  link_managed_path "$source_root/$rel" "$config_root/$rel" ".config/$rel"
done

# Ardia ships the browser launcher separately from its in-app CLI. The palette
# works without the CLI, which the profile watcher uses once enabled in Ardia.
setup_ardia_theme() (
  if ! command -v ardia >/dev/null 2>&1 && [[ ! -x "$HOME/.local/bin/ardia" ]]; then
    printf '[skip]  Ardia theme setup (browser absent)\n'
    return
  fi

  local config_file="${ARDIA_CONFIG_HOME:-${XDG_CONFIG_HOME:-$config_root}}/ardia/config.json"
  local hook="$config_root/omarchy/hooks/theme-set.d/20-ardia-theme"
  local watcher=ardia-omarchy-theme.path unit input=/dev/null temp_file

  printf '[theme] select the current Omarchy palette in %s\n' "$config_file"
  if ((dry_run == 0)); then
    "$hook"
    config_file=$(readlink -f -- "$config_file")
    if [[ -e "$config_file" ]]; then
      input="$config_file"
    fi

    temp_file=$(mktemp "${config_file%/*}/.config.XXXXXX")
    trap 'rm -f -- "$temp_file"' EXIT
    jq -es '
      if length == 0 then {} elif length == 1 then .[0]
      else error("expected one Ardia config object") end
      | .theme = "omarchy"
      | .settings.appearance = "auto"
      | .settings.extendWebsiteColor = false
    ' "$input" >"$temp_file"
    if ! cmp -s -- "$temp_file" "$config_file"; then
      mv -fT -- "$temp_file" "$config_file"
    fi
  fi

  for unit in "$watcher" ardia-omarchy-theme.service; do
    link_managed_path "$source_root/systemd/user/$unit" "$config_root/systemd/user/$unit" ".config/systemd/user/$unit"
  done
  # Install the WantedBy link even when no user systemd session is running.
  local wants="systemd/user/default.target.wants/$watcher"
  link_managed_path "$source_root/systemd/user/$watcher" "$config_root/$wants" ".config/$wants"
  if ((dry_run == 0)); then
    if systemctl --user daemon-reload && systemctl --user start "$watcher"; then
      if ! systemctl --user start ardia-omarchy-theme.service; then
        printf '[warn]  could not apply the Ardia sidebar theme now; the watcher will retry on theme changes and browser startup\n' >&2
      fi
    else
      printf '[warn]  Ardia theme watcher enabled for the next user session\n' >&2
    fi
  fi
)

setup_ardia_theme

for mapping in "${home_managed_paths[@]}"; do
  IFS=: read -r source_rel target_rel <<<"$mapping"
  link_managed_path "$repo_root/$source_rel" "$HOME/$target_rel" "home/$target_rel"
done

if ((dry_run == 1)); then
  printf 'Dry run complete. No packages, files, backups, or symlinks were changed.\n'
else
  printf 'Installation complete. Backups: %s\n' "$backup_root"
fi
