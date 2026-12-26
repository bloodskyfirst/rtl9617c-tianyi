#!/bin/bash
# ================================================
# diy-part1.sh —— 拉取可选 LuCI 插件到 package/custom
# 运行目录：上游源码根目录；时机：feeds install 之后、加载 .config 之前
#
# 本仓库固定拉取：
#   luci-app-passwall  —— 只装 LuCI 界面，代理核心由用户自行下载
#   luci-app-openclash —— 只装 LuCI 界面，clash 核心由用户自行下载
#   luci-app-mosdns / mosdns / geo2txt —— sbwml v5，覆盖 feeds 自带旧版 mosdns
#
# ⚠ 拉进 package/custom 只是让包可被索引；还需要
#   CONFIG_PACKAGE_<包名>=y 写进 configs/common.config 才会真正编译。
#   PassWall 的核心开关在 common.config 里显式设为 n（见该文件说明）。
# ================================================

set -u

PKG_DIR="package/custom"
mkdir -p "$PKG_DIR"

# name|repo|branch|subdir(可空)
PLUGINS="
luci-app-passwall|https://github.com/Openwrt-Passwall/openwrt-passwall|main|luci-app-passwall
luci-app-openclash|https://github.com/vernesong/OpenClash|master|luci-app-openclash
luci-app-mosdns|https://github.com/sbwml/luci-app-mosdns|v5|luci-app-mosdns
mosdns|https://github.com/sbwml/luci-app-mosdns|v5|mosdns
geo2txt|https://github.com/sbwml/luci-app-mosdns|v5|geo2txt
"

# 必需包：拉取失败必须让构建报错，禁止静默退化到 feeds 旧版
# （feeds 的 mosdns 5.3.3 自带 /etc/init.d/mosdns，与 sbwml luci-app-mosdns 冲突）
REQUIRED_PLUGINS=" luci-app-mosdns mosdns geo2txt "

clone() {
  local url="$1" dir="$2" br="$3" i
  for i in 1 2 3; do
    rm -rf "$dir"
    if [ -n "$br" ]; then
      git clone --depth 1 -b "$br" "$url" "$dir" >/dev/null 2>&1 && return 0
    else
      git clone --depth 1 "$url" "$dir" >/dev/null 2>&1 && return 0
    fi
    sleep 3
  done
  return 1
}

require_or_warn() {
  local name="$1" msg="$2"
  if echo " $REQUIRED_PLUGINS " | grep -q " $name "; then
    echo "::error::$name $msg（必需包，禁止退化到 feeds 旧版）"
    exit 1
  fi
  echo "::warning::$name $msg，跳过"
}

