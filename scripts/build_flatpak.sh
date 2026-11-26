#!/usr/bin/env bash

set -euo pipefail

usage() {
    cat <<'EOF'
Usage:
  scripts/build_flatpak.sh [VERSION] [APP_NAME] [RTYPE]

Examples:
  scripts/build_flatpak.sh
  scripts/build_flatpak.sh 7.0.0.0 CrealityPrint Beta

Environment overrides:
  BUILD_JOBS          Build parallelism. Default: all available cores
  FLATPAK_STATE_DIR   Persistent flatpak-builder state dir. Default: build/flatpak/state
EOF
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

if [[ "$(uname -s)" != "Linux" ]]; then
    echo "ERROR: scripts/build_flatpak.sh must be run on Linux" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

# Determine defaults from version.inc and git tag if not provided
DEFAULT_VERSION=$(grep -E 'set\(CREALITYPRINT_VERSION\s+"' "${ROOT_DIR}/version.inc" 2>/dev/null | sed -E 's/.*"([^"]+)".*/\1/' || echo "7.3.0.0")
if git -C "${ROOT_DIR}" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    TAG_NAME="$(git -C "${ROOT_DIR}" describe --tags --abbrev=0 2>/dev/null || true)"
    if [[ -n "${TAG_NAME}" ]]; then
        TAG_CLEAN="${TAG_NAME#v}"
        DEFAULT_VERSION="${TAG_CLEAN}.0"
    fi
fi
DEFAULT_APP_NAME=$(grep -E 'set\(SLIC3R_APP_NAME\s+"' "${ROOT_DIR}/version.inc" 2>/dev/null | sed -E 's/.*"([^"]+)".*/\1/' || echo "CrealityPrint")
DEFAULT_RTYPE=$(grep -E 'set\(PROJECT_VERSION_EXTRA\s+"' "${ROOT_DIR}/version.inc" 2>/dev/null | sed -E 's/.*"([^"]+)".*/\1/' || echo "Beta")

VERSION="${1:-${DEFAULT_VERSION}}"
APP_NAME="${2:-${DEFAULT_APP_NAME}}"
RTYPE="${3:-${DEFAULT_RTYPE}}"

ARCH="$(uname -m)"
BUILD_JOBS="${BUILD_JOBS:-$(nproc --all 2>/dev/null || echo 4)}"
APP_ID="io.github.crealityofficial.CrealityPrint"
SOURCE_MANIFEST="flatpak/${APP_ID}.yml"
BUILD_ROOT="build/flatpak"
FLATPAK_BUILD_DIR="${BUILD_ROOT}/builder"
FLATPAK_REPO_DIR="${BUILD_ROOT}/repo"
FLATPAK_STATE_DIR="${FLATPAK_STATE_DIR:-${BUILD_ROOT}/state}"
GENERATED_MANIFEST="flatpak/${APP_ID}.generated.yml"
BUNDLE_NAME="${APP_NAME}-V${VERSION}-${ARCH}-${RTYPE}.flatpak"
BUNDLE_PATH="build/${BUNDLE_NAME}"

echo "=================================================="
echo " Building Flatpak: ${APP_NAME} ${VERSION} (${ARCH})"
echo "=================================================="

# Check build tools
MISSING_TOOLS=()
for tool in flatpak flatpak-builder python3 git; do
    if ! command -v "${tool}" >/dev/null 2>&1; then
        MISSING_TOOLS+=("${tool}")
    fi
done

if [ ${#MISSING_TOOLS[@]} -gt 0 ]; then
    echo "Error: Missing required build tools: ${MISSING_TOOLS[*]}" >&2
    echo "Please install them using your package manager:" >&2
    if command -v dnf >/dev/null 2>&1; then
        echo "  sudo dnf install -y flatpak flatpak-builder git python3" >&2
    elif command -v apt-get >/dev/null 2>&1; then
        echo "  sudo apt-get install -y flatpak flatpak-builder git python3" >&2
    elif command -v pacman >/dev/null 2>&1; then
        echo "  sudo pacman -S flatpak flatpak-builder git python3" >&2
    fi
    exit 1
fi

# Ensure Flathub is configured
if ! flatpak remotes 2>/dev/null | grep -q 'flathub'; then
    echo "Adding Flathub remote..."
    flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo || true
fi

# Check required Flatpak runtimes
GNOME_PLATFORM="org.gnome.Platform//50"
GNOME_SDK="org.gnome.Sdk//50"
LLVM_SDK="org.freedesktop.Sdk.Extension.llvm21"

MISSING_RUNTIMES=()
if ! flatpak list --runtime --columns=application,branch,arch 2>/dev/null | grep -q "org.gnome.Platform[[:space:]]\+50[[:space:]]\+${ARCH}"; then
    MISSING_RUNTIMES+=("${GNOME_PLATFORM}")
fi
if ! flatpak list --runtime --columns=application,branch,arch 2>/dev/null | grep -q "org.gnome.Sdk[[:space:]]\+50[[:space:]]\+${ARCH}"; then
    MISSING_RUNTIMES+=("${GNOME_SDK}")
fi
if ! flatpak list --runtime --columns=application,arch 2>/dev/null | grep -q "org.freedesktop.Sdk.Extension.llvm21[[:space:]]\+${ARCH}"; then
    MISSING_RUNTIMES+=("${LLVM_SDK}")
fi

if [ ${#MISSING_RUNTIMES[@]} -gt 0 ]; then
    echo "Required Flatpak runtimes missing: ${MISSING_RUNTIMES[*]}"
    echo "Installing missing runtimes from Flathub..."
    flatpak install -y flathub "${MISSING_RUNTIMES[@]}" || {
        echo "Error: Failed to install required Flatpak runtimes." >&2
        echo "Run manually: flatpak install -y flathub ${MISSING_RUNTIMES[*]}" >&2
        exit 1
    }
fi

export FLATPAK_BUILDER_N_JOBS="${BUILD_JOBS}"
export CMAKE_BUILD_PARALLEL_LEVEL="${BUILD_JOBS}"

mkdir -p "${BUILD_ROOT}" "${FLATPAK_REPO_DIR}" "${FLATPAK_STATE_DIR}" build
rm -rf "${FLATPAK_BUILD_DIR}"

# Generate updated manifest with targeted version
cp "${SOURCE_MANIFEST}" "${GENERATED_MANIFEST}"
python3 - "${GENERATED_MANIFEST}" "${VERSION}" "${RTYPE}" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
version = sys.argv[2]
rtype = sys.argv[3]
text = path.read_text()
text = re.sub(r"-DCREALITYPRINT_VERSION=[^ \\\n]+", f"-DCREALITYPRINT_VERSION={version}", text)
text = re.sub(r"-DPROJECT_VERSION_EXTRA=[^ \\\n]+", f"-DPROJECT_VERSION_EXTRA={rtype}", text)
path.write_text(text)
PY

# Update release version in AppStream metainfo
METAINFO="flatpak/${APP_ID}.metainfo.xml"
if [[ -f "${METAINFO}" ]]; then
    python3 - "${METAINFO}" "${VERSION}" <<'PY'
from datetime import date
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
version = sys.argv[2]
today = date.today().isoformat()
text = path.read_text()
text = re.sub(r'<release version="[^"]*" date="[^"]*"', f'<release version="{version}" date="{today}"', text)
path.write_text(text)
PY
fi

echo "Building Flatpak using flatpak-builder (jobs: ${BUILD_JOBS})..."
flatpak-builder \
    --force-clean \
    --ccache \
    --state-dir="${FLATPAK_STATE_DIR}" \
    --arch="${ARCH}" \
    --install-deps-from=flathub \
    --repo="${FLATPAK_REPO_DIR}" \
    "${FLATPAK_BUILD_DIR}" \
    "${GENERATED_MANIFEST}"

rm -f "${BUNDLE_PATH}"
echo "Creating standalone Flatpak bundle: ${BUNDLE_PATH}..."
flatpak build-bundle \
    --arch="${ARCH}" \
    "${FLATPAK_REPO_DIR}" \
    "${BUNDLE_PATH}" \
    "${APP_ID}"

# Create convenience symlink for install script
mkdir -p flatpak
ln -sf "../${BUNDLE_PATH}" "flatpak/CrealityPrint-Linux-flatpak_${VERSION}_${ARCH}.flatpak" 2>/dev/null || true

echo
echo "=================================================="
echo " Flatpak bundle created successfully:"
echo " ${BUNDLE_PATH}"
echo " To install:"
echo "   ./flatpak/install-crealityprint-flatpak.sh ${BUNDLE_PATH}"
echo "   or: flatpak install --user -y ${BUNDLE_PATH}"
echo "=================================================="
