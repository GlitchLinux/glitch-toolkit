#!/bin/bash

TARGET="/mnt"

# Check if script is run as root
if [ "$(id -u)" -ne 0 ]; then
    echo "This script must be run as root. Try with 'sudo'."
    exit 1
fi

# Function to check if binary exists in chroot
check_chroot_binaries() {
    local root_path=$1
    local binaries=("/bin/bash" "/bin/sh")

    for bin in "${binaries[@]}"; do
        if [ ! -e "${root_path}${bin}" ]; then
            echo "Warning: ${bin} does not exist in the chroot"
            return 1
        fi
    done
    return 0
}

# Recursive bind mount that does NOT propagate back to the host.
# On systemd hosts / is "shared", so a plain --rbind joins the host's peer
# group: umount -R then either fails with "target is busy" or tears down
# host submounts (/dev/pts, /run/user/*, ...). --make-rslave prevents both.
bind_mount() {
    mount --rbind "$1" "$2" || return 1
    mount --make-rslave "$2"
}

# Kill processes still running inside the chroot (gpg-agent, dirmngr,
# daemons started by apt/dpkg, background jobs). They keep the mounts busy.
kill_chroot_procs() {
    local sig p pid root found
    for sig in TERM KILL; do
        found=0
        for p in /proc/[0-9]*; do
            pid=${p#/proc/}
            [ "$pid" = "$$" ] && continue
            root=$(readlink "$p/root" 2>/dev/null) || continue
            if [ "$root" = "$TARGET" ] || [[ "$root" == "$TARGET"/* ]]; then
                echo "  Stopping leftover chroot process $pid ($(cat "$p/comm" 2>/dev/null)) with SIG$sig"
                kill -s "$sig" "$pid" 2>/dev/null && found=1
            fi
        done
        [ "$found" -eq 0 ] && return 0
        sleep 2
    done
}

RESOLV_BACKUP=""
copy_resolv() {
    local dst="$TARGET/etc/resolv.conf"
    # Target may have its own resolv.conf or a symlink (systemd-resolved).
    # Move it aside instead of writing through it, restore on exit.
    if [ -e "$dst" ] || [ -L "$dst" ]; then
        RESOLV_BACKUP="$TARGET/etc/resolv.conf.chroot-setup.bak"
        mv -f "$dst" "$RESOLV_BACKUP"
    fi
    cp -L /etc/resolv.conf "$dst"
}

restore_resolv() {
    if [ -n "$RESOLV_BACKUP" ] && { [ -e "$RESOLV_BACKUP" ] || [ -L "$RESOLV_BACKUP" ]; }; then
        rm -f "$TARGET/etc/resolv.conf"
        mv -f "$RESOLV_BACKUP" "$TARGET/etc/resolv.conf"
    fi
}

CLEANUP_DONE=0
KEEP_MOUNTED=0
cleanup() {
    [ "$CLEANUP_DONE" -eq 1 ] && return
    CLEANUP_DONE=1
    cd / || true

    restore_resolv

    if [ "$KEEP_MOUNTED" -eq 1 ]; then
        echo "Left mounted. Unmount later with: umount -R $TARGET"
        return
    fi

    mountpoint -q "$TARGET" || return

    echo "Cleaning up $TARGET..."
    kill_chroot_procs
    sync

    local attempt
    for attempt in 1 2 3; do
        umount -R "$TARGET" 2>/dev/null && break
        sleep 1
    done

    if mountpoint -q "$TARGET"; then
        echo "Normal unmount failed. Still mounted / in use:"
        findmnt -R "$TARGET"
        command -v fuser >/dev/null && fuser -vm "$TARGET"
        echo "Falling back to lazy unmount..."
        umount -Rl "$TARGET"
        echo "Lazy unmount done. The partition is released once the processes above exit."
        echo "Do NOT fsck/dd/resize $ROOT_PART until 'fuser -vm $ROOT_PART' shows nothing."
    fi

    if mountpoint -q "$TARGET"; then
        echo "Unmount FAILED - check with: findmnt -R $TARGET"
    else
        echo "Everything under $TARGET unmounted."
    fi
}

# Detect UEFI or BIOS
if [ -d "/sys/firmware/efi" ]; then
    echo "UEFI system detected"
    BOOT_MODE="uefi"
else
    echo "BIOS system detected"
    BOOT_MODE="bios"
fi

# Refuse to stack on top of an existing mount
if mountpoint -q "$TARGET"; then
    echo "$TARGET is already mounted:"
    findmnt -R "$TARGET"
    read -p "Unmount everything under $TARGET first? (y/N): " PRE_UMOUNT
    if [[ "$PRE_UMOUNT" =~ ^[Yy]$ ]]; then
        umount -R "$TARGET" || { echo "Could not unmount $TARGET, aborting."; exit 1; }
    else
        exit 1
    fi
fi

# List available disks and partitions
echo "Available disks and partitions:"
lsblk -o NAME,SIZE,TYPE,MOUNTPOINT,FSTYPE,LABEL

# Prompt for root partition
while true; do
    read -p "Enter the root partition (e.g., /dev/nvme0n1p2): " ROOT_PART
    if [ -b "$ROOT_PART" ]; then
        break
    else
        echo "Error: $ROOT_PART does not exist or is not a block device. Please try again."
    fi
done

# From here on, always clean up on exit (errors, Ctrl+C, normal end)
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

# Mount root partition
echo "Mounting root partition..."
mount "$ROOT_PART" "$TARGET" || { echo "Failed to mount root partition"; exit 1; }

# Verify basic directory structure exists
for dir in /bin /lib /lib64 /usr /etc; do
    if [ ! -d "$TARGET$dir" ]; then
        echo "Warning: $TARGET$dir does not exist - this may not be a valid Linux root filesystem"
    fi
done

# Check for essential binaries before proceeding
if ! check_chroot_binaries "$TARGET"; then
    read -p "Essential binaries are missing in the chroot. Continue anyway? (y/N) " CONTINUE
    if [[ ! "$CONTINUE" =~ ^[Yy]$ ]]; then
        exit 1
    fi
fi

# Handle boot partition
if [ "$BOOT_MODE" = "uefi" ]; then
    while true; do
        read -p "Enter the EFI system partition (e.g., /dev/nvme0n1p1): " BOOT_PART
        if [ -b "$BOOT_PART" ]; then
            break
        else
            echo "Error: $BOOT_PART does not exist or is not a block device. Please try again."
        fi
    done

    mkdir -p "$TARGET/boot/efi"
    mount "$BOOT_PART" "$TARGET/boot/efi" || { echo "Failed to mount EFI partition"; exit 1; }
else
    read -p "Enter the boot partition (e.g., /dev/nvme0n1p1) or press Enter if none: " BOOT_PART
    if [ -n "$BOOT_PART" ]; then
        if [ ! -b "$BOOT_PART" ]; then
            echo "Error: $BOOT_PART does not exist or is not a block device."
            exit 1
        fi
        mkdir -p "$TARGET/boot"
        mount "$BOOT_PART" "$TARGET/boot" || { echo "Failed to mount boot partition"; exit 1; }
    fi
fi

# Mount necessary directories for chroot
echo "Mounting necessary directories..."
mkdir -p "$TARGET/proc" "$TARGET/sys" "$TARGET/dev" "$TARGET/run" "$TARGET/tmp"
mount -t proc proc "$TARGET/proc" || exit 1
bind_mount /sys "$TARGET/sys" || exit 1
bind_mount /dev "$TARGET/dev" || exit 1
bind_mount /run "$TARGET/run" || exit 1

# efivarfs inside the chroot for grub-install / efibootmgr
if [ "$BOOT_MODE" = "uefi" ] && [ -d "$TARGET/sys/firmware/efi/efivars" ] \
   && ! mountpoint -q "$TARGET/sys/firmware/efi/efivars"; then
    mount -t efivarfs efivarfs "$TARGET/sys/firmware/efi/efivars" 2>/dev/null
fi

# Check if we should bind /tmp
read -p "Do you want to bind mount /tmp? (y/n): " BIND_TMP
if [ "$BIND_TMP" = "y" ] || [ "$BIND_TMP" = "Y" ]; then
    bind_mount /tmp "$TARGET/tmp"
fi

# Check if we should copy resolv.conf for networking
read -p "Do you want to copy /etc/resolv.conf for DNS resolution? (y/n): " COPY_RESOLV
if [ "$COPY_RESOLV" = "y" ] || [ "$COPY_RESOLV" = "Y" ]; then
    copy_resolv
fi

echo ""
echo "Entering chroot. Type 'exit' when finished."
echo "Things you may want to do inside: locale, timezone, bootloader, root password"
echo ""

# Run chroot from / so our own cwd never pins the target
cd / && chroot "$TARGET"

echo ""
read -p "Chroot exited. Unmount everything under $TARGET now? (Y/n): " DO_UMOUNT
if [[ "$DO_UMOUNT" =~ ^[Nn]$ ]]; then
    KEEP_MOUNTED=1
fi

# cleanup runs via the EXIT trap
exit 0


#echo "GRUB_PURGE_PACKAGES.txt is saved here, use it to fully remove grub before re-install"
#echo "GOOD LUCK!"
#echo "dpkg --force-all --purge grub-common grub-pc grub-efi grub-efi-amd64 grub-efi-amd64-signed grub-efi-amd64-bin grub-efi-amd64-unsigned grub-pc-bin grub2-common penguins-eggs grub-imageboot" > GRUB_PURGE_PACKAGES.txt
