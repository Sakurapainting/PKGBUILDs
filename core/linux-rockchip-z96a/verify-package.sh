#!/usr/bin/env bash
set -Eeuo pipefail

trap 'status=$?; printf "Package verification failed at line %s: %s (exit %s)\\n" "$LINENO" "$BASH_COMMAND" "$status" >&2; exit "$status"' ERR

package=${1:?usage: verify-package.sh PACKAGE}
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT

members=$(bsdtar -tf "$package")
require_member() {
  grep -Fxq "$1" <<<"$members"
}

kernel_release=$(bsdtar -xOf "$package" usr/share/doc/linux-rockchip-z96a/kernelrelease)
[[ "$(basename "$package")" == "linux-rockchip-z96a-${kernel_release%-z96a-bsp61}-aarch64.pkg.tar.xz" ]]
[[ "$kernel_release" == *-z96a-bsp61 ]]

require_member usr/lib/linux-rockchip-z96a-bsp61/Image-rockchip-z96a-bsp61
require_member usr/lib/linux-rockchip-z96a-bsp61/dtbs-rockchip-z96a-bsp61/rk3568-sunniwell-z96a-typec-bsp61.dtb
require_member "etc/mkinitcpio.d/linux-rockchip-z96a.preset"
require_member usr/lib/udev/hwdb.d/99-z96a-bsp-keyboard.hwdb
require_member var/lib/linux-rockchip-z96a/
require_member "usr/lib/modules/${kernel_release}/modules.order"
grep -Eq "^usr/lib/modules/${kernel_release}/kernel/crypto/lz4\\.ko(\\.(gz|xz|zst))?$" <<<"$members"

if grep -Eq '^boot(/|$)' <<<"$members"; then
  printf '%s\n' 'BSP package must stage boot files outside /boot.' >&2
  exit 1
fi

if grep -E '^(usr/lib/modules/[^/]+/(vmlinuz|extramodules/?)$|usr/lib/(initcpio|modprobe\.d)(/|$))' <<<"$members"; then
  printf '%s\n' 'BSP package contains a mkinitcpio hook trigger.' >&2
  exit 1
fi

bsdtar -xOf "$package" usr/share/doc/linux-rockchip-z96a/config > "$tmpdir/config"
for symbol in \
  CONFIG_COMMON_CLK_RK808=y \
  CONFIG_ROCKCHIP_RKNPU=y \
  CONFIG_ROCKCHIP_RKNPU_DMA_HEAP=y \
  CONFIG_ROCKCHIP_RKNPU_DEBUG_FS=y \
  CONFIG_ROCKCHIP_RKNPU_PROC_FS=y \
  CONFIG_ROCKCHIP_IOMMU=y \
  CONFIG_ROCKCHIP_ANALOGIX_DP=y \
  CONFIG_DRM_PANEL_EDP=y \
  CONFIG_DRM_PANFROST=m \
  CONFIG_DRM_SCHED=m \
  CONFIG_DRM_GEM_SHMEM_HELPER=m \
  CONFIG_PHY_ROCKCHIP_NANENG_EDP=y \
  CONFIG_BACKLIGHT_PWM=y \
  CONFIG_BT_HCIUART=m \
  CONFIG_BT_HCIUART_3WIRE=y \
  CONFIG_BT_HCIUART_RTL=y \
  CONFIG_SND_SOC_RK817=y \
  CONFIG_SND_SOC_ES7202=y \
  CONFIG_SND_SOC_ROCKCHIP_PDM=y \
  CONFIG_LEDS_GPIO=y \
  CONFIG_LEDS_TRIGGERS=y \
  CONFIG_TYPEC_HUSB311=y \
  CONFIG_TYPEC_MUX_GPIO_SBU=y \
  CONFIG_USB_ROLE_SWITCH=y \
  CONFIG_CHARGER_Z96A_SC8886_MONITOR=y \
  CONFIG_GENERIC_ADC_THERMAL=y \
  CONFIG_DEBUG_FS=y \
  CONFIG_PROC_FS=y \
  CONFIG_CMA=y \
  CONFIG_CMA_SIZE_SEL_MBYTES=y \
  CONFIG_CMA_SIZE_MBYTES=64 \
  CONFIG_CRYPTO_LZ4=m \
  CONFIG_RTW88=m \
  CONFIG_RTW88_CORE=m \
  CONFIG_RTW88_SDIO=m \
  CONFIG_RTW88_8822C=m \
  CONFIG_RTW88_8822CS=m \
  CONFIG_DMABUF_HEAPS=y \
  CONFIG_DMABUF_HEAPS_ROCKCHIP=y \
  CONFIG_DMABUF_HEAPS_ROCKCHIP_CMA_HEAP=y \
  'CONFIG_LOCALVERSION="-z96a-bsp61"'; do
  if ! grep -Fxq "$symbol" "$tmpdir/config"; then
    printf 'Missing expected config option: %s\n' "$symbol" >&2
    exit 1
  fi
