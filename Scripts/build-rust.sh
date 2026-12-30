#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CRATE_DIR="${ROOT_DIR}/Rust/filo-disk-rs"

if ! command -v cargo >/dev/null 2>&1; then
  if [[ -x "${HOME}/.cargo/bin/cargo" ]]; then
    export PATH="${HOME}/.cargo/bin:${PATH}"
  else
    echo "Error: cargo (Rust toolchain) not found. Install via https://rustup.rs" >&2
    exit 1
  fi
fi

echo "==> Building Rust disk analysis core (filo-disk-rs, release)..."
cargo build --release --manifest-path "${CRATE_DIR}/Cargo.toml"

if [[ "${1:-}" == "--test" ]]; then
  echo "==> Running Rust disk analysis unit tests..."
  cargo test --manifest-path "${CRATE_DIR}/Cargo.toml"
fi
