#!/bin/bash

# ============================================
# Resolve paths relative to the script itself
# ============================================
# Directory containing this script (resolved through symlinks)
SCRIPT_DIR="$(cd -- "$(dirname -- "$(readlink -f "${BASH_SOURCE[0]}")")" &>/dev/null && pwd)"

# Kernel source root:
#   1. $KERNEL_ROOT if set by user
#   2. else current working directory
#   3. else the script's directory
KERNEL_ROOT="${KERNEL_ROOT:-$(pwd)}"

# Fail early if we're not in (or pointed at) a kernel tree
if [ ! -f "${KERNEL_ROOT}/Makefile" ] || [ ! -d "${KERNEL_ROOT}/arch/arm64" ]; then
    echo "ERROR: ${KERNEL_ROOT} does not look like an arm64 kernel source tree." >&2
    echo "       Run this script from the kernel root, or set KERNEL_ROOT=..." >&2
    exit 1
fi

echo "========================================="
echo "Complete Kernel and Modules Build Script"
echo "========================================="
echo "Kernel source: ${KERNEL_ROOT}"
echo "Script dir:    ${SCRIPT_DIR}"

# Navigate to kernel dir
cd "${KERNEL_ROOT}" || exit 1

# ============================================
# PART 1: SET ENVIRONMENT VARIABLES
# ============================================
echo ""
echo "Step 1: Setting up environment..."

# Toolchain locations (override with env vars if you keep them elsewhere)
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-${KERNEL_ROOT}/toolchain}"

export CROSS_COMPILE="${TOOLCHAIN_DIR}/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-android-"
export CROSS_COMPILE_ARM32="${TOOLCHAIN_DIR}/gcc/linux-x86/arm/arm-linux-androideabi-4.9/bin/arm-linux-androideabi-"
export ARCH=arm64

export CLANG_TOOL_PATH="${TOOLCHAIN_DIR}/clang/host/linux-x86/clang-r383902/bin/"
export PATH="${CLANG_TOOL_PATH}:${PATH//"${CLANG_TOOL_PATH}:"}"

# Output & vendor paths (all relative to KERNEL_ROOT unless overridden)
KERNEL_OUT="${KERNEL_OUT:-${KERNEL_ROOT}/out}"
AUTOCONF_H="${KERNEL_OUT}/include/generated/autoconf.h"

VENDOR_MODULES="${VENDOR_MODULES:-${KERNEL_ROOT}/../vendor/mediatek/kernel_modules}"
# Fall back to a sibling tree if the default doesn't exist
if [ ! -d "${VENDOR_MODULES}" ] && [ -d "${KERNEL_ROOT}/vendor/mediatek/kernel_modules" ]; then
    VENDOR_MODULES="${KERNEL_ROOT}/vendor/mediatek/kernel_modules"
fi

MODULES_COLLECTION="${MODULES_COLLECTION:-${KERNEL_ROOT}/../modules_collection}"

echo "  KERNEL_OUT        = ${KERNEL_OUT}"
echo "  VENDOR_MODULES    = ${VENDOR_MODULES}"
echo "  MODULES_COLLECTION= ${MODULES_COLLECTION}"

mkdir -p "${MODULES_COLLECTION}"

# ============================================
# PART 2: BUILD THE KERNEL
# ============================================
echo ""
echo "Step 2: Building kernel..."
echo "========================================="

make -C "${KERNEL_ROOT}" O="${KERNEL_OUT}" \
  CC=clang \
  LD=ld.lld \
  AS=aarch64-linux-android-as \
  ARCH=arm64 \
  CLANG_TRIPLE=aarch64-linux-gnu- \
  oppo6771_defconfig || exit 1

make -C "${KERNEL_ROOT}" O="${KERNEL_OUT}" \
  CC=clang \
  LD=ld.lld \
  AS=aarch64-linux-android-as \
  ARCH=arm64 \
  CLANG_TRIPLE=aarch64-linux-gnu- \
  KCFLAGS="-Wno-strict-prototypes" \
  -j"$(nproc)" || exit 1

cp "${KERNEL_OUT}/arch/arm64/boot/Image"          "${KERNEL_ROOT}/arch/arm64/boot/Image"
cp "${KERNEL_OUT}/arch/arm64/boot/Image.gz"       "${KERNEL_ROOT}/arch/arm64/boot/Image.gz"
cp "${KERNEL_OUT}/arch/arm64/boot/Image.gz-dtb"   "${KERNEL_ROOT}/arch/arm64/boot/Image.gz-dtb"

echo "✓ Kernel built successfully!"

# ============================================
# PART 3: BUILD ALL VENDOR MODULES
# ============================================
echo ""
echo "Step 3: Building vendor modules..."
echo "========================================="

# --------------------------------------------
# Helper: merge_symvers <src_dir> <dst_dir>
# --------------------------------------------
merge_symvers() {
    local src_dir=$1
    local dst_dir=$2
    local src="${src_dir}/Module.symvers"
    local dst="${dst_dir}/Module.symvers"

    if [ ! -f "$src" ]; then
        echo "  ⚠ No Module.symvers found in $src_dir — skipping merge"
        return 1
    fi

    touch "$dst"

    local added=0
    while IFS= read -r line; do
        if ! grep -qF "$line" "$dst"; then
            echo "$line" >> "$dst"
            added=$((added + 1))
        fi
    done < "$src"

    echo "  ✓ Merged Module.symvers: $src → $dst ($added new symbols)"
}