done
grep -Fxq '# CONFIG_ROCKCHIP_RKNPU_DRM_GEM is not set' "$tmpdir/config"
grep -Fxq '# CONFIG_LOCALVERSION_AUTO is not set' "$tmpdir/config"

rtw88_dir="usr/lib/modules/${kernel_release}/kernel/drivers/net/wireless/realtek/rtw88"
bt_module="usr/lib/modules/${kernel_release}/kernel/drivers/bluetooth/hci_uart.ko"
require_member "$bt_module"
bsdtar -xf "$package" -C "$tmpdir" "$bt_module"
modinfo -F alias "$tmpdir/$bt_module" | grep -F 'Crealtek,rtl8822cs-bt'
rtw88_modules=(rtw88_core.ko rtw88_sdio.ko rtw88_8822c.ko rtw88_8822cs.ko)
rtw88_members=()
for module in "${rtw88_modules[@]}"; do
  require_member "$rtw88_dir/$module"
  rtw88_members+=("$rtw88_dir/$module")
done
bsdtar -xf "$package" -C "$tmpdir" "${rtw88_members[@]}"
for module in "${rtw88_modules[@]}"; do
  vermagic=$(modinfo -F vermagic "$tmpdir/$rtw88_dir/$module")
  [[ "${vermagic%% *}" == "$kernel_release" ]]
done
modinfo -F alias "$tmpdir/$rtw88_dir/rtw88_8822cs.ko" | grep -Fx 'sdio:c*v024CdC822*'
firmware=$(modinfo -F firmware "$tmpdir/$rtw88_dir/rtw88_8822c.ko")
grep -Fx 'rtw88/rtw8822c_fw.bin' <<<"$firmware"
grep -Fx 'rtw88/rtw8822c_wow_fw.bin' <<<"$firmware"

drm_dir="usr/lib/modules/${kernel_release}/kernel/drivers/gpu/drm"
panfrost_module="$drm_dir/panfrost/panfrost.ko"
require_member "$panfrost_module"
require_member "$drm_dir/scheduler/gpu-sched.ko"
require_member "$drm_dir/drm_shmem_helper.ko"
bsdtar -xf "$package" -C "$tmpdir" "$panfrost_module"
vermagic=$(modinfo -F vermagic "$tmpdir/$panfrost_module")
[[ "${vermagic%% *}" == "$kernel_release" ]]
modinfo -F alias "$tmpdir/$panfrost_module" | grep -Fx 'of:N*T*Carm,mali-bifrost'

preset=$(bsdtar -xOf "$package" etc/mkinitcpio.d/linux-rockchip-z96a.preset)
grep -Fxq "ALL_kver=\"${kernel_release}\"" <<<"$preset"
grep -Fxq 'default_image="/var/lib/linux-rockchip-z96a/initramfs-linux-rockchip-z96a-bsp61.img"' <<<"$preset"

bsdtar -xOf "$package" \
  usr/lib/linux-rockchip-z96a-bsp61/dtbs-rockchip-z96a-bsp61/rk3568-sunniwell-z96a-typec-bsp61.dtb \
  > "$tmpdir/z96a.dtb"

dtb="$tmpdir/z96a.dtb"
dtb_node() {
  fdtget -t s "$dtb" /__symbols__ "$1"
}
dtb_phandle() {
  fdtget -t x "$dtb" "$(dtb_node "$1")" phandle
}

fdtget "$dtb" "$(dtb_node rtl8822cs)" realtek,disable-lps-deep >/dev/null

