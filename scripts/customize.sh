#!/usr/bin/env bash
set -euo pipefail

# PonWrt-ZN504 Custom Package & Architecture Integration Script
# Integrates:
# - QWRT Recommended: Airoha PPE / EIP-93, CPUFreq, RAMFree, Diskman, TTYD, FileTransfer
# - QWRT Optional: Samba4, GecoosAC, WOL Ultra
# - Kahen Essence: Temperature RPC (/sbin/tempinfo), Footstrap Theme, Clean Feeds
# - LeoooChen Essence: Line-rate PPPoE / XG-PON offload & High Throughput Buffers
# - Honk eBPF & Tailscale: Zero-copy transparent proxy & secure mesh VPN

echo "=== [PonWrt-ZN504] Preparing build dependencies and custom packages ==="

# 1. 确保 luci-app-airoha-npu (NPU/PPE SoC 状态监控) 处于可用状态
if [ ! -d "./package/luci-app-airoha-npu" ]; then
    echo "--> Cloning luci-app-airoha-npu..."
    git clone --depth 1 https://github.com/rchen14b/luci-app-airoha-npu.git ./package/luci-app-airoha-npu
else
    echo "[OK] luci-app-airoha-npu is present"
fi

# 1.1 替换 golang 包为 sbwml/packages_lang_golang 27.x
# 参照 OpenWRT-CI diy_p3.sh：upstream feeds 自带的 golang 版本较旧，
# 编译 tailscale/honk 等新版 Go 程序时需要升级（同时避免 bootstrap 自举过久）。
# 注意：本步必须在 feeds update 之后执行，否则 feeds 会重新拉回旧版。
GOLANG_DIR="./feeds/packages/lang/golang"
if [ -d "$GOLANG_DIR" ]; then
    echo "--> Replacing golang with sbwml/packages_lang_golang 27.x..."
    # 先 clone 到临时目录，再 mv 过去，避免 rm 后 clone 失败导致目录缺失
    golang_tmp="$(mktemp -d)"
    if git clone --depth 1 -b 27.x https://github.com/sbwml/packages_lang_golang "$golang_tmp/golang"; then
        rm -rf "$GOLANG_DIR"
        mkdir -p "$(dirname "$GOLANG_DIR")"
        mv "$golang_tmp/golang" "$GOLANG_DIR"
        echo "[OK] golang 27.x replaced"
        rm -f ./tmp/.packageinfo ./tmp/.config-package.in 2>/dev/null || true
    else
        echo "Error: failed to clone packages_lang_golang" >&2
        rm -rf "$golang_tmp"
        exit 1
    fi
    rm -rf "$golang_tmp"
else
    echo "[SKIP] $GOLANG_DIR 不存在（feeds 尚未 update）"
fi

# 2. 清理历史遗留 Momo 组件
rm -rf ./package/luci-app-momo 2>/dev/null || true
echo "[OK] Momo package removed, Honk & Tailscale ready"

# 3. 集成 Kahen 精华：luci-theme-footstrap (轻量响应式主题)
if [ ! -d "./package/luci-theme-footstrap" ]; then
    echo "--> Importing luci-theme-footstrap..."
    tmp_theme="$(mktemp -d)"
    git clone --depth 1 https://github.com/VizzleTF/luci-theme-footstrap.git "$tmp_theme/footstrap"
    if [ -d "$tmp_theme/footstrap/luci-theme-footstrap" ]; then
        cp -a "$tmp_theme/footstrap/luci-theme-footstrap" ./package/luci-theme-footstrap
    elif [ -f "$tmp_theme/footstrap/Makefile" ]; then
        cp -a "$tmp_theme/footstrap" ./package/luci-theme-footstrap
    fi
    rm -rf "$tmp_theme"
fi

# 3.1 集成luci-theme-vantage
if [ ! -d "./package/luci-theme-vantage" ]; then
    echo "--> Importing luci-theme-vantage..."
    git clone --depth 1 https://github.com/anothaDev/luci-theme-vantage.git ./package/luci-theme-vantage
fi

# 3.2 集成 luci-app-netspeedtest（网络测速：iperf3 / librespeed / speedtest）
if [ ! -d "./package/luci-app-netspeedtest" ]; then
    echo "--> Cloning luci-app-netspeedtest..."
    git clone --depth 1 --branch master --single-branch --no-checkout \
        https://github.com/muink/luci-app-netspeedtest.git ./package/luci-app-netspeedtest
    (
        cd ./package/luci-app-netspeedtest
        umask 022
        git checkout
    )
