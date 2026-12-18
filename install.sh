#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

REPO_DIR="$SCRIPT_DIR"

# -------- Flags --------
DRY_RUN=0
ASSUME_YES=0
MIGRATE=0

usage() {
	cat <<'EOF'
Usage: ./install.sh [--dry-run] [--yes] [--migrate] [--help]

  --dry-run   Print the planned actions and exit without making changes.
  --yes       Skip the "Proceed? [y/N]" confirmation prompt.
  --migrate   Enable destructive replacement of pre-existing manual installs
              (e.g. ~/.tfenv git clone -> brew tfenv) and back up + replace
              stale plain-file copies of dotfiles in $HOME.
  --help      Print this message and exit.

Flags are independent and can be combined. --dry-run overrides --yes.
EOF
}

while [ $# -gt 0 ]; do
	case "$1" in
		--dry-run) DRY_RUN=1 ;;
		--yes)     ASSUME_YES=1 ;;
		--migrate) MIGRATE=1 ;;
		--help|-h) usage; exit 0 ;;
		*) echo "Unknown flag: $1" >&2; usage >&2; exit 2 ;;
	esac
	shift
done

# -------- OS detection --------
OS=""
case "$(uname -s)" in
	Darwin) OS="macos" ;;
	Linux)  OS="linux" ;;
	*) echo "Unsupported OS: $(uname -s)" >&2; exit 1 ;;
esac

ARCH=$(uname -m)

# -------- Planned actions --------
# Each entry: "section|do_function|description|status"
# section ∈ {Packages, Symlinks, Config, "Curl installs (no brew formula available)"}
# status ∈ {"", "skip: ...", "migrate: ...", "convert: ...", "new", "backup ...", "replace ..."}
PLANNED_ACTIONS=()

planned_action() {
	# Args: section, do_function, description, [status]
	local section="$1" fn="$2" desc="$3" status="${4:-}"
	PLANNED_ACTIONS+=("$section|$fn|$desc|$status")
}

render_plan() {
	local prev_section=""
	local i=0
	echo
	echo "Planned actions for $OS ($ARCH):"
	echo
	for entry in "${PLANNED_ACTIONS[@]+"${PLANNED_ACTIONS[@]}"}"; do
		local section="${entry%%|*}"
		local rest="${entry#*|}"
		local fn="${rest%%|*}"
		rest="${rest#*|}"
		local desc="${rest%%|*}"
		local status="${rest#*|}"
		if [ "$section" != "$prev_section" ]; then
			echo "  $section"
			prev_section="$section"
		fi
		i=$((i+1))
		if [ -n "$status" ]; then
			printf "   %2d. %s   [%s]\n" "$i" "$desc" "$status"
		else
			printf "   %2d. %s\n" "$i" "$desc"
		fi
	done
	echo
}

execute_plan() {
	for entry in "${PLANNED_ACTIONS[@]+"${PLANNED_ACTIONS[@]}"}"; do
		local rest="${entry#*|}"
		local fn="${rest%%|*}"
		rest="${rest#*|}"
		local desc="${rest%%|*}"
		local status="${rest#*|}"
		# Entries whose status starts with "skip:" are documented no-ops.
		# Skip them outright so execution output doesn't contradict the plan.
		if [[ "$status" == skip:* ]]; then
			continue
		fi
		echo "→ $desc"
		"$fn"
	done
}

prompt_or_proceed() {
	if [ "$ASSUME_YES" -eq 1 ]; then
		return 0
	fi
	read -r -p "Proceed? [y/N] " reply
	case "$reply" in
		[yY]|[yY][eE][sS]) return 0 ;;
		*) echo "Aborted."; exit 0 ;;
	esac
}

# -------- Homebrew --------

BREW_INSTALL_URL="https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh"

brew_prefix() {
	# Best-guess brew prefix for the current OS/arch. Used in plan text;
	# do_* functions re-resolve via `brew --prefix` after install.
	if command -v brew > /dev/null 2>&1; then
		brew --prefix
		return
	fi
	case "$OS" in
		macos)
			if [ "$ARCH" = "arm64" ]; then
				echo "/opt/homebrew"
			else
				echo "/usr/local"
			fi
			;;
		linux) echo "/home/linuxbrew/.linuxbrew" ;;
	esac
}