vop=$(dtb_node vop)
cru=$(dtb_phandle cru)
pmucru=$(dtb_phandle pmucru)
# RK3568 clock IDs for DCLK_VOP0, DCLK_VOP1, PLL_HPLL and PLL_VPLL.
[[ "$(fdtget -t x "$dtb" "$vop" assigned-clocks)" == "$cru df $cru e0" ]]
[[ "$(fdtget -t x "$dtb" "$vop" assigned-clock-parents)" == "$pmucru 2 $cru 5" ]]
vop_properties=$(fdtget -p "$dtb" "$vop")
if grep -Fxq assigned-clock-rates <<<"$vop_properties"; then
  printf '%s\n' 'Do not force VOP clock rates in the BSP DTB.' >&2
  exit 1
fi
[[ "$(fdtget -t x "$dtb" "$vop" iommus)" == "$(dtb_phandle vop_mmu)" ]]
fdtget "$dtb" "$(dtb_node vop_mmu)" rockchip,disable-mmu-reset >/dev/null
bash "$(dirname -- "${BASH_SOURCE[0]}")/verify-edp-planes.sh" "$dtb"

for symbol in edp edp_phy edp_in_vp1 pwm9; do
  [[ "$(fdtget -t s "$dtb" "$(dtb_node "$symbol")" status)" == okay ]]
done
panel="$(dtb_node edp)/aux-bus/panel"
[[ "$(fdtget -t s "$dtb" "$panel" compatible)" == edp-panel ]]
[[ "$(fdtget -t x "$dtb" "$panel" power-supply)" == "$(dtb_phandle vcc3v3_lcd0_n)" ]]
[[ "$(fdtget -t x "$dtb" "$panel" backlight)" == "$(dtb_phandle backlight)" ]]
[[ "$(fdtget -t x "$dtb" "$(dtb_node edp_in_vp1)" remote-endpoint)" == "$(dtb_phandle vp1_out_edp)" ]]
[[ "$(fdtget -t x "$dtb" "$(dtb_node edp_out_panel)" remote-endpoint)" == "$(dtb_phandle panel_in_edp)" ]]

gpu=$(dtb_node gpu)
gpu_opp_table=$(dtb_node z96a_gpu_opp_table)
[[ "$(fdtget -t s "$dtb" "$gpu" status)" == okay ]]
[[ "$(fdtget -t s "$dtb" "$gpu" compatible)" == 'rockchip,rk3568-mali arm,mali-bifrost' ]]
[[ "$(fdtget -t s "$dtb" "$gpu" interrupt-names)" == 'job mmu gpu' ]]
[[ "$(fdtget -t u "$dtb" "$gpu" interrupts)" == '0 40 4 0 41 4 0 39 4' ]]
[[ "$(fdtget -t s "$dtb" "$gpu" clock-names)" == 'gpu bus' ]]
[[ "$(fdtget -t x "$dtb" "$gpu" mali-supply)" == "$(dtb_phandle vdd_gpu)" ]]
[[ "$(fdtget -t x "$dtb" "$gpu" operating-points-v2)" == "$(dtb_phandle z96a_gpu_opp_table)" ]]
[[ "$(fdtget -t s "$dtb" "$gpu_opp_table" compatible)" == operating-points-v2 ]]
gpu_opps=$(fdtget -l "$dtb" "$gpu_opp_table" | sort)
[[ "$gpu_opps" == $'opp-200000000\nopp-300000000\nopp-400000000\nopp-600000000' ]]
for freq in 200000000 300000000 400000000 600000000; do
  opp_node="$gpu_opp_table/opp-$freq"
  voltage=850000
  if [[ "$freq" == 600000000 ]]; then voltage=900000; fi
  [[ "$(fdtget -t u "$dtb" "$opp_node" opp-hz)" == "0 $freq" ]]
  [[ "$(fdtget -t u "$dtb" "$opp_node" opp-microvolt)" == "$voltage $voltage 1000000" ]]
  if fdtget -t x "$dtb" "$opp_node" opp-supported-hw >/dev/null 2>&1; then
    printf 'Unexpected GPU hardware mask in %s\n' "$opp_node" >&2
    exit 1
  fi
done

npu=/npu@fde40000
npu_mmu=/iommu@fde4b000
compatible=$(fdtget -t s "$tmpdir/z96a.dtb" "$npu" compatible)
grep -qw 'rockchip,rk3568-rknpu' <<<"$compatible"
[[ "$(fdtget -t s "$tmpdir/z96a.dtb" "$npu" status)" == okay ]]
[[ "$(fdtget -t s "$tmpdir/z96a.dtb" "$npu_mmu" status)" == okay ]]
[[ "$(fdtget -t s "$tmpdir/z96a.dtb" "$npu_mmu" compatible)" == rockchip,iommu-v2 ]]

