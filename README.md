# dotfiles

Shell defaults to auto-configure on new systems.

## Requirements

- macOS (Apple Silicon or Intel) or Debian/Ubuntu Linux
- `sudo` on Linux (used only for `apt-get install` of bootstrap dependencies + zsh)

## Install

```bash
git clone https://codeberg.org/lucascantor/dotfiles.git ~/repos/dotfiles
cd ~/repos/dotfiles
./install.sh --dry-run    # preview the plan
./install.sh              # run it (prompts before making changes)
```

### Flags

- `--dry-run` — print the planned actions and exit without making changes
- `--yes` — skip the "Proceed? [y/N]" confirmation prompt
- `--migrate` — replace pre-existing manual installs (e.g. `~/.tfenv` git clone → Homebrew tfenv) and back up + replace stale plain-file copies of dotfiles in `$HOME`

`install.sh` is idempotent — re-run it after pulling updates to pick them up. It:

- bootstraps **Homebrew** if absent (and Linux build deps via `apt-get`)
- installs **zsh** (via apt on Linux; uses system zsh on macOS), **Oh My Zsh** (official curl install — no Homebrew formula), **Spaceship prompt** (`brew install spaceship`), **tfenv** (`brew install tfenv`), and the **Maple Mono NF** font (Homebrew cask on macOS; GitHub release on Linux)
- installs **[Socket Firewall Free](https://docs.socket.dev/docs/socket-firewall-free)** (`sfw`) into `~/.local/bin` from its GitHub release, and `.aliases` wraps `npm`, `yarn`, `pnpm`, `pip`, `uv`, and `cargo` to invoke it — so interactive package installs are scanned against Socket's threat feed before they hit disk
- symlinks `.zshrc`, `.zprofile`, `.aliases`, `.functions`, and `.gitignore` from this repo into `$HOME`
- layers this repo's `.gitconfig` into `~/.gitconfig` via git's `[include]` directive, so any existing identity or signing config is preserved
- skips `.bashrc` so any local PATH additions there are preserved (the repo's `.bashrc` is a safe zsh-handoff trampoline you can opt into manually if `chsh` is unavailable)

Once it finishes, change your login shell to zsh:

```bash
chsh -s "$(command -v zsh)"
```

### Machine-specific config

For PATH additions or other settings that shouldn't live in this repo, drop them in:

- `~/.path` — `PATH` additions
- `~/.extra` — anything else you don't want to commit (on macOS, the installer seeds this with a Secretive SSH agent socket export and `~/.local/bin` on `PATH`; it will never overwrite an existing `~/.extra`)

Both are sourced by `.zshrc` if present.

On macOS, the installer also seeds `~/.ssh/config` with the Secretive agent socket and post-quantum key exchange. It will never overwrite an existing one.

## Contributing Workflow

See this repo's contributing workflow [here](./CONTRIBUTING.md).

## License

See this repo's license [here](./LICENSE).
