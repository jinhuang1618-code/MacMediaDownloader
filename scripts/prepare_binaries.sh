#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BIN_DIR="${ROOT_DIR}/Resources/bin"

mkdir -p "${BIN_DIR}"

echo "Downloading standalone yt-dlp_macos..."
curl -fSL "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos" -o "${BIN_DIR}/yt-dlp"
chmod +x "${BIN_DIR}/yt-dlp"

echo "Bundling standalone ffmpeg from Homebrew..."
python3 "${ROOT_DIR}/scripts/bundle_ffmpeg.py" "/opt/homebrew/bin/ffmpeg" "${BIN_DIR}"

echo "Done. Binaries ready in ${BIN_DIR}"