for property in clocks resets power-domains iommus operating-points-v2; do
  fdtget -t x "$tmpdir/z96a.dtb" "$npu" "$property" >/dev/null
done
[[ "$(fdtget -t x "$dtb" "$npu" iommus)" == "$(dtb_phandle rknpu_mmu)" ]]
bash "$(dirname -- "${BASH_SOURCE[0]}")/verify-npu-power.sh" "$dtb" okay

opp_table=$(fdtget -t s "$tmpdir/z96a.dtb" /__symbols__ npu_opp_table)
[[ "$(fdtget -t u "$tmpdir/z96a.dtb" "$opp_table" rockchip,init-freq)" == 600000 ]]
[[ "$(fdtget -t u "$dtb" "$opp_table/opp-600000000" opp-microvolt)" == '875000 875000 1000000' ]]
while read -r node; do
  if [[ "$node" == opp-j-od-800000000 ]]; then continue; fi
  read -r high low <<<"$(fdtget -t u "$dtb" "$opp_table/$node" opp-hz)"
  [[ "$high" == 0 && "$low" -le 600000000 ]]
done < <(fdtget -l "$dtb" "$opp_table")

od_opp=/npu-opp-table/opp-j-od-800000000
[[ "$(fdtget -t s "$tmpdir/z96a.dtb" "$od_opp" status)" == disabled ]]

bus_npu=$(fdtget -t s "$tmpdir/z96a.dtb" /__symbols__ bus_npu)
[[ "$(fdtget -t s "$tmpdir/z96a.dtb" "$bus_npu" status)" == disabled ]]

rk809_codec=$(fdtget -t s "$dtb" /__symbols__ rk809_codec)
[[ "$rk809_codec" == /i2c@fdd40000/pmic@20/codec ]]
[[ "$(fdtget -t s "$dtb" "$rk809_codec" compatible)" == 'rockchip,rk809-codec rockchip,rk817-codec' ]]
[[ "$(fdtget -t x "$dtb" /rk809-sound/simple-audio-card,codec sound-dai)" == "$(dtb_phandle rk809_codec)" ]]
[[ "$(fdtget -t x "$dtb" "$rk809_codec" spk-ctl-gpios)" == "$(dtb_phandle gpio3) 6 0" ]]
[[ "$(fdtget -t s "$dtb" /speaker-amplifier status)" == disabled ]]
[[ "$(fdtget -t s "$dtb" /__symbols__ es7202_mic)" == /i2c@fe5c0000/codec@30 ]]
[[ "$(fdtget -t s "$dtb" /i2c@fe5c0000/codec@30 compatible)" == ES7202_PDM_ADC_1 ]]
[[ "$(fdtget -t x "$dtb" /pdm-sound/simple-audio-card,codec sound-dai)" == "$(dtb_phandle es7202_mic)" ]]
[[ "$(fdtget -t x "$dtb" /pdm-sound/simple-audio-card,cpu sound-dai)" == "$(dtb_phandle pdm)" ]]
[[ "$(fdtget -t u "$dtb" /pdm@fe440000 rockchip,path-map)" == '1 3 0 2' ]]
[[ "$(fdtget -t s "$dtb" /pdm@fe440000 status)" == okay ]]
[[ "$(fdtget -t s "$dtb" /leds/led-power default-state)" == on ]]
for led in charging full; do
  node=/leds/led-$led
  if [[ "$led" == charging ]]; then pin=1d; color=1; else pin=1e; color=2; fi
  [[ "$(fdtget -t x "$dtb" "$node" gpios)" == "$(dtb_phandle gpio0) $pin 0" ]]
  [[ "$(fdtget -t u "$dtb" "$node" color)" == "$color" ]]
  [[ "$(fdtget -t s "$dtb" "$node" function)" == charging ]]
  [[ "$(fdtget -t s "$dtb" "$node" linux,default-trigger)" == "sc8886-battery-$led" ]]
