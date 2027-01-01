#!/bin/bash
apt-get install -y libacl1-dev libaio-dev libattr1-dev libcap-ng-dev libcurl4-gnutls-dev libepoxy-dev libfdt-dev libgbm-dev libgnutls28-dev libiscsi-dev libjpeg-dev libnuma-dev libpci-dev libpixman-1-dev libproxmox-backup-qemu0-dev librbd-dev libsdl1.2-dev libseccomp-dev libslirp-dev libspice-protocol-dev libspice-server-dev libsystemd-dev liburing-dev libusb-1.0-0-dev libusbredirparser-dev libvirglrenderer-dev meson patch python3-sphinx python3-sphinx-rtd-theme quilt xfslibs-dev
ls
df -h
git clone git://git.proxmox.com/git/pve-qemu.git
cd pve-qemu
# pve9 11.1.3-4
git reset --hard 242e15da9cbdf3e5b64f0ea9a4719dca99a0f2c3
sudo apt install devscripts -y
yes | mk-build-deps --install
git submodule update --init --recursive
cp ../sedPatch-pve-qemu-kvm11-anti-dection-intel.sh qemu/
cd qemu
meson subprojects download
# === 集成 清除QEMU虚拟机特征，如QEMU字段、ID、Intel风格补丁 ===
chmod +x sedPatch-pve-qemu-kvm11-anti-dection-intel.sh
bash sedPatch-pve-qemu-kvm11-anti-dection-intel.sh

# === 集成 ACPI 强化补丁 ===
patch -p1 < ../../qemu-acpi-pci-hardening.patch || {
    exit 1
}

# === 集成 CPUID 策略补丁 ===
if [ ! -f "../../qemu-cpuid.patch" ]; then
    echo "错误: 缺少 CPUID 补丁 ../../qemu-cpuid.patch" >&2
    exit 1
fi
patch -p1 < ../../qemu-cpuid.patch || {
    echo "错误: CPUID 补丁应用失败" >&2
    exit 1
}
cp ../../smbios.h include/hw/firmware/smbios.h
cp ../../smbios.c hw/smbios/smbios.c
cp ../../bootsplash.jpg pc-bios/bootsplash.jpg # modify seabios bootsplash.jpg
sed -i "s/vgabios.bin/vgabios.bin',\n\t'bootsplash.jpg/g" pc-bios/meson.build # modify seabios bootsplash.jpg
sed -i 's/current_machine->boot_config.splash;/"\/usr\/share\/kvm\/bootsplash.jpg";/g' hw/nvram/fw_cfg.c # modify seabios bootsplash.jpg
sed -i 's/!object_dynamic_cast/object_dynamic_cast/g' hw/vfio/igd.c
# === 集成 RTL8125 2.5GbE网卡补丁 ===
if [ ! -f "../../rtl8125.c" ]; then
    exit 1
fi
cp ../../rtl8125.c hw/net/rtl8125.c
[ ! -f include/hw/core/qdev-properties.h ] && \
    sed -i 's|#include "hw/core/qdev-properties.h"|#include "hw/qdev-properties.h"|' hw/net/rtl8125.c
[ ! -f include/hw/pci/pci_device.h ] && \
    sed -i 's|#include "hw/pci/pci_device.h"|#include "hw/pci/pci.h"|' hw/net/rtl8125.c

MESON_SS=$(grep -oE '(system_ss|softmmu_ss)' hw/net/meson.build | head -1)
[ -z "$MESON_SS" ] && MESON_SS=system_ss

if ! grep -q "rtl8125.c" hw/net/meson.build; then
    sed -i "/rtl8139\.c')/a ${MESON_SS}.add(when: 'CONFIG_RTL8125_PCI_EXPRESS', if_true: files('rtl8125.c'))" hw/net/meson.build
    echo "  meson.build: 已插入 ${MESON_SS}.add(...rtl8125.c...)"
fi

if ! grep -q "config RTL8125_PCI_EXPRESS" hw/net/Kconfig; then
    cat >> hw/net/Kconfig <<'KCONFIG_EOF'

config RTL8125_PCI_EXPRESS
    bool
    default y if PCI_DEVICES || PCIE_DEVICES
    depends on PCI_EXPRESS && MSI_NONBROKEN
KCONFIG_EOF
fi
# === 集成 host-sensors 主板温度设备 ===
if [ ! -f "../../host-sensors.c" ]; then
    echo "错误: 缺少 host-sensors.c" >&2
    exit 1
fi
cp ../../host-sensors.c hw/misc/host-sensors.c
# 兼容旧版 QEMU 的 qdev-properties.h 头文件位置。
if [ ! -f include/hw/core/qdev-properties.h ] && \
   [ -f include/hw/qdev-properties.h ]; then
    sed -i 's|#include "hw/core/qdev-properties.h"|#include "hw/qdev-properties.h"|' \
        hw/misc/host-sensors.c
fi

if ! grep -q "host-sensors.c" hw/misc/meson.build; then
    printf "\nsystem_ss.add(when: 'CONFIG_HOST_SENSORS', if_true: files('host-sensors.c'))\n" \
        >> hw/misc/meson.build
    echo "  meson.build: 已加入 host-sensors.c"
fi

if ! grep -q "^config HOST_SENSORS$" hw/misc/Kconfig; then
    cat >> hw/misc/Kconfig <<'KCONFIG_EOF'

config HOST_SENSORS
    bool
    default y if ISA_BUS
    depends on ISA_BUS
KCONFIG_EOF
fi

git add -N hw/misc/host-sensors.c
git add -N hw/net/rtl8125.c
git diff --submodule=diff > qemu-autoGenPatch.patch
cp qemu-autoGenPatch.patch ../
cd ..
make clean
make
cd qemu/
git checkout .
cd ..