find_brew_bin() {
	# Locate the brew binary. Checks $PATH first, then canonical install
	# prefixes per OS — so that a brew installed but not yet exported into
	# this script's PATH (e.g. ~/.zshenv not sourced) is still detected.
	# Echoes the path on success, empty string on failure.
	if command -v brew > /dev/null 2>&1; then
		command -v brew
		return
	fi
	case "$OS" in
		macos)
			[ -x "/opt/homebrew/bin/brew" ] && { echo "/opt/homebrew/bin/brew"; return; }
			[ -x "/usr/local/bin/brew" ]    && { echo "/usr/local/bin/brew";    return; }
			;;
		linux)
			[ -x "/home/linuxbrew/.linuxbrew/bin/brew" ] && { echo "/home/linuxbrew/.linuxbrew/bin/brew"; return; }
			;;
	esac
}

plan_homebrew() {
	if command -v brew > /dev/null 2>&1; then
		planned_action "Packages" "do_homebrew" "Install Homebrew" "skip: already present at $(brew --prefix)"
	elif [ -n "$(find_brew_bin)" ]; then
		# Installed at canonical path but absent from this script's PATH.
		# do_homebrew will eval shellenv so subsequent brew calls work — not
		# marked skip because the function still has work to do.
		planned_action "Packages" "do_homebrew" "Expose Homebrew at $(brew_prefix) (already installed, not on PATH)"
	else
		planned_action "Packages" "do_homebrew" "Install Homebrew (curl-install from $BREW_INSTALL_URL)"
	fi
}

do_homebrew() {
	if command -v brew > /dev/null 2>&1; then
		return 0
	fi
	local bin
	bin=$(find_brew_bin)
	if [ -n "$bin" ]; then
		eval "$("$bin" shellenv)"
		return 0
	fi
	NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL "$BREW_INSTALL_URL")"
	# After install, expose brew in this shell so subsequent steps can use it.
	local prefix
	prefix=$(brew_prefix)
	if [ -x "$prefix/bin/brew" ]; then
		eval "$("$prefix/bin/brew" shellenv)"
	fi
}

# -------- Brew packages --------

brew_formula_installed() {
	brew list --formula "$1" > /dev/null 2>&1
}

plan_brew_formula() {
	# Args: formula_name, do_function_name
	local name="$1" fn="$2"
	if brew_formula_installed "$name"; then
		planned_action "Packages" "$fn" "brew install $name" "skip: already present"
	else
		planned_action "Packages" "$fn" "brew install $name"
	fi
}

plan_zsh() {
	# On macOS the system zsh is always present and is the canonical login shell;
	# we don't install brew's zsh unless the system one is unexpectedly missing.
	if [ "$OS" = "macos" ]; then
		if command -v zsh > /dev/null 2>&1; then
			planned_action "Packages" "do_zsh" "Install zsh" "skip: already present at $(command -v zsh)"
		else
			planned_action "Packages" "do_zsh" "brew install zsh"
		fi
	else
		# Linux: zsh is installed via apt in plan_linux_prereqs (Task 10),
		# because it needs to be in /etc/shells. Nothing to do here.
		return 0
	fi
}

do_zsh() {
	if command -v zsh > /dev/null 2>&1; then return 0; fi
	brew install zsh
}

plan_spaceship() {
	# Detect pre-existing manual git clone install.
	local manual="$HOME/.oh-my-zsh/custom/themes/spaceship-prompt"
	if [ -d "$manual" ]; then
		if [ "$MIGRATE" -eq 1 ]; then
			planned_action "Packages" "do_spaceship" "brew install spaceship" "migrate: remove $manual git clone first"
		else
			planned_action "Packages" "do_spaceship" "brew install spaceship" "skip: manual install present (re-run with --migrate to replace)"
		fi
		return
	fi
	plan_brew_formula spaceship do_spaceship
}

do_spaceship() {
	local manual="$HOME/.oh-my-zsh/custom/themes/spaceship-prompt"
	if [ -d "$manual" ]; then
		if [ "$MIGRATE" -eq 1 ]; then
			rm -rf "$manual"
		else
			return 0  # plan said skip; respect it
		fi
	fi
	if brew_formula_installed spaceship; then return 0; fi
	brew install spaceship
}