add_plugin() {
  local name="$1" url="$2" br="$3" sub="$4"

  # 只查 package/custom，不再因 feeds 中的同名链接/目录而误跳过
  if [ -f "$PKG_DIR/$name/Makefile" ]; then
    echo "跳过 $name：$PKG_DIR/$name 已存在"
    return 0
  fi

  local tmp src=""
  tmp="$(mktemp -d)/src"
  if ! clone "$url" "$tmp" "$br"; then
    require_or_warn "$name" "拉取失败"
    return 0
  fi

  if [ -n "$sub" ] && [ -f "$tmp/$sub/Makefile" ]; then
    src="$tmp/$sub"
  elif [ -f "$tmp/$name/Makefile" ]; then
    src="$tmp/$name"
  elif [ -f "$tmp/Makefile" ]; then
    src="$tmp"
  fi

  if [ -z "$src" ]; then
    require_or_warn "$name" "未找到 Makefile"
    return 0
  fi

  # 移除 feeds 中的同名安装链接（软链/目录都生效；不动 feeds 源目录，避免影响其他包依赖）
  rm -rf package/feeds/*/"$name" 2>/dev/null || true
  rm -rf "$PKG_DIR/$name"
  cp -r "$src" "$PKG_DIR/$name"
  echo "✅ $name -> $PKG_DIR/$name"
}

while IFS='|' read -r name url br sub; do
  [ -z "$name" ] && continue
  add_plugin "$name" "$url" "$br" "$sub"
done <<EOF
$PLUGINS
EOF

# ---- mosdns v5 一致性校验 ----
# sbwml/luci-app-mosdns(v5) 的分工：
#   mosdns(5.3.4-r15)          只提供 /usr/bin/mosdns，不含 init 脚本
#   luci-app-mosdns(1.7.15-r1) 提供 /etc/init.d/mosdns + 配置 + 规则
# 若退化到 feeds 的 mosdns 5.3.3-r1（自带 init 脚本），opkg 安装会报：
#   ERROR: luci-app-mosdns: trying to overwrite etc/init.d/mosdns owned by mosdns
MOSDNS_VER=$(grep -m1 '^PKG_VERSION:=' "$PKG_DIR/mosdns/Makefile" 2>/dev/null || true)
echo "mosdns 源码版本: ${MOSDNS_VER:-缺失}"
if ! echo "${MOSDNS_VER:-}" | grep -qE '^PKG_VERSION:=5\.3\.'; then
  echo "::error::package/custom/mosdns 不是 sbwml v5（实际 ${MOSDNS_VER:-缺失}）"
  exit 1
fi
for link in package/feeds/*/mosdns package/feeds/*/luci-app-mosdns package/feeds/*/geo2txt; do
  [ -e "$link" ] || [ -L "$link" ] || continue
  echo "::error::feeds 同名链接未清除: $link"
  exit 1
done
echo "✅ mosdns v5 与 luci-app-mosdns 已对齐，etc/init.d/mosdns 仅由 luci-app-mosdns 提供"

# ---- ddnsto：已改用官方 feeds（linkease/nas-packages + nas-packages-luci）----
# 见 .github/workflows/build.yml 的 Update & install feeds 步骤。
# 旧 linkease/ddnsto-openwrt 已停止维护（0.3.x 二进制不可用、界面英文且缺少
# 新功能），不再从该仓库拉取，也不再改写二进制版本/下载源。

# ---- QModem：整个仓库作为 feed 拉取（多包子目录结构）----
QMODEM_DIR="$PKG_DIR/qmodem-feed"
if [ ! -d "$QMODEM_DIR/application/qmodem" ]; then
  rm -rf "$QMODEM_DIR"
  if git clone --depth 1 -b main https://github.com/FUjr/QModem.git "$QMODEM_DIR" >/dev/null 2>&1; then
    echo "✅ qmodem feed -> $QMODEM_DIR"
  else
    echo "::warning::QModem 拉取失败，跳过"
  fi
else
  echo "跳过 qmodem：已存在"
fi

# ---- rust host 构建修复 ----
# ImmortalWrt packages feed (7a34fbb) 的 rust 1.96.1 Makefile 使用
# --set=llvm.download-ci-llvm=true，会从 ci-artifacts.rust-lang.org 下载
# 预编译 LLVM；该 commit 的 CI 产物已被清理，返回 404 导致编译失败。
# OpenWrt 官方已改为 false（本地从源码构建 LLVM），这里同步该修复。
RUST_MK="feeds/packages/lang/rust/Makefile"
if [ -f "$RUST_MK" ]; then
  if grep -q 'llvm.download-ci-llvm=true' "$RUST_MK"; then
    sed -i 's/llvm\.download-ci-llvm=true/llvm.download-ci-llvm=false/' "$RUST_MK"
    echo "✅ rust Makefile 已修正：download-ci-llvm=true -> false（避免 CI 产物 404）"
  else
    echo "rust Makefile 无需修正（已是 false 或字段不存在）"
  fi
else
  echo "::warning::未找到 $RUST_MK，跳过 rust 修复"
fi

echo "diy-part1.sh 完成（passwall / openclash 界面 + mosdns v5 + QModem + rust 修复）"
