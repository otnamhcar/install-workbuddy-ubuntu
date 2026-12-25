# Install WorkBuddy AI on Ubuntu

Guides for installing the **international** WorkBuddy AI build ([workbuddy.ai](https://www.workbuddy.ai/)) on Ubuntu (x86_64).

| Language | File |
| --- | --- |
| English | [tutorial-install-workbuddy-ubuntu-en.md](./tutorial-install-workbuddy-ubuntu-en.md) |
| Bahasa Indonesia | [tutorial-install-workbuddy-ubuntu-id.md](./tutorial-install-workbuddy-ubuntu-id.md) |

Covers download, `.deb` install, Electron path-with-space fix, dock icon (`StartupWMClass`), the `install-workbuddy.sh` fresh installer, the `update-workbuddy` updater, and troubleshooting.

> Use the international package `workbuddyai` (`workbuddy.ai`), not the China package `workbuddy` (`workbuddy.cn`).

## Fresh Installer (`scripts/install-workbuddy.sh`)

For a fresh installation on Ubuntu or Linux Mint (`amd64`), you can follow the manual guides above or run the self-contained installer script [scripts/install-workbuddy.sh](./scripts/install-workbuddy.sh):

```bash
# Download first (recommended over `curl | bash` so prompts/sudo can read stdin)
curl -fsSL https://raw.githubusercontent.com/otnamhcar/install-workbuddy-ubuntu/docs/initial-guides/scripts/install-workbuddy.sh \
  -o /tmp/install-workbuddy.sh
chmod +x /tmp/install-workbuddy.sh

# Preview checks & planned steps (read-only, no .deb download, no sudo)
/tmp/install-workbuddy.sh --dry-run

# Run fresh install (asks for confirmation before downloading & installing)
/tmp/install-workbuddy.sh
```

If cloning the repository, you can also pass `--install-updater` to install `update-workbuddy` to `~/.local/bin/update-workbuddy` after installation:

```bash
./scripts/install-workbuddy.sh --install-updater
```

If `workbuddyai` is already installed, the installer exits safely and points you to `update-workbuddy`.

## Updater (`update-workbuddy`)

The repository includes a user-level updater at [scripts/update-workbuddy.sh](./scripts/update-workbuddy.sh).

Already installed WorkBuddy AI using the previous guide? You can adopt `update-workbuddy` directly without reinstalling WorkBuddy AI — your existing setup and `~/.workbuddy-ai` data remain untouched.

Install it for your user (no system-wide installation required):

```bash
# Option A: from a cloned repo
mkdir -p ~/.local/bin
install -m 755 scripts/update-workbuddy.sh ~/.local/bin/update-workbuddy

# Option B: download just the script
mkdir -p ~/.local/bin
curl -fsSL https://raw.githubusercontent.com/otnamhcar/install-workbuddy-ubuntu/docs/initial-guides/scripts/update-workbuddy.sh \
  -o ~/.local/bin/update-workbuddy
chmod 755 ~/.local/bin/update-workbuddy
```

If you already have a custom `~/.local/bin/update-workbuddy`, back it up first (`cp ~/.local/bin/update-workbuddy ~/.local/bin/update-workbuddy.bak`).

If `~/.local/bin` is not yet on your `PATH`, add it to `~/.bashrc`:

```bash
export PATH="$HOME/.local/bin:$PATH"
```

Verify safely (read-only):

```bash
update-workbuddy --check
update-workbuddy --dry-run
```

| Command | Description |
| --- | --- |
| `update-workbuddy` | Check and install a newer version after confirmation |
| `update-workbuddy --check` | Check available updates without modifying the system |
| `update-workbuddy --force` | Reinstall the available version after confirmation |
| `update-workbuddy --version` | Display the installed `workbuddyai` version |
| `update-workbuddy --dry-run` | Show planned operations without downloading `.deb` or modifying system state |
| `update-workbuddy --help` | Display usage information |

See the English and Indonesian guides above for dependencies, safety mechanisms, known limitations, troubleshooting, recovery, and uninstallation of the updater.

## Compatibility

| Target | Status |
| --- | --- |
| Linux Mint 21.3 (Ubuntu 22.04 `jammy` base, x86_64) | Tested for read-only discovery (`--check`, `--dry-run`, `--version`) and mocked test suite; live privileged upgrade not yet tested |
| Ubuntu 26.04 LTS (x86_64) | Upstream install guide verified; updater live privileged upgrade theoretical / not yet tested |
| Ubuntu 22.04, 24.04; Linux Mint 21.x, 22.x (x86_64) | Theoretical compatibility (live privileged upgrade not yet tested in a disposable VM) |

## Attribution & Changelog

- Original installation guides forked from [pahmi-mf/install-workbuddy-ubuntu](https://github.com/pahmi-mf/install-workbuddy-ubuntu).
- See [CHANGELOG.md](./CHANGELOG.md) for notable changes.