plan_tfenv() {
	local manual="$HOME/.tfenv"
	if [ -d "$manual/.git" ]; then
		if [ "$MIGRATE" -eq 1 ]; then
			planned_action "Packages" "do_tfenv" "brew install tfenv" "migrate: remove $manual git clone first"
		else
			planned_action "Packages" "do_tfenv" "brew install tfenv" "skip: manual install present (re-run with --migrate to replace)"
		fi
		return
	fi
	plan_brew_formula tfenv do_tfenv
}

do_tfenv() {
	local manual="$HOME/.tfenv"
	if [ -d "$manual/.git" ]; then
		if [ "$MIGRATE" -eq 1 ]; then
			rm -rf "$manual"
		else
			return 0
		fi
	fi
	if brew_formula_installed tfenv; then return 0; fi
	brew install tfenv
}

# -------- Font: Maple Mono NF --------

FONT_LINUX_RELEASE_API="https://api.github.com/repos/subframe7536/maple-font/releases/latest"
FONT_LINUX_INSTALL_DIR="$HOME/.local/share/fonts/MapleMonoNF"

brew_cask_installed() {
	brew list --cask "$1" > /dev/null 2>&1
}

font_linux_installed() {
	# Note: `grep -q` short-circuits as soon as it matches, which SIGPIPEs the
	# upstream fc-list — and under `set -o pipefail` that turns into a false
	# negative. Drop -q and redirect instead so grep drains its input.
	command -v fc-list > /dev/null 2>&1 && fc-list 2>/dev/null | grep -i 'Maple Mono NF' > /dev/null
}

plan_font() {
	case "$OS" in
		macos)
			if brew_cask_installed font-maple-mono-nf; then
				planned_action "Packages" "do_font" "brew install --cask font-maple-mono-nf" "skip: already present"
			else
				planned_action "Packages" "do_font" "brew install --cask font-maple-mono-nf"
			fi
			;;
		linux)
			if font_linux_installed; then
				planned_action "Packages" "do_font" "Install Maple Mono NF from github.com/subframe7536/maple-font releases" "skip: already present"
			else
				planned_action "Packages" "do_font" "Install Maple Mono NF from github.com/subframe7536/maple-font releases into $FONT_LINUX_INSTALL_DIR"
			fi
			;;
	esac
}

do_font() {
	case "$OS" in
		macos)
			if brew_cask_installed font-maple-mono-nf; then return 0; fi
			brew install --cask font-maple-mono-nf
			;;
		linux)
			if font_linux_installed; then return 0; fi
			mkdir -p "$FONT_LINUX_INSTALL_DIR"
			local asset_url
			asset_url=$(curl -fsSL "$FONT_LINUX_RELEASE_API" \
				| grep -E '"browser_download_url".*MapleMono-NF\.zip"' \
				| head -1 \
				| sed -E 's/.*"(https[^"]+)".*/\1/' || true)
			if [ -z "$asset_url" ]; then
				echo "Could not find Maple Mono NF zip in latest release" >&2
				return 1
			fi
			local tmpdir
			tmpdir=$(mktemp -d)
			# shellcheck disable=SC2064
			trap "rm -rf '$tmpdir'" RETURN
			curl -fsSL "$asset_url" -o "$tmpdir/MapleMono-NF.zip"
			unzip -oq "$tmpdir/MapleMono-NF.zip" -d "$FONT_LINUX_INSTALL_DIR"
			fc-cache -f "$FONT_LINUX_INSTALL_DIR" > /dev/null
			;;
	esac
}

# -------- Socket Firewall Free (no brew formula available) --------

# Socket Firewall Free: scans package installs against Socket's threat feed
# before they hit disk. Distributed only as a Node module or a raw GitHub
# release binary; we use the binary to avoid pulling Node in as a dependency.
SFW_INSTALL_DIR="$HOME/.local/bin"
SFW_BIN="$SFW_INSTALL_DIR/sfw"
SFW_RELEASE_URL_BASE="https://github.com/SocketDev/sfw-free/releases/latest/download"

