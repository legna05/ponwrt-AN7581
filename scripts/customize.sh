#!/usr/bin/env bash
set -euo pipefail

# PonWrt-ZN504 Custom Package & Architecture Integration Script
# Integrates:
# - QWRT Recommended: Airoha PPE / EIP-93, CPUFreq, RAMFree, Diskman, TTYD, FileTransfer
# - QWRT Optional: Samba4, GecoosAC, WOL Ultra
# - Kahen Essence: Temperature RPC (/sbin/tempinfo), Footstrap Theme, Clean Feeds
# - LeoooChen Essence: Line-rate PPPoE / XG-PON offload & High Throughput Buffers
# - Honk eBPF: Zero-copy transparent proxy (Tailscale core removed; runtime dependencies retained)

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
echo "[OK] Momo package removed, Honk ready"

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

# 3.1 集成 MaoFan（猫点饭）v1.3.0 主题与仪表盘 (maofan-data + maofan-stun + luci-theme-maofan + luci-app-maofan)
MAOFAN_COMMIT="721ab754242ca4e39cacb31aaa04b3aae6328709"
MAOFAN_STAMP="./package/maofan-data/.maofan-commit"
if [ ! -d "./package/maofan-data" ] || [ ! -d "./package/maofan-stun" ] || [ ! -d "./package/luci-theme-maofan" ] || [ ! -d "./package/luci-app-maofan" ] || [ "$(cat "$MAOFAN_STAMP" 2>/dev/null || true)" != "$MAOFAN_COMMIT" ]; then
    echo "--> Importing huladabang/luci-theme-maofan@${MAOFAN_COMMIT} (v1.3.0) packages..."
    tmp_maofan="$(mktemp -d)"
    git clone --depth 1 https://github.com/huladabang/luci-theme-maofan.git "$tmp_maofan/maofan"
    if ! git -C "$tmp_maofan/maofan" cat-file -e "${MAOFAN_COMMIT}^{commit}" 2>/dev/null; then
        git -C "$tmp_maofan/maofan" fetch --depth 1 origin "$MAOFAN_COMMIT"
    fi
    git -C "$tmp_maofan/maofan" checkout --detach "$MAOFAN_COMMIT"
    for pkg in maofan-data maofan-stun luci-theme-maofan luci-app-maofan; do
        if [ ! -f "$tmp_maofan/maofan/packages/$pkg/Makefile" ]; then
            echo "Error: missing packages/$pkg in luci-theme-maofan" >&2
            rm -rf "$tmp_maofan"
            exit 1
        fi
        rm -rf "./package/$pkg"
        cp -a "$tmp_maofan/maofan/packages/$pkg" "./package/$pkg"
    done
    printf '%s\n' "$MAOFAN_COMMIT" > "$MAOFAN_STAMP"
    chmod 0755 ./package/maofan-data/root/etc/init.d/maofan-collector \
        ./package/maofan-data/root/usr/libexec/maofan-run \
        ./package/maofan-data/root/usr/libexec/maofan-upgrade.sh \
        ./package/maofan-data/root/usr/libexec/rpcd/maofan 2>/dev/null || true
    chmod 0755 ./package/luci-theme-maofan/root/etc/uci-defaults/* 2>/dev/null || true
    rm -rf "$tmp_maofan"
    rm -f ./tmp/.packageinfo ./tmp/.config-package.in 2>/dev/null || true
fi
if [ -d "./package/maofan-data/root" ] && [ -f "./patches/06-maofan-collector-fast-conntrack-accounting.patch" ]; then
    if ! grep -q "fast_canon_ct_ip" "./package/maofan-data/root/usr/share/maofan/collector.uc" 2>/dev/null; then
        echo "--> Applying fast conntrack accounting patch to maofan-data..."
        patch -d ./package/maofan-data/root -p1 -N --fuzz=0 --no-backup-if-mismatch < "./patches/06-maofan-collector-fast-conntrack-accounting.patch"
    fi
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

# 3.3 集成 Vantage v1.3.9 主题与仪表盘 (anothaDev/luci-theme-vantage)
#     同一仓库提供 luci-theme-vantage / luci-app-vantage / luci-app-vantage-aps，
#     固定 commit 可保证三者版本一致（feeds 内置版本较旧，且不含 aps 配对组件）。
VANTAGE_COMMIT="4dca7bc5b0530abe214e2c14494243b6ca3ad2ad"
VANTAGE_STAMP="./package/luci-app-vantage/.vantage-commit"
if [ ! -d "./package/luci-theme-vantage" ] || [ ! -d "./package/luci-app-vantage" ] || [ ! -d "./package/luci-app-vantage-aps" ] || [ "$(cat "$VANTAGE_STAMP" 2>/dev/null || true)" != "$VANTAGE_COMMIT" ]; then
    echo "--> Importing anothaDev/luci-theme-vantage@${VANTAGE_COMMIT} (v1.3.9) packages..."
    tmp_vantage="$(mktemp -d)"
    git clone --depth 1 https://github.com/anothaDev/luci-theme-vantage.git "$tmp_vantage/vantage"
    if ! git -C "$tmp_vantage/vantage" cat-file -e "${VANTAGE_COMMIT}^{commit}" 2>/dev/null; then
        git -C "$tmp_vantage/vantage" fetch --depth 1 origin "$VANTAGE_COMMIT"
    fi
    git -C "$tmp_vantage/vantage" checkout --detach "$VANTAGE_COMMIT"
    for pkg in luci-theme-vantage luci-app-vantage luci-app-vantage-aps; do
        if [ ! -f "$tmp_vantage/vantage/$pkg/Makefile" ]; then
            echo "Error: missing $pkg in luci-theme-vantage" >&2
            rm -rf "$tmp_vantage"
            exit 1
        fi
        rm -rf "./package/$pkg"
        cp -a "$tmp_vantage/vantage/$pkg" "./package/$pkg"
    done
    printf '%s\n' "$VANTAGE_COMMIT" > "$VANTAGE_STAMP"
    rm -rf "$tmp_vantage"
    rm -f ./tmp/.packageinfo ./tmp/.config-package.in 2>/dev/null || true
else
    echo "[OK] luci-theme-vantage / luci-app-vantage / luci-app-vantage-aps present"
fi

# 3.4 默认主题改为 Vantage（bootstrap 三个变体已在 config 里关闭）
#     把 luci 集合里的默认依赖 luci-theme-bootstrap 换成 luci-theme-vantage
if [ -d "./feeds/luci/collections" ]; then
    echo "--> Switching default LuCI theme to luci-theme-vantage..."
    find ./feeds/luci/collections/ -type f -name "Makefile" -exec sed -i "s/luci-theme-bootstrap/luci-theme-vantage/g" {} +
else
    echo "[WARN] ./feeds/luci/collections 不存在，跳过默认主题切换"
fi

# 4. 集成 Kahen 精华：自动连接 autocore 温度检测至 LuCI 状态界面
if [ -f "./scripts/integrate-temperature.py" ]; then
    echo "--> Running temperature integration..."
    python3 ./scripts/integrate-temperature.py . || true
fi

# 4.1 确保 /sbin/tempinfo 与 /sbin/cpuusage 可执行权限，并将 LuCI getCPUUsage 指向分核采集脚本
chmod 0755 ./files/sbin/tempinfo ./files/sbin/cpuusage 2>/dev/null || true
if [ -f "./scripts/patch-luci-cpuusage.sh" ]; then
    echo "--> Patching LuCI getCPUUsage to per-core /sbin/cpuusage..."
    bash ./scripts/patch-luci-cpuusage.sh || true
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

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch" ]; then
    if ! grep -q "MAX_VLAN_OBJECTS" "./feeds/pon_userspace/airoha-pon-daemons/src/src/oam/ctc.rs" 2>/dev/null; then
        echo "--> Applying CTC OAM preserve-all-VLANs patch (upstream pon-userspace PR #14)..."
        (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch" && git apply "$TOP_DIR/patches/07-pon-userspace-ctc-preserve-all-vlans.patch")
    fi
    ./scripts/feeds install -p pon_userspace -f
fi

if [ -d "./feeds/pon_userspace" ] && [ -f "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch" ]; then
    if ! grep -q "CLASS_VENDOR_65346" "./feeds/pon_userspace/airoha-pon-daemons/src/src/omci/schema.rs" 2>/dev/null; then
        echo "--> Applying Huawei OLT OMCI vendor ME & ANI-G patch (upstream pon-userspace PR #17)..."
        (cd feeds/pon_userspace && git apply --check "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch" && git apply "$TOP_DIR/patches/08-pon-userspace-huawei-omci-me.patch")
    fi
    ./scripts/feeds install -p pon_userspace -f
fi

# 6.1 修复 LuCI Web 刷写系统在大配置保留压缩超过 5 秒时过早重连刷新页面问题
if [ -d "./feeds/luci" ] && [ -f "$TOP_DIR/patches/04-luci-flash-wait-offline-before-reconnect.patch" ]; then
    if ! grep -q "waitOfflineThenReconnect" "./feeds/luci/modules/luci-mod-system/htdocs/luci-static/resources/view/system/flash.js" 2>/dev/null; then
        echo "--> Applying LuCI flash wait-offline-before-reconnect patch..."
        (cd feeds/luci && git apply --check "$TOP_DIR/patches/04-luci-flash-wait-offline-before-reconnect.patch" && git apply "$TOP_DIR/patches/04-luci-flash-wait-offline-before-reconnect.patch")
    fi
    ./scripts/feeds install -p luci -f luci-mod-system
fi

# 6.2 修复 rtp2httpd init 脚本在未设置可选布尔字段时触发 BusyBox ash "out of range" 警告
RTP2HTTPD_INIT="./feeds/packages/net/rtp2httpd/files/rtp2httpd.init"
if [ -f "$RTP2HTTPD_INIT" ] && grep -q '\[ "\$val" -eq "1" \]' "$RTP2HTTPD_INIT"; then
    echo "--> Patching rtp2httpd init boolean comparisons..."
    sed -i \
        -e 's/\[ "\$val" -eq "1" \]/[ "${val:-0}" = "1" ]/' \
        -e 's/\[ "\$enabled" -eq "1" \]/[ "${enabled:-0}" = "1" ]/' \
        "$RTP2HTTPD_INIT"
    ./scripts/feeds install -p packages -f rtp2httpd || true
fi

# 6.3 禁用 Rust host 编译期 download-ci-llvm，并针对 aarch64 仅编 AArch64;X86 LLVM 后端（冷编译提速 ~75%）
RUST_MAKEFILE="./feeds/packages/lang/rust/Makefile"
if [ -f "$RUST_MAKEFILE" ]; then
    if grep -q 'llvm\.download-ci-llvm=true' "$RUST_MAKEFILE"; then
        echo "--> Disabling rust download-ci-llvm to avoid upstream CI artifact 404..."
        sed -i 's/llvm\.download-ci-llvm=true/llvm.download-ci-llvm=false/g' "$RUST_MAKEFILE"
    fi
    if ! grep -q 'llvm\.targets=AArch64;X86' "$RUST_MAKEFILE" && grep -q 'llvm\.download-ci-llvm=false' "$RUST_MAKEFILE"; then
        echo "--> Restricting host Rust LLVM targets to AArch64;X86 on aarch64..."
        python3 - "$RUST_MAKEFILE" <<'PY'
import sys
from pathlib import Path
p = Path(sys.argv[1])
txt = p.read_text(encoding="utf-8")
old = "\t--set=llvm.download-ci-llvm=false \\\n"
new = (
    "\t--set=llvm.download-ci-llvm=false \\\n"
    "\t$(if $(CONFIG_aarch64),'--set=llvm.targets=AArch64;X86' '--set=llvm.experimental-targets=') \\\n"
)
if txt.count(old) == 1:
    p.write_text(txt.replace(old, new, 1), encoding="utf-8")
else:
    print(f"Warning: unexpected anchor count ({txt.count(old)}) in {p}", file=sys.stderr)
PY
    fi
fi

# 7. 规避 Airoha 架构下非必要 feed 循环依赖 (如无用的 squeezelite 音频)
if [ -L "./package/feeds/packages/squeezelite" ]; then
    rm -f "./package/feeds/packages/squeezelite"
fi

# 8. 默认 IP 与 NTP 定制（固件默认 LAN 地址改为 192.168.10.70）
WRT_IP="192.168.10.70"

# 8.1 LuCI 刷机页显示/校验的默认 IP（flash.js 里的 immortalwrt.lan 关联地址）
if [ -d "./feeds/luci/modules/luci-mod-system" ]; then
    echo "--> Setting default LAN IP to ${WRT_IP} (luci-mod-system flash.js)..."
    find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js" -exec sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" {} +
else
    echo "[WARN] ./feeds/luci/modules/luci-mod-system 不存在，跳过 flash.js 定制"
fi

# 8.2 固件默认网络配置与 NTP 服务器
CFG_FILE="./package/base-files/files/bin/config_generate"
if [ -f "$CFG_FILE" ]; then
    echo "--> Setting default LAN IP to ${WRT_IP} (config_generate)..."
    sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" "$CFG_FILE"

    echo "--> Switching NTP servers to domestic ones..."
    sed -i "s/'time.apple.com'/'ntp.ntsc.ac.cn'/g" "$CFG_FILE"
    sed -i "s/'time1.google.com'/'ntp.aliyun.com'/g" "$CFG_FILE"
    sed -i "s/'time.cloudflare.com'/'ntp.tencent.com'/g" "$CFG_FILE"
    sed -i "s/'pool.ntp.org'/'ntp.jdcloud.com'/g" "$CFG_FILE"
else
    echo "[WARN] $CFG_FILE 不存在，跳过默认 IP/NTP 定制"
fi

echo "=== [PonWrt-ZN504] Build preparation complete ==="
