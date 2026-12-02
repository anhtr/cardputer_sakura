#!/usr/bin/env bash
# Sets up a WSL Ubuntu (or any Debian/Ubuntu) machine to build and check this
# repo the way CI does. Safe to run again. See docs/DEV_SETUP.md.
#
#   tools/setup_wsl.sh
#
# Asks for your sudo password once (apt). Installs: a C/C++ compiler, uv,
# Python 3.12 and PlatformIO (through uv), and the GitHub CLI.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== apt packages (compiler, git, curl)"
sudo apt-get update -qq
sudo apt-get install -y -qq build-essential git curl unzip ca-certificates

echo "== GitHub CLI"
if ! command -v gh >/dev/null; then
  sudo install -d -m 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    | sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  sudo chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | sudo tee /etc/apt/sources.list.d/github-cli.list >/dev/null
  sudo apt-get update -qq
  sudo apt-get install -y -qq gh
fi

echo "== uv, Python 3.12, PlatformIO (CI uses Python 3.12 and the latest PlatformIO)"
if ! command -v uv >/dev/null && [ ! -x "$HOME/.local/bin/uv" ]; then
  curl -LsSf https://astral.sh/uv/install.sh | sh
fi
export PATH="$HOME/.local/bin:$PATH"
uv python install 3.12
uv tool install --python 3.12 --upgrade platformio

echo "== launcher submodule"
git submodule update --init --recursive

# Reuse the Windows GitHub login when running under WSL.
gcm="/mnt/c/Program Files/Git/mingw64/bin/git-credential-manager.exe"
if [ -x "$gcm" ] && [ -z "$(git config --global credential.helper || true)" ]; then
  echo "== git: using Git Credential Manager from Windows"
  git config --global credential.helper "$gcm"
fi

echo "== compile_commands.json for clangd (downloads the ESP32 toolchain once)"
pio run -d firmware -e cardputer -t compiledb

echo
echo "Done. Open a new shell (for PATH), then:"
echo "  gh auth status || gh auth login"
echo "  code .          # VS Code through the WSL extension"