sfw_asset_name() {
	case "$OS:$ARCH" in
		macos:arm64)   echo "sfw-free-macos-arm64" ;;
		macos:x86_64)  echo "sfw-free-macos-x86_64" ;;
		linux:x86_64)  echo "sfw-free-linux-x86_64" ;;
		linux:aarch64) echo "sfw-free-linux-arm64" ;;
		linux:arm64)   echo "sfw-free-linux-arm64" ;;
		*) return 1 ;;
	esac
}

sfw_installed() {
	# Check the canonical install path rather than $PATH — the script may run
	# before ~/.local/bin is wired in, so command -v sfw can miss it.
	[ -x "$SFW_BIN" ] || command -v sfw > /dev/null 2>&1
}

plan_sfw() {
	local asset
	if ! asset=$(sfw_asset_name); then
		planned_action "Curl installs (no brew formula available)" "do_sfw" "Install Socket Firewall Free (sfw)" "skip: unsupported arch $OS/$ARCH"
		return
	fi
	if sfw_installed; then
		planned_action "Curl installs (no brew formula available)" "do_sfw" "Install Socket Firewall Free (sfw) to $SFW_BIN" "skip: already present"
	else
		planned_action "Curl installs (no brew formula available)" "do_sfw" "Install Socket Firewall Free (sfw) to $SFW_BIN (curl-install from $SFW_RELEASE_URL_BASE/$asset)"
	fi
}

do_sfw() {
	if sfw_installed; then return 0; fi
	local asset
	asset=$(sfw_asset_name) || {
		echo "sfw: unsupported architecture $OS/$ARCH" >&2
		return 1
	}
	mkdir -p "$SFW_INSTALL_DIR"
	curl -fsSL "$SFW_RELEASE_URL_BASE/$asset" -o "$SFW_BIN"
	chmod +x "$SFW_BIN"
	# macOS binaries from GitHub releases aren't notarized; strip the
	# quarantine xattr so Gatekeeper doesn't block first launch.
	if [ "$OS" = "macos" ]; then
		xattr -dr com.apple.quarantine "$SFW_BIN" 2>/dev/null || true
	fi
}

# -------- Oh My Zsh (no brew formula available) --------

OMZ_INSTALL_URL="https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh"

plan_omz() {
	if [ -d "$HOME/.oh-my-zsh" ]; then
		planned_action "Curl installs (no brew formula available)" "do_omz" "Install Oh My Zsh" "skip: $HOME/.oh-my-zsh already present"
	else
		planned_action "Curl installs (no brew formula available)" "do_omz" "Install Oh My Zsh (curl-install from $OMZ_INSTALL_URL)"
	fi
}

do_omz() {
	if [ -d "$HOME/.oh-my-zsh" ]; then return 0; fi
	RUNZSH=no CHSH=no sh -c "$(curl -fsSL "$OMZ_INSTALL_URL")" "" --unattended
}

# -------- Dotfile symlinks --------

SYMLINK_FILES=(.zshrc .zprofile .aliases .functions .gitignore)

sym_fn_name() {
	# Map ".zshrc" -> "do_symlink_zshrc" (bash function names can't start with a dot)
	local n="${1#.}"
	echo "do_symlink_$n"
}

canonicalize_path() {
	# Echo the on-disk-canonical (case-resolved) form of the path.
	# Works on case-insensitive macOS and case-sensitive Linux alike.
	# If the path doesn't exist, echo the input unchanged so plan-phase
	# comparisons for absent dotfiles don't error out.
	local p="$1"
	if [ -e "$p" ] || [ -L "$p" ]; then
		local d b
		d=$(cd "$(dirname "$p")" 2>/dev/null && /bin/pwd -P) || { echo "$p"; return; }
		b=$(basename "$p")
		echo "$d/$b"
	else
		echo "$p"
	fi
}

dotfile_state() {
	# Echoes one of: ok, absent, identical, differing, symlink_other
	local src="$1" dst="$2"
	if [ -L "$dst" ]; then
		if [ "$(canonicalize_path "$(readlink "$dst")")" = "$(canonicalize_path "$src")" ]; then
			echo ok
		else
			echo symlink_other
		fi
	elif [ ! -e "$dst" ]; then
		echo absent
	elif cmp -s "$src" "$dst"; then
		echo identical
	else
		echo differing
	fi
}