else
    echo "[OK] luci-app-netspeedtest is present"
fi

# 4. 集成 Kahen 精华：自动连接 autocore 温度检测至 LuCI 状态界面
if [ -f "./scripts/integrate-temperature.py" ]; then
    echo "--> Running temperature integration..."
    python3 ./scripts/integrate-temperature.py . || true
fi

# 5. 集成 NNdroid 关键优化：EN7572 激光冷启动防抖 & LOID 补零方向与原始报文字节展示
TOP_DIR="$(pwd)"
if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch" ]; then
    echo "--> Applying EN7572 burst laser latch recovery patch to pon_drivers..."
    (cd feeds/pon_drivers && git apply --check "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch" 2>/dev/null && git apply "$TOP_DIR/patches/01-pon-drivers-epon-laser-recovery.patch") || true
    ./scripts/feeds install -p pon_drivers -f || true
fi

if [ -d "./feeds/pon_drivers" ] && [ -f "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch" ]; then
    if ! grep -q "xgpon_rx_overrun_recovery" "./feeds/pon_drivers/airoha-xpon/src/airoha-xpon-xgpon.c" 2>/dev/null; then
        echo "--> Applying XG-PON O5 RX MBI FIFO overrun recovery patch to pon_drivers..."
        (cd feeds/pon_drivers && git apply --check "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch" && git apply "$TOP_DIR/patches/05-pon-drivers-xgpon-rx-mbi-recovery.patch")
    fi
    ./scripts/feeds install -p pon_drivers -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch" ]; then
    echo "--> Applying LOID padding & wire byte preview patch to pon_userspace..."
    (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch" 2>/dev/null && git apply "$TOP_DIR/patches/02-pon-userspace-loid-padding-wire-view.patch") || true
    ./scripts/feeds install -p pon_userspace -f || true
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch" ]; then
    echo "--> Applying IPTV bridge MAC flipping root-fix patch to pon_userspace..."
    (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch" 2>/dev/null && git apply "$TOP_DIR/patches/03-pon-userspace-iptv-bridge-mac-fix.patch") || true
    ./scripts/feeds install -p pon_userspace -f || true
fi

# 6. 升级 tailscale 核心至最新稳定版 1.104.7 (安全网状互联)
TAILSCALE_MK="./feeds/packages/net/tailscale/Makefile"
if [ -f "$TAILSCALE_MK" ] && ! grep -q "PKG_VERSION:=1.104.7" "$TAILSCALE_MK"; then
    echo "--> Updating tailscale to 1.104.7..."
    sed -i -E \
        -e 's/^PKG_VERSION:=.*$/PKG_VERSION:=1.104.7/' \
        -e 's/^PKG_HASH:=.*$/PKG_HASH:=fa1c922b33d0f6db6b073800d7a62fa84081323d247b21547c63a98ed7ecac14/' \
        "$TAILSCALE_MK"
    rm -f ./tmp/.packageinfo ./tmp/.config-package.in 2>/dev/null || true
fi

# 7. 规避 Airoha 架构下非必要 feed 循环依赖 (如无用的 squeezelite 音频)
if [ -L "./package/feeds/packages/squeezelite" ]; then
    rm -f "./package/feeds/packages/squeezelite"
fi

# 8. 修改默认主题
WRT_THEME="vantage"
find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" {} +

# 9. 修改immortalwrt.lan关联IP
WRT_IP="192.168.10.70"
find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +

# 10. other
CFG_FILE="./package/base-files/files/bin/config_generate"
#修改默认IP地址
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE

# 修改ntp服务器
sed -i "s/'time.apple.com'/'ntp.ntsc.ac.cn'/g" $CFG_FILE
sed -i "s/'time1.google.com'/'ntp.aliyun.com'/g" $CFG_FILE
sed -i "s/'time.cloudflare.com'/'ntp.tencent.com'/g" $CFG_FILE
sed -i "s/'pool.ntp.org'/'ntp.jdcloud.com'/g" $CFG_FILE

echo "=== [PonWrt-ZN504] Build preparation complete ==="