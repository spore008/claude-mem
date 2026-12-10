
#!/usr/bin/env bash

set -Eeuo pipefail

echo "======================================"
echo "claude-mem RHEL 8.10 build"
echo "======================================"

# ------------------------------------------------
# 1. Install dependencies
# ------------------------------------------------

dnf install -y \
    ca-certificates \
    curl \
    tar \
    xz \
    unzip \
    gzip \
    git \
    python3 \
    python3.11 \
    python3.11-devel \
    make \
    gcc \
    gcc-c++ \
    pkgconf \
    perl \
    which \
    findutils \
    diffutils \
    file \
    binutils \
    openssl-devel \
    zlib-devel \
    clang \
    clang-devel \
    clang-libs \
    llvm \
    llvm-devel

dnf clean all

# Use Python 3.11 for node-gyp
export PYTHON=/usr/bin/python3.11
export npm_config_python=/usr/bin/python3.11

# Verify Python version
"$PYTHON" --version

# Verify node-gyp Python selection
echo "node-gyp Python: $npm_config_python"

# ------------------------------------------------
# 2. Check OS
# ------------------------------------------------

cat /etc/redhat-release
uname -m
ldd --version

# ------------------------------------------------
# 3. Install Node.js
# ------------------------------------------------

NODE_VERSION="${NODE_VERSION:-22.22.0}"

curl -fL \
    "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
    -o /tmp/node.tar.xz

mkdir -p /opt/node

tar -xJf /tmp/node.tar.xz \
    --strip-components=1 \
    -C /opt/node

export PATH="/opt/node/bin:$PATH"

node --version
npm --version

# ------------------------------------------------
# 4. Install Bun
# ------------------------------------------------

BUN_VERSION="${BUN_VERSION:-1.2.16}"

curl -fL \
    "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-x64-baseline.zip" \
    -o /tmp/bun.zip

mkdir -p /tmp/bun

unzip -q /tmp/bun.zip -d /tmp/bun

mkdir -p /opt/bun/bin

find /tmp/bun -type f -name bun \
    -exec cp {} /opt/bun/bin/bun \;

chmod +x /opt/bun/bin/bun

export PATH="/opt/bun/bin:$PATH"

bun --version

# ------------------------------------------------
# 5. Install Rust
# ------------------------------------------------

curl --proto '=https' --tlsv1.2 -sSf \
    https://sh.rustup.rs \
    -o /tmp/rustup-init.sh

sh /tmp/rustup-init.sh \
    -y \
    --profile minimal \
    --default-toolchain stable

source "$HOME/.cargo/env"

rustc --version
cargo --version

# ------------------------------------------------
# 6. Locate libclang
# ------------------------------------------------

LIBCLANG_SO=$(find /usr/lib64 /usr/lib \
    \( -name 'libclang.so' -o -name 'libclang.so.*' \) \
    -print -quit 2>/dev/null || true)

if [[ -z "$LIBCLANG_SO" ]]; then
    echo "ERROR: libclang not found"
    exit 1
fi

export LIBCLANG_PATH="$(dirname "$LIBCLANG_SO")"

echo "LIBCLANG_PATH=$LIBCLANG_PATH"

# ------------------------------------------------
# 7. Build tree-sitter
# ------------------------------------------------

TREE_SITTER_VERSION="${TREE_SITTER_VERSION:-0.26.8}"

cargo install \
    --locked \
    --version "$TREE_SITTER_VERSION" \
    tree-sitter-cli

"$HOME/.cargo/bin/tree-sitter" --version

# ------------------------------------------------
# 8. Create npx wrapper
# ------------------------------------------------

mkdir -p /tmp/rhel8-build-bin

cat > /tmp/rhel8-build-bin/npx <<'NPX_EOF'
#!/usr/bin/env bash

set -e

USE_TREE_SITTER=0

for arg in "$@"; do
    case "$arg" in
        --package=tree-sitter-cli|--package=tree-sitter-cli@*)
            USE_TREE_SITTER=1
            ;;
    esac
done