plan_symlinks() {
	for name in "${SYMLINK_FILES[@]}"; do
		local src="$REPO_DIR/$name"
		local dst="$HOME/$name"
		local fn
		fn=$(sym_fn_name "$name")
		local state
		state=$(dotfile_state "$src" "$dst")
		case "$state" in
			ok)
				planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "skip: already linked"
				;;
			absent)
				planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "new"
				;;
			identical)
				planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "convert: regular file, identical content"
				;;
			differing)
				if [ "$MIGRATE" -eq 1 ]; then
					planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "migrate: back up $dst then replace"
				else
					planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "skip: local edits present (re-run with --migrate)"
				fi
				;;
			symlink_other)
				if [ "$MIGRATE" -eq 1 ]; then
					planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "migrate: replace symlink currently pointing at $(readlink "$dst")"
				else
					planned_action "Symlinks" "$fn" "ln -sfn $src $dst" "skip: symlink points elsewhere (re-run with --migrate)"
				fi
				;;
		esac
	done
}

do_symlink_one() {
	local name="$1"
	local src="$REPO_DIR/$name"
	local dst="$HOME/$name"
	local state
	state=$(dotfile_state "$src" "$dst")
	case "$state" in
		ok) return 0 ;;
		absent|identical)
			ln -sfn "$src" "$dst"
			;;
		differing|symlink_other)
			if [ "$MIGRATE" -ne 1 ]; then return 0; fi
			if [ -L "$dst" ]; then
				rm "$dst"
			else
				local ts
				ts=$(date +%Y%m%d-%H%M%S)
				mv "$dst" "$dst.bak.$ts"
			fi
			ln -sfn "$src" "$dst"
			;;
	esac
}

do_symlink_zshrc()     { do_symlink_one .zshrc; }
do_symlink_zprofile()  { do_symlink_one .zprofile; }
do_symlink_aliases()   { do_symlink_one .aliases; }
do_symlink_functions() { do_symlink_one .functions; }
do_symlink_gitignore() { do_symlink_one .gitignore; }

# -------- Config --------

GITCONFIG_INCLUDE="$REPO_DIR/.gitconfig"
EXTRA_FILE="$HOME/.extra"
SSH_CONFIG="$HOME/.ssh/config"
SPACESHIP_THEME_LINK="$HOME/.oh-my-zsh/custom/themes/spaceship.zsh-theme"

gitconfig_include_present() {
	# True iff any include.path entry canonicalizes to the same path as
	# $GITCONFIG_INCLUDE. Plain string compare (e.g. grep -qxF) misses
	# entries that differ only in case on case-insensitive filesystems.
	local target_canon existing
	target_canon=$(canonicalize_path "$GITCONFIG_INCLUDE")
	while IFS= read -r existing; do
		[ -z "$existing" ] && continue
		if [ "$(canonicalize_path "$existing")" = "$target_canon" ]; then
			return 0
		fi
	done < <(git config --global --get-all include.path 2>/dev/null || true)
	return 1
}

plan_gitconfig_include() {
	if gitconfig_include_present; then
		planned_action "Config" "do_gitconfig_include" "git config --global --add include.path $GITCONFIG_INCLUDE" "skip: already included"
	else
		planned_action "Config" "do_gitconfig_include" "git config --global --add include.path $GITCONFIG_INCLUDE"
	fi
}

do_gitconfig_include() {
	if gitconfig_include_present; then
		return 0
	fi
	git config --global --add include.path "$GITCONFIG_INCLUDE"
}

plan_extra_file() {
	# Only relevant on macOS (the Secretive SSH agent socket is macOS-specific).
	if [ "$OS" != "macos" ]; then return 0; fi
	if [ -f "$EXTRA_FILE" ]; then
		planned_action "Config" "do_extra_file" "Write $EXTRA_FILE with SSH_AUTH_SOCK + PATH=~/.local/bin" "skip: $EXTRA_FILE already exists"
	else
		planned_action "Config" "do_extra_file" "Write $EXTRA_FILE with SSH_AUTH_SOCK + PATH=~/.local/bin" "new"
	fi
}

do_extra_file() {
	[ "$OS" = "macos" ] || return 0
	[ -f "$EXTRA_FILE" ] && return 0
	cat > "$EXTRA_FILE" <<'EOF'
# Secretive Agent
export SSH_AUTH_SOCK="$HOME/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh"
export PATH="$HOME/.local/bin:$PATH"
EOF
}

