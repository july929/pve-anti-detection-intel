#!/bin/bash
apt-get install -y libacl1-dev libaio-dev libattr1-dev libcap-ng-dev libcurl4-gnutls-dev libepoxy-dev libfdt-dev libgbm-dev libgnutls28-dev libiscsi-dev libjpeg-dev libnuma-dev libpci-dev libpixman-1-dev libproxmox-backup-qemu0-dev librbd-dev libsdl1.2-dev libseccomp-dev libslirp-dev libspice-protocol-dev libspice-server-dev libsystemd-dev liburing-dev libusb-1.0-0-dev libusbredirparser-dev libvirglrenderer-dev meson patch python3-sphinx python3-sphinx-rtd-theme quilt xfslibs-dev
ls
df -h
git clone git://git.proxmox.com/git/pve-qemu.git
cd pve-qemu
# pve9 11.1.3-4
git reset --hard 242e15da9cbdf3e5b64f0ea9a4719dca99a0f2c3
# pve9 11.0.0-4
#git reset --hard f72b7ffaa3d401e09dd03fdea968d6b23c339555
sudo apt install devscripts -y
yes | mk-build-deps --install
git submodule update --init --recursive
#cp ../ACPI-SMBIOS.patch qemu/
#cd qemu
#patch -p1 < ACPI-SMBIOS.patch
#cd ..
cp ../sedPatch-pve-qemu-kvm11-anti-dection-amd.sh qemu/
cd qemu
meson subprojects download
chmod +x sedPatch-pve-qemu-kvm11-anti-dection-amd.sh
bash sedPatch-pve-qemu-kvm11-anti-dection-amd.sh
patch -p1 < ../../qemu-acpi-pci-hardening.patch || {
    exit 1
}
cp ../../smbios.h include/hw/firmware/smbios.h
cp ../../smbios.c hw/smbios/smbios.c
cp ../../bootsplash.jpg pc-bios/bootsplash.jpg # modify seabios bootsplash.jpg
sed -i "s/vgabios.bin/vgabios.bin',\n\t'bootsplash.jpg/g" pc-bios/meson.build # modify seabios bootsplash.jpg
sed -i 's/current_machine->boot_config.splash;/"\/usr\/share\/kvm\/bootsplash.jpg";/g' hw/nvram/fw_cfg.c # modify seabios bootsplash.jpg
sed -i 's/!object_dynamic_cast/object_dynamic_cast/g' hw/vfio/igd.c
git diff --submodule=diff > qemu-autoGenPatch.patch
cp qemu-autoGenPatch.patch ../
cd ..
make clean
make
cd qemu/
git checkout .
cd ..