done
usb_switch=$(dtb_node usb_sw)
[[ "$(fdtget -t s "$dtb" "$usb_switch" compatible)" == 'onnn,fsusb43l10x gpio-sbu-mux' ]]
[[ "$(fdtget -t x "$dtb" "$usb_switch" select-gpios)" == "$(dtb_phandle gpio4) 1a 0" ]]
fdtget "$dtb" "$usb_switch" orientation-switch >/dev/null
if fdtget -t x "$dtb" "$usb_switch" enable-gpios >/dev/null 2>&1; then
  printf '%s\n' 'Z96A orientation switch only has a select GPIO.' >&2
  exit 1
fi
[[ "$(fdtget -t x "$dtb" "$(dtb_node usb_sw_ep)" remote-endpoint)" == "$(dtb_phandle usbc0_sw)" ]]
[[ "$(fdtget -t x "$dtb" "$(dtb_node usbc0_sw)" remote-endpoint)" == "$(dtb_phandle usb_sw_ep)" ]]
charger=/i2c@fdd40000/charger@6b
[[ "$(fdtget -t s "$dtb" "$charger" compatible)" == sunniwell,z96a-sc8886s-monitor ]]
[[ "$(fdtget -t s "$dtb" "$charger" io-channel-names)" == battery-ntc ]]
[[ "$(fdtget -t x "$dtb" "$charger" io-channels)" == "$(fdtget -t x "$dtb" /battery-thermistor io-channels)" ]]
[[ "$(fdtget -t x "$dtb" "$charger" reg)" == 6b ]]
[[ "$(fdtget -t x "$dtb" "$charger" monitored-battery)" == "$(dtb_phandle battery)" ]]
[[ "$(fdtget -t x "$dtb" "$charger" sunniwell,usb-input)" == "$(dtb_phandle husb311)" ]]
if fdtget "$dtb" "$charger" usb-power-supply >/dev/null 2>&1; then
  printf '%s\n' 'Optional Type-C telemetry must not create a regulator dependency.' >&2
  exit 1
fi
[[ "$(fdtget -t s "$dtb" /battery compatible)" == simple-battery ]]
[[ "$(fdtget -t u "$dtb" /battery factory-internal-resistance-micro-ohms)" == 150000 ]]
[[ "$(fdtget -t u "$dtb" /battery constant-charge-voltage-max-microvolt)" == 8404000 ]]
[[ "$(fdtget -t u "$dtb" /battery ocv-capacity-celsius)" == 20 ]]
read -r -a ocv <<<"$(fdtget -t u "$dtb" /battery ocv-capacity-table-0)"
[[ "${#ocv[@]}" -eq 42 ]]
[[ "${ocv[0]} ${ocv[40]}" == '8362000 6600000' ]]
for ((i = 0; i < ${#ocv[@]}; i += 2)); do
  (( ocv[i + 1] == 100 - i * 5 / 2 ))
  (( i == 0 || ocv[i] < ocv[i - 2] ))
done
[[ "$(fdtget -t x "$dtb" /battery-thermistor io-channels)" == "$(dtb_phandle saradc) 4" ]]
[[ "$(fdtget -t x "$dtb" /thermal-zones/battery-thermal thermal-sensors)" == "$(dtb_phandle battery_thermistor)" ]]
battery_trip=/thermal-zones/battery-thermal/trips/battery-alert
[[ "$(fdtget -t u "$dtb" "$battery_trip" temperature)" == 60000 ]]
[[ "$(fdtget -t u "$dtb" "$battery_trip" hysteresis)" == 2000 ]]
[[ "$(fdtget -t s "$dtb" "$battery_trip" type)" == passive ]]
temperature_table=$(fdtget -t i "$dtb" /battery-thermistor temperature-lookup-table)
read -r -a ntc <<<"$temperature_table"
[[ "${#ntc[@]}" -eq 162 ]]
[[ "${ntc[1]} ${ntc[91]} ${ntc[161]}" == '1629 900 362' ]]
for ((i = 0; i < ${#ntc[@]}; i += 2)); do
  (( ntc[i] == -20000 + i * 500 ))
  (( i == 0 || ntc[i + 1] < ntc[i - 1] ))
done

if grep -Eq '/rknpu\.ko$' <<<"$members"; then
  printf '%s\n' 'RKNPU must be built into the kernel, not packaged as a module.' >&2
  exit 1
fi

printf 'Verified BSP package: %s\n' "$package"
printf 'Kernel release: %s\n' "$kernel_release"