plan_ssh_config() {
	# Only relevant on macOS: both the Secretive socket and the key exchange
	# order being overridden are macOS-specific.
	[ "$OS" = "macos" ] || return 0
	local desc="Write $SSH_CONFIG with Secretive IdentityAgent + post-quantum KexAlgorithms"
	if [ ! -e "$SSH_CONFIG" ] && [ ! -L "$SSH_CONFIG" ]; then
		planned_action "Config" "do_ssh_config" "$desc" "new"
	elif grep -qi '^[[:space:]]*KexAlgorithms[[:space:]=].*mlkem' "$SSH_CONFIG" 2>/dev/null; then
		planned_action "Config" "do_ssh_config" "$desc" "skip: already present"
	else
		planned_action "Config" "do_ssh_config" "$desc" "skip: $SSH_CONFIG exists without ML-KEM KexAlgorithms, add it by hand"
	fi
}

do_ssh_config() {
	[ "$OS" = "macos" ] || return 0
	if [ -e "$SSH_CONFIG" ] || [ -L "$SSH_CONFIG" ]; then return 0; fi
	# Apple's /etc/ssh/crypto.conf puts ecdh-sha2-nistp256 first, which beats
	# OpenSSH's post-quantum default. The user config is read first and wins;
	# ^ prepends, so hosts without ML-KEM still fall back.
	(umask 077 && mkdir -p "$(dirname "$SSH_CONFIG")" && cat > "$SSH_CONFIG") <<'EOF'
Host *
	IdentityAgent ~/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh
	KexAlgorithms ^mlkem768x25519-sha256
EOF
}

plan_spaceship_theme_link() {
	local target
	target="$(brew_prefix)/opt/spaceship/spaceship.zsh-theme"
	if [ -L "$SPACESHIP_THEME_LINK" ] && [ "$(canonicalize_path "$(readlink "$SPACESHIP_THEME_LINK")")" = "$(canonicalize_path "$target")" ]; then
		planned_action "Symlinks" "do_spaceship_theme_link" "ln -sfn $target $SPACESHIP_THEME_LINK" "skip: already linked"
	else
		planned_action "Symlinks" "do_spaceship_theme_link" "ln -sfn $target $SPACESHIP_THEME_LINK"
	fi
}

do_spaceship_theme_link() {
	local target
	target="$(brew_prefix)/opt/spaceship/spaceship.zsh-theme"
	mkdir -p "$(dirname "$SPACESHIP_THEME_LINK")"
	ln -sfn "$target" "$SPACESHIP_THEME_LINK"
}

plan_linux_brew_shellenv() {
	# Target .zshenv (not .zprofile) so brew is on PATH for non-login zsh too
	# (tmux panes, nested shells). .zprofile only fires for login shells.
	[ "$OS" = "linux" ] || return 0
	if [ -f "$HOME/.zshenv" ] && grep -q 'brew shellenv' "$HOME/.zshenv"; then
		planned_action "Config" "do_linux_brew_shellenv" "Append brew shellenv to ~/.zshenv" "skip: already present"
	else
		planned_action "Config" "do_linux_brew_shellenv" "Append 'eval \"\$($(brew_prefix)/bin/brew shellenv)\"' to ~/.zshenv"
	fi
}

do_linux_brew_shellenv() {
	[ "$OS" = "linux" ] || return 0
	if [ -f "$HOME/.zshenv" ] && grep -q 'brew shellenv' "$HOME/.zshenv"; then return 0; fi
	echo "eval \"\$($(brew_prefix)/bin/brew shellenv)\"" >> "$HOME/.zshenv"
}

# -------- Linux prereqs --------

LINUX_APT_PACKAGES=(curl git build-essential procps file zsh unzip fontconfig)

apt_package_installed() {
	dpkg -s "$1" > /dev/null 2>&1
}

