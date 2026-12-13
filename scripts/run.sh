#!/usr/bin/env bash
# Runs scripts/easm.py for one discovery group. The module's terraform_data calls this through
# local-exec with the group's settings in EASM_* environment variables (see main.tf and easm.py).
#
# EASM_RUNNER picks how Python is found:
#
#   uv      The default. uv runs easm.py against its committed lock, easm.py.lock, so every package
#           is installed at the locked version and checked against its recorded hash. The pinned uv
#           is used from PATH when it is there, otherwise downloaded once into a cache folder and
#           checked against the checksum below, because hosted HCP Terraform workers have no package
#           manager. uv brings its own Python when the machine has none at 3.10 or later.
#   python  Runs easm.py with EASM_PYTHON (default python3), which must already have the packages
#           pinned at the top of easm.py: for agent images built with them, or no internet access.
#
# EASM_UV_DIR overrides the cache folder for the downloaded uv.
set -euo pipefail
shopt -s inherit_errexit 2>/dev/null || true # bash 4.4+; macOS ships bash 3.2

UV_VERSION="0.13.13"

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log() { printf 'defender-easm: %s\n' "$*" >&2; }

# The uv release build for this machine. Linux takes the static musl build, which runs on any libc.
uv_target() {
  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  case "${arch}" in
    x86_64 | amd64) arch="x86_64" ;;
    aarch64 | arm64) arch="aarch64" ;;
    *) log "error: no pinned uv build for the ${arch} architecture; use EASM_RUNNER=python" && return 1 ;;
  esac
  case "${os}" in
    Linux) printf '%s-unknown-linux-musl\n' "${arch}" ;;
    Darwin) printf '%s-apple-darwin\n' "${arch}" ;;
    *) log "error: no pinned uv build for ${os}; use EASM_RUNNER=python" && return 1 ;;
  esac
}

# SHA-256 of each uv ${UV_VERSION} archive, as published with the release on GitHub. Bump these
# together with UV_VERSION, and regenerate easm.py.lock with the new uv (just lock).
uv_sha256() {
  case "$1" in
    x86_64-unknown-linux-musl) printf '926d1122d4033fc7ff0d710d65430d98fdb2fad1fd527ee7fb78ad244910a271\n' ;;
    aarch64-unknown-linux-musl) printf 'f6eab0649a3544e687ef5ecacac27130054fbbb53251f9bc97302bd10cd95fbe\n' ;;
    x86_64-apple-darwin) printf '3d03adbdd9f943190a6cc21042396d084f5389a2f2fdeea947616ed8f39d90f5\n' ;;
    aarch64-apple-darwin) printf '9e859ab62a9ad9a37ad8f33bb6982fd1529f1d6cd166355b77eb30fec703a5e5\n' ;;
    *) return 1 ;;
  esac
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

download() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$2" "$1"
  else
    log "error: neither curl nor wget is available to download uv; use EASM_RUNNER=python"
    return 1
  fi
}

cache_root() {
  if [[ -n "${EASM_UV_DIR:-}" ]]; then
    printf '%s\n' "${EASM_UV_DIR}"
  elif [[ -n "${XDG_CACHE_HOME:-}" ]]; then
    printf '%s/libre-devops-defender-easm\n' "${XDG_CACHE_HOME}"
  elif [[ -n "${HOME:-}" ]]; then
    printf '%s/.cache/libre-devops-defender-easm\n' "${HOME}"
  else
    printf '%s/libre-devops-defender-easm\n' "${TMPDIR:-/tmp}"
  fi
}

# Prints the path of a uv at exactly UV_VERSION, downloading and verifying it when needed. Runs in
# a command substitution, so the EXIT trap clears the download folder whether this succeeds or not.
ensure_uv() {
  if command -v uv >/dev/null 2>&1 && [[ "$(uv --version | awk '{print $2}')" == "${UV_VERSION}" ]]; then
    command -v uv
    return 0
  fi

  local dir bin target expected actual
  dir="$(cache_root)/uv-${UV_VERSION}"
  bin="${dir}/uv"
  if [[ -x "${bin}" ]]; then
    printf '%s\n' "${bin}"
    return 0
  fi

  target="$(uv_target)"
  expected="$(uv_sha256 "${target}")"
  mkdir -p "${dir}"
  download_dir="$(mktemp -d "${dir}/.download.XXXXXX")"
  trap 'rm -rf "${download_dir}"' EXIT

  log "downloading uv ${UV_VERSION} (${target})"
  download "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${target}.tar.gz" "${download_dir}/uv.tar.gz"
  actual="$(sha256_of "${download_dir}/uv.tar.gz")"
  if [[ "${actual}" != "${expected}" ]]; then
    log "error: uv ${UV_VERSION} (${target}) checksum mismatch: expected ${expected}, got ${actual}"
    return 1
  fi
  tar -xzf "${download_dir}/uv.tar.gz" -C "${download_dir}"
  # A rename in the same folder is atomic, so groups running in parallel never see half a file.
  mv -f "${download_dir}/uv-${target}/uv" "${bin}"
  printf '%s\n' "${bin}"
}

case "${EASM_RUNNER:-uv}" in
  uv)
    uv="$(ensure_uv)"
    export UV_NO_PROGRESS=1
    exec "${uv}" run --quiet --no-config --locked --script "${here}/easm.py"
    ;;
  python)
    exec "${EASM_PYTHON:-python3}" -I "${here}/easm.py"
    ;;
  *)
    log "error: EASM_RUNNER must be uv or python, not '${EASM_RUNNER}'"
    exit 2
    ;;
esac
