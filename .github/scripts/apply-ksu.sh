#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# 在 Kernarium 的内核源码树里集成 KernelSU。
#
#   apply-ksu.sh builtin main /path/to/Kernarium
#       把 KernelSU 内核补丁打到 Linux 源码上，并在 android.fragment 里加
#       CONFIG_KSU=y（KSU 编译进内核，不依赖模块）。
#
#   apply-ksu.sh lkm main /path/to/Kernarium
#       同样打补丁 + CONFIG_KSU=m，并把内核配置放开模块支持，
#       供构建阶段另行编出 kernelsu.ko。
#
# 说明：KernelSU 的 setup.sh 以「在内核源码根目录执行」为前提，本脚本负责
# 定位源码目录（来自 source-location.conf）后调用它，并逐条记录补丁结果。

set -eu

MODE=${1:?usage: apply-ksu.sh <builtin|lkm> <ksu-ref> <kernarium-root>}
KSU_REF=${2:?usage: apply-ksu.sh <builtin|lkm> <ksu-ref> <kernarium-root>}
ROOT=${3:?usage: apply-ksu.sh <builtin|lkm> <ksu-ref> <kernarium-root>}

LINE="$ROOT/kernel/mainline-6.18"
CONF="$LINE/source-location.conf"
WORK=${KSU_WORK_DIR:-/tmp/ksu}

[ -f "$CONF" ] || { echo "缺少 $CONF（先跑 prepare-source.sh）" >&2; exit 1; }
# shellcheck disable=SC1090
. "$CONF"
SRC=${UML_KERNEL_SOURCE_DIR:?source-location.conf 里没有 UML_KERNEL_SOURCE_DIR}
[ -d "$SRC" ] || { echo "内核源码目录不存在: $SRC" >&2; exit 1; }

echo "== 内核源码: $SRC"
echo "== KernelSU: $KSU_REF  模式: $MODE"

# ---------- 1. 取 KernelSU ----------
rm -rf "$WORK"
mkdir -p "$WORK"
git clone --depth 1 --branch "$KSU_REF" https://github.com/tiann/KernelSU.git "$WORK/KernelSU" \
  || git clone --depth 1 https://github.com/tiann/KernelSU.git "$WORK/KernelSU"
KSU_VER=$(git -C "$WORK/KernelSU" describe --tags --always 2>/dev/null || echo unknown)
echo "== KernelSU 版本: $KSU_VER"

# ---------- 2. 打内核补丁 ----------
cd "$SRC"
if [ -d kernel/KernelSU ]; then
  echo "== 内核里已有 kernel/KernelSU，跳过"
else
  # 复制 KSU 内核侧源码
  mkdir -p kernel/KernelSU
  cp -R "$WORK/KernelSU/kernel/." kernel/KernelSU/

  # 逐个应用补丁；mainline 6.18 上可能失败，失败即中断，便于看日志定位
  if [ -d "$WORK/KernelSU/kernel/patches" ]; then
    find "$WORK/KernelSU/kernel/patches" -name '*.patch' | sort | while read -r p; do
      echo "-- apply $(basename "$p")"
      patch -p1 --no-backup-if-mismatch -N -r - < "$p" || {
        echo "!! 补丁失败: $p" >&2
        exit 1
      }
    done
  else
    echo "== KernelSU 仓库没有 kernel/patches（可能为 GKI 专用），尝试 setup.sh"
    sh "$WORK/KernelSU/kernel/setup.sh" "$KSU_REF" || {
      echo "!! setup.sh 失败" >&2
      exit 1
    }
  fi

  # Kbuild 接入：让内核目录编进去
  if ! grep -q 'KernelSU' kernel/Makefile 2>/dev/null; then
    printf '\nobj-$(CONFIG_KSU) += KernelSU/\n' >> kernel/Makefile
  fi
  if [ -f Kconfig ] && ! grep -q 'source "kernel/KernelSU/Kconfig"' Kconfig; then
    printf '\nsource "kernel/KernelSU/Kconfig"\n' >> Kconfig
  fi
fi

# ---------- 3. 配置内核 ----------
FRAG="$LINE/config/android.fragment"
# 去掉可能已存在的 KSU 行，再按模式写入
grep -v '^CONFIG_KSU' "$FRAG" > "$FRAG.tmp" && mv "$FRAG.tmp" "$FRAG"
if [ "$MODE" = "builtin" ]; then
  printf '\n# KernelSU：编译进内核（非 GKI 内置模式）\nCONFIG_KSU=y\n' >> "$FRAG"
else
  printf '\n# KernelSU：模块模式，需 CONFIG_MODULES\nCONFIG_KSU=m\nCONFIG_MODULES=y\n' >> "$FRAG"
fi

# lkm 模式下 required-builtins 检查会要求 CONFIG_MODULES 存在，需同步放行
FORBID="$LINE/config/android-forbidden-options.txt"
if [ "$MODE" = "lkm" ]; then
  sed -i.bak '/^CONFIG_MODULES$/d' "$FORBID" || true
fi

echo "== android.fragment 末尾:"
tail -6 "$FRAG"
echo "== 完成"