plan_linux_prereqs() {
	[ "$OS" = "linux" ] || return 0
	local missing=()
	for p in "${LINUX_APT_PACKAGES[@]}"; do
		if ! apt_package_installed "$p"; then
			missing+=("$p")
		fi
	done
	if [ "${#missing[@]}" -eq 0 ]; then
		planned_action "Packages" "do_linux_prereqs" "sudo apt-get install ${LINUX_APT_PACKAGES[*]}" "skip: all present"
	else
		planned_action "Packages" "do_linux_prereqs" "sudo apt-get install ${missing[*]}"
	fi
}

do_linux_prereqs() {
	[ "$OS" = "linux" ] || return 0
	local missing=()
	for p in "${LINUX_APT_PACKAGES[@]}"; do
		if ! apt_package_installed "$p"; then
			missing+=("$p")
		fi
	done
	if [ "${#missing[@]}" -eq 0 ]; then return 0; fi
	sudo apt-get update
	sudo apt-get install -y "${missing[@]}"
}

# -------- Linuxbrew prefix --------

LINUXBREW_PREFIX_PARENT="/home/linuxbrew"
LINUXBREW_PREFIX="/home/linuxbrew/.linuxbrew"

plan_linuxbrew_prefix() {
	# Unlike on macOS, the Linux brew installer does not sudo to create its
	# prefix — it expects /home/linuxbrew/.linuxbrew to already exist and be
	# user-writable, otherwise it aborts with "Insufficient permissions".
	[ "$OS" = "linux" ] || return 0
	if command -v brew > /dev/null 2>&1; then
		planned_action "Packages" "do_linuxbrew_prefix" "Prepare $LINUXBREW_PREFIX for Homebrew" "skip: brew already installed"
		return
	fi
	if [ -d "$LINUXBREW_PREFIX" ] && [ -O "$LINUXBREW_PREFIX_PARENT" ]; then
		planned_action "Packages" "do_linuxbrew_prefix" "Prepare $LINUXBREW_PREFIX for Homebrew" "skip: $LINUXBREW_PREFIX_PARENT already owned by $(id -un)"
		return
	fi
	planned_action "Packages" "do_linuxbrew_prefix" "sudo mkdir -p $LINUXBREW_PREFIX && sudo chown -R $(id -un):$(id -gn) $LINUXBREW_PREFIX_PARENT"
}

do_linuxbrew_prefix() {
	[ "$OS" = "linux" ] || return 0
	if command -v brew > /dev/null 2>&1; then return 0; fi
	if [ -d "$LINUXBREW_PREFIX" ] && [ -O "$LINUXBREW_PREFIX_PARENT" ]; then return 0; fi
	sudo mkdir -p "$LINUXBREW_PREFIX"
	sudo chown -R "$(id -un):$(id -gn)" "$LINUXBREW_PREFIX_PARENT"
}

# -------- Post-install hint --------

print_chsh_hint() {
	# Login shell already zsh? Match any path (/usr/bin/zsh, /bin/zsh, brew's).
	# Comparing $SHELL to `command -v zsh` is fragile because post-install PATH
	# may resolve to brew's zsh while the actual login shell is /usr/bin/zsh.
	case "${SHELL:-}" in
		*/zsh) return 0 ;;
	esac
	local zsh_path
	zsh_path=$(command -v zsh || true)
	[ -n "$zsh_path" ] || return 0
	echo
	echo "To finish setup, change your login shell to zsh:"
	echo "  chsh -s \"$zsh_path\""
}

# -------- Plan registration (filled in by subsequent tasks) --------

register_plan() {
	plan_linux_prereqs       # must come before plan_homebrew on Linux
	plan_linuxbrew_prefix    # must come between plan_linux_prereqs (sudo) and plan_homebrew (needs the prefix)
	plan_homebrew
	plan_zsh
	plan_spaceship
	plan_tfenv
	plan_font
	plan_sfw
	plan_omz
	plan_symlinks
	plan_spaceship_theme_link
	plan_gitconfig_include
	plan_extra_file
	plan_ssh_config
	plan_linux_brew_shellenv
}

# -------- Main --------

main() {
	register_plan
	render_plan
	if [ "$DRY_RUN" -eq 1 ]; then
		exit 0
	fi
	if [ "${#PLANNED_ACTIONS[@]}" -eq 0 ]; then
		echo "Nothing to do."
		exit 0
	fi
	prompt_or_proceed
	execute_plan
	echo
	echo "Done."
	print_chsh_hint
}

main "$@"