if [[ "$USE_TREE_SITTER" == "1" ]]; then

    while [[ $# -gt 0 ]]; do
        if [[ "$1" == "--" ]]; then
            shift
            break
        fi
        shift
    done

    if [[ "${1:-}" == "tree-sitter" ]]; then
        shift
    fi

    exec "$HOME/.cargo/bin/tree-sitter" "$@"
fi

exec /opt/node/bin/npx "$@"
NPX_EOF

chmod +x /tmp/rhel8-build-bin/npx

export PATH="/tmp/rhel8-build-bin:$PATH"

# ------------------------------------------------
# 9. Install npm dependencies
# ------------------------------------------------

cd /src

npm install --no-audit --no-fund

# ------------------------------------------------
# 10. Build claude-mem
# ------------------------------------------------

npm run build

# ------------------------------------------------
# 11. Install plugin dependencies
# ------------------------------------------------

cd /src/plugin

bun install --frozen-lockfile --production

test -d node_modules

# ------------------------------------------------
# 12. Prepare package
# ------------------------------------------------

PKG_NAME="claude-mem-rhel8.10-x86_64"

PKG="/tmp/$PKG_NAME"

rm -rf "$PKG"

mkdir -p "$PKG/claude-mem"
mkdir -p "$PKG/runtime/node"
mkdir -p "$PKG/runtime/bun"
mkdir -p "$PKG/runtime/tree-sitter"

cp -a /src/. "$PKG/claude-mem/"

rm -rf "$PKG/claude-mem/.git"
rm -rf "$PKG/claude-mem/node_modules"

test -d "$PKG/claude-mem/plugin/node_modules"

cp -a /opt/node/. "$PKG/runtime/node/"

cp /opt/bun/bin/bun \
    "$PKG/runtime/bun/bun"

cp "$HOME/.cargo/bin/tree-sitter" \
    "$PKG/runtime/tree-sitter/tree-sitter"

chmod +x "$PKG/runtime/bun/bun"
chmod +x "$PKG/runtime/tree-sitter/tree-sitter"

# ------------------------------------------------
# 13. Create env.sh
# ------------------------------------------------

cat > "$PKG/env.sh" <<'ENV_EOF'
#!/usr/bin/env bash

CLAUDE_MEM_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export CLAUDE_MEM_HOME

export PATH="$CLAUDE_MEM_HOME/runtime/node/bin:$PATH"
export PATH="$CLAUDE_MEM_HOME/runtime/bun:$PATH"
export PATH="$CLAUDE_MEM_HOME/runtime/tree-sitter:$PATH"
ENV_EOF

# ------------------------------------------------
# 14. Create install script
# ------------------------------------------------

cat > "$PKG/install-offline.sh" <<'INSTALL_EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "$BASE_DIR/env.sh"

echo "Node: $(node --version)"
echo "Bun: $(bun --version)"

claude plugin marketplace add \
    "$BASE_DIR/claude-mem"

claude plugin install \
    claude-mem@thedotmack \
    --scope user

INSTALL_EOF

chmod +x "$PKG/install-offline.sh"

# ------------------------------------------------
# 15. Build information
# ------------------------------------------------

cat > "$PKG/BUILD-INFO.txt" <<BUILD_EOF
Target OS: RHEL 8.10
Architecture: x86_64
Node.js: $(node --version)
Bun: $(bun --version)
Rust: $(rustc --version)
Tree-sitter: $TREE_SITTER_VERSION
Source ref: ${SOURCE_REF:-unknown}
Build time: $(date -u +%Y-%m-%dT%H:%M:%SZ)
BUILD_EOF

# ------------------------------------------------
# 16. Package archive
# ------------------------------------------------

DIST_DIR="/src/dist-offline"

mkdir -p "$DIST_DIR"

tar -czf "$DIST_DIR/$PKG_NAME.tar.gz" \
    -C /tmp "$PKG_NAME"

(
    cd "$DIST_DIR"
    sha256sum "$PKG_NAME.tar.gz" > SHA256SUMS
    sha256sum -c SHA256SUMS
)

ls -lh "$DIST_DIR"

echo "======================================"
echo "BUILD COMPLETED"
echo "======================================"
