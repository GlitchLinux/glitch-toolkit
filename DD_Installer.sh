#!/bin/bash

# Install dependencies if missing
if [[ ! -f /bin/borderize ]]; then
    echo "Installing borderize..."
    wget -q -O /tmp/borderize https://raw.githubusercontent.com/GlitchLinux/gLiTcH-ToolKit/refs/heads/main/BORDERIZE
    sudo chmod +x /tmp/borderize
    sudo mv -f /tmp/borderize /bin/borderize
fi

if [[ ! -f /bin/counter ]]; then
    echo "Installing counter..."
    wget -q -O /tmp/counter https://raw.githubusercontent.com/GlitchLinux/gLiTcH-ToolKit/refs/heads/main/counter
    sudo chmod +x /tmp/counter
    sudo mv -f /tmp/counter /bin/counter
fi

sudo rm -f /tmp/.DD
cat > /tmp/.DD << 'DD-INSTALL'
#!/bin/bash

# DD - Interactive dd command helper
# Usage: ./DD

echo
echo "DD ~ Disk Duplicator <x> Disk Destroyer" | borderize
echo

# --- Source (IF) ---
read -rp "IF > " source

if [[ -z "$source" ]]; then
    echo "Error: No source specified."
    exit 1
fi

if [[ ! -e "$source" ]]; then
    echo "Error: Source '$source' does not exist."
    exit 1
fi

echo

# --- Target (OF) ---
read -rp "OF > " target

if [[ -z "$target" ]]; then
    echo "Error: No target specified."
    exit 1
fi

echo

# Show sizes if possible
if [[ -f "$source" ]]; then
    src_size=$(du -h "$source" 2>/dev/null | cut -f1)
    echo "  Source size: $src_size"
fi

if [[ -b "$target" ]]; then
    tgt_size=$(lsblk -dno SIZE "$target" 2>/dev/null)
    echo "  Target size: $tgt_size"
elif [[ -e "$target" ]]; then
    tgt_size=$(du -h "$target" 2>/dev/null | cut -f1)
    echo "  Target size: $tgt_size (existing file)"
fi

clear

if [[ -e "$target" ]]; then
    echo "Confirm DD - target will be destroyed:" | borderize
else
    echo "Confirm DD:" | borderize
fi

echo
read -rp "IF=$source > OF=$target : Y/n " confirm
echo

if [[ "${confirm,,}" == "n" ]]; then
    echo "Aborted."
    exit 0
fi

dd if="$source" of="$target" bs=4M status=progress conv=fsync

sync

echo
echo "IF=$source > OF=$target completed"
echo

read -p ''
DD-INSTALL

sudo mv -f /tmp/.DD /bin/.DD
sudo chmod +x /bin/.DD

echo '#!/bin/bash' > /tmp/DD
echo 'sudo bash /bin/.DD'>> /tmp/DD

sudo mv -f /tmp/DD /bin/DD
sudo chmod +x /bin/DD

echo 'DD ~ Disk Duplicator <x> Disk Destroyer' > /tmp/.DD.inst
echo 'Was Installed - Start With Command: DD ' >> /tmp/.DD.inst
cat /tmp/.DD.inst | borderize && rm /tmp/.DD.inst

counter 20

exit && exit