# --------------------------------------------
# Helper: build_module <dir> <name>
# --------------------------------------------
build_module() {
    local dir=$1
    local name=$2

    if [ -d "$dir" ] && [ -f "$dir/Makefile" ]; then
        echo ""
        echo "Building: $name"
        cd "$dir" || return 1

        make -C "${KERNEL_OUT}" M="$(pwd)" modules \
            AUTOCONF_H="${AUTOCONF_H}" \
            CC=clang \
            LD=ld.lld \
            ARCH=arm64 \
            CLANG_TRIPLE=aarch64-linux-gnu- \
            CROSS_COMPILE="${CROSS_COMPILE}" \
            CROSS_COMPILE_ARM32="${CROSS_COMPILE_ARM32}"

        local rc=$?
        # Always return to kernel dir so relative paths stay stable
        cd "${KERNEL_ROOT}" || return 1

        if [ $rc -eq 0 ]; then
            echo "✓ $name built successfully"
            return 0
        else
            echo "✗ $name failed to build"
            return 1
        fi
    else
        echo "⚠ Directory not found or missing Makefile: $dir"
        return 1
    fi
}

# ============================================
# Build order with symvers merging
# ============================================

# --- 1. Common ---
build_module "${VENDOR_MODULES}/connectivity/common" "Common Modules"

# --- 2. WLAN Adaptor ---
merge_symvers "${VENDOR_MODULES}/connectivity/common" \
              "${VENDOR_MODULES}/connectivity/wlan/adaptor"
build_module "${VENDOR_MODULES}/connectivity/wlan/adaptor" "WLAN Adaptor"

# --- 3. Wi-Fi Gen3 ---
merge_symvers "${VENDOR_MODULES}/connectivity/common" \
              "${VENDOR_MODULES}/connectivity/wlan/core/gen3"
merge_symvers "${VENDOR_MODULES}/connectivity/wlan/adaptor" \
              "${VENDOR_MODULES}/connectivity/wlan/core/gen3"
build_module "${VENDOR_MODULES}/connectivity/wlan/core/gen3" "Wi-Fi Gen3"

# --- 4. Bluetooth ---
merge_symvers "${VENDOR_MODULES}/connectivity/common" \
              "${VENDOR_MODULES}/connectivity/bt/mt66xx/legacy"
build_module "${VENDOR_MODULES}/connectivity/bt/mt66xx/legacy" "Bluetooth"

# --- 5. FM Radio ---
merge_symvers "${VENDOR_MODULES}/connectivity/common" \
              "${VENDOR_MODULES}/connectivity/fmradio"
build_module "${VENDOR_MODULES}/connectivity/fmradio" "FM Radio"

# --- 6. GPS ---
merge_symvers "${VENDOR_MODULES}/connectivity/common" \
              "${VENDOR_MODULES}/connectivity/gps"
build_module "${VENDOR_MODULES}/connectivity/gps" "GPS"

# ============================================
# PART 4: COLLECT ALL MODULES
# ============================================
echo ""
echo "Step 4: Collecting all modules..."
echo "========================================="

echo "Collecting all vendor modules..."
find "${VENDOR_MODULES}" -name "*.ko" -type f 2>/dev/null | while read -r module; do
    cp -v "$module" "${MODULES_COLLECTION}/" 2>/dev/null
done

echo "Collecting kernel out modules..."
find "${KERNEL_OUT}" -name "*.ko" -type f ! -path "*/modules_install/*" 2>/dev/null | while read -r module; do
    cp -v "$module" "${MODULES_COLLECTION}/" 2>/dev/null
done

# ============================================
# PART 5: CREATE MODULE INFO FILE
# ============================================
echo ""
echo "Step 5: Creating module information file..."
echo "========================================="

INFO_FILE="${MODULES_COLLECTION}/modules_info.txt"
cat > "${INFO_FILE}" << EOF
========================================
Kernel and Modules Build Information
========================================
Build Date: $(date)
Kernel Source: ${KERNEL_ROOT}
Kernel Version: $(make -C "${KERNEL_OUT}" kernelrelease 2>/dev/null)
Build Architecture: arm64

========================================
Module Collection Summary
========================================
EOF

echo "" >> "${INFO_FILE}"
echo "Module counts:" >> "${INFO_FILE}"
echo "  Total modules: $(find "${MODULES_COLLECTION}" -maxdepth 1 -name "*.ko" -type f | wc -l)" >> "${INFO_FILE}"
echo "" >> "${INFO_FILE}"

echo "Detailed module information:" >> "${INFO_FILE}"
echo "========================================" >> "${INFO_FILE}"
echo "" >> "${INFO_FILE}"

find "${MODULES_COLLECTION}" -maxdepth 1 -name "*.ko" -type f | sort | while read -r module; do
    echo "Module: $(basename "$module")" >> "${INFO_FILE}"
    echo "  Location: $module" >> "${INFO_FILE}"
    modinfo "$module" 2>/dev/null | grep -E "description|author|license|depends|vermagic" | sed 's/^/  /' >> "${INFO_FILE}"
    echo "" >> "${INFO_FILE}"
done

# ============================================
# PART 6: FINAL SUMMARY
# ============================================
echo ""
echo "========================================="
echo "BUILD COMPLETE!"
echo "========================================="
echo ""
echo "Kernel images:"
echo "  - ${KERNEL_OUT}/arch/arm64/boot/Image"
echo "  - ${KERNEL_OUT}/arch/arm64/boot/Image.gz"
echo "  - ${KERNEL_OUT}/arch/arm64/boot/Image.gz-dtb"
echo ""
echo "All modules collected in:"
echo "  ${MODULES_COLLECTION}"
echo ""
echo "Module summary:"
echo "  Total: $(find "${MODULES_COLLECTION}" -maxdepth 1 -name "*.ko" -type f | wc -l) modules"
echo ""
echo "Module information: ${INFO_FILE}"
echo ""
echo "========================================="
