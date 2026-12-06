#!/bin/bash

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

TOKEN_URL="https://glitchlinux.wtf/FILES/SSH-TOKEN/SSH-TOKEN-2MB.img"
TOKEN_FILE="/tmp/SSH-TOKEN-2MB.img"
TOKEN_MOUNT="/media/token-mount"

# Check if running with sudo privileges
if [ "$EUID" -ne 0 ]; then
    echo -e "${YELLOW}This script requires sudo privileges${NC}"
    exec sudo bash "$0" "$@"
fi

# Dynamically detect the first non-root user with a real login shell
REAL_USER=""
REAL_HOME=""
while IFS=: read -r uname _ uid _ _ home shell; do
    if [ "$uid" -ge 1000 ] && [ "$uid" -lt 65534 ] && \
       [[ "$shell" != */nologin ]] && [[ "$shell" != */false ]]; then
        REAL_USER="$uname"
        REAL_HOME="$home"
        break
    fi
done < /etc/passwd

if [ -z "$REAL_USER" ]; then
    echo -e "${RED}[!] No non-root user with a login shell found${NC}"
    exit 1
fi

SSH_DIR_USER="$REAL_HOME/.ssh"
SSH_DIR_ROOT="/root/.ssh"

echo -e "${GREEN}[*] Detected user: ${REAL_USER} (home: ${REAL_HOME})${NC}"

# Function to cleanup on exit
cleanup() {
    echo -e "${YELLOW}[*] Cleaning up...${NC}"

    # Unmount if mounted
    if mountpoint -q "$TOKEN_MOUNT" 2>/dev/null; then
        echo -e "${YELLOW}[*] Unmounting $TOKEN_MOUNT${NC}"
        umount "$TOKEN_MOUNT" || true
    fi

    # Close LUKS device if open
    if [ -e "/dev/mapper/luks-token" ]; then
        echo -e "${YELLOW}[*] Closing LUKS device${NC}"
        cryptsetup close luks-token || true
    fi

    # Remove temporary mount point
    [ -d "$TOKEN_MOUNT" ] && rmdir "$TOKEN_MOUNT" 2>/dev/null || true

    echo -e "${GREEN}[+] Cleanup complete${NC}"
}

trap cleanup EXIT

# Step 1: Download token image
echo -e "${YELLOW}[1/7] Downloading SSH token image...${NC}"
if [ -f "$TOKEN_FILE" ]; then
    echo -e "${YELLOW}[!] $TOKEN_FILE already exists, skipping download${NC}"
else
    if ! wget -q --show-progress "$TOKEN_URL" -O "$TOKEN_FILE"; then
        echo -e "${RED}[!] Failed to download token image${NC}"
        exit 1
    fi
    echo -e "${GREEN}[+] Downloaded to $TOKEN_FILE${NC}"
fi

# Step 2: Create mount point
echo -e "${YELLOW}[2/7] Creating mount point...${NC}"
mkdir -p "$TOKEN_MOUNT"
echo -e "${GREEN}[+] Mount point ready${NC}"

# Step 3: Open LUKS device
echo -e "${YELLOW}[3/7] Opening LUKS encrypted device...${NC}"
if [ -e "/dev/mapper/luks-token" ]; then
    echo -e "${YELLOW}[!] LUKS device already open, reusing${NC}"
else
    if ! cryptsetup open "$TOKEN_FILE" luks-token; then
        echo -e "${RED}[!] Failed to open LUKS device (incorrect passphrase?)${NC}"
        exit 1
    fi
fi
echo -e "${GREEN}[+] LUKS device opened${NC}"

# Step 4: Mount ext2 partition
echo -e "${YELLOW}[4/7] Mounting ext2 partition...${NC}"
if mountpoint -q "$TOKEN_MOUNT" 2>/dev/null; then
    echo -e "${YELLOW}[!] Already mounted, reusing${NC}"
else
    if ! mount /dev/mapper/luks-token "$TOKEN_MOUNT"; then
        echo -e "${RED}[!] Failed to mount partition${NC}"
        exit 1
    fi
fi
echo -e "${GREEN}[+] Mounted at $TOKEN_MOUNT${NC}"

# Step 5: Show contents
echo -e "${YELLOW}[5/7] Contents in token image:${NC}"
ls -lah "$TOKEN_MOUNT/" 2>/dev/null || echo -e "${YELLOW}[!] Could not list contents${NC}"

# Helper: set SSH permissions based on filename
set_ssh_perms() {
    local file="$1"
    local owner="$2"
    local filename
    filename=$(basename "$file")

    chown "$owner" "$file"

    case "$filename" in
        id_*|*_key)
            chmod 600 "$file"
            ;;
        *.pub|known_hosts*|authorized_keys|config)
            chmod 644 "$file"
            ;;
        *)
            chmod 600 "$file"
            ;;
    esac
}

# Step 6: Import ALL files to ~/.ssh for both user and root
echo -e "${YELLOW}[6/7] Importing SSH files...${NC}"

for target_dir in "$SSH_DIR_USER" "$SSH_DIR_ROOT"; do
    if [ "$target_dir" = "$SSH_DIR_USER" ]; then
        target_label="$REAL_USER"
        target_owner="${REAL_USER}:${REAL_USER}"
    else
        target_label="root"
        target_owner="root:root"
    fi

    echo ""
    echo -e "${YELLOW}--- Importing for ${target_label} -> ${target_dir} ---${NC}"

    mkdir -p "$target_dir"
    chown "$target_owner" "$target_dir"
    chmod 700 "$target_dir"

    file_count=0
    # Copy all files including hidden files
    for file in "$TOKEN_MOUNT"/* "$TOKEN_MOUNT"/.*; do
        [ -f "$file" ] || continue
        filename=$(basename "$file")
        [[ "$filename" == "." || "$filename" == ".." ]] && continue
        [[ "$filename" == "lost+found" ]] && continue

        dest_file="$target_dir/$filename"
        cp "$file" "$dest_file"
        set_ssh_perms "$dest_file" "$target_owner"
        echo -e "${GREEN}[+] $filename -> $target_dir/ ($(stat -c %a "$dest_file"))${NC}"
        file_count=$((file_count + 1))
    done

    echo -e "${GREEN}[+] ${file_count} files imported for ${target_label}${NC}"
done

# Step 7: Set up SSH command binding
# ssh.sh stays in ~/.ssh/ (already copied in step 6)
# /usr/local/bin/SSH runs it from ~/.ssh/
# /bin/SSH is a shortcut to /usr/local/bin/SSH
echo -e "${YELLOW}[7/7] Setting up SSH command binding...${NC}"

if [ -f "$SSH_DIR_USER/ssh.sh" ]; then
    chmod 755 "$SSH_DIR_USER/ssh.sh"

    # Create /usr/local/bin/SSH
    cat > /usr/local/bin/SSH <<'WRAPPER'
#!/bin/bash
cd ~/.ssh/ && /bin/bash ssh.sh
WRAPPER
    chmod 755 /usr/local/bin/SSH

    # Create /bin/SSH as a loader for /usr/local/bin/SSH
    cat > /bin/SSH <<'LOADER'
#!/bin/bash
exec /usr/local/bin/SSH "$@"
LOADER
    chmod 755 /bin/SSH

    echo -e "${GREEN}[+] /usr/local/bin/SSH -> cd ~/.ssh/ && bash ssh.sh${NC}"
    echo -e "${GREEN}[+] /bin/SSH -> /usr/local/bin/SSH${NC}"
    echo -e "${GREEN}[+] Run 'SSH' from any shell to use it${NC}"
else
    echo -e "${YELLOW}[!] No ssh.sh found in token image, skipping SSH binding${NC}"
fi

echo ""
echo -e "${GREEN}===========================================${NC}"
echo -e "${GREEN}[+] All SSH files imported successfully${NC}"
echo -e "${GREEN}===========================================${NC}"
echo ""
echo -e "${YELLOW}[*] ${REAL_USER} .ssh contents:${NC}"
ls -lah "$SSH_DIR_USER/" 2>/dev/null || true
echo ""
echo -e "${YELLOW}[*] root .ssh contents:${NC}"
ls -lah "$SSH_DIR_ROOT/" 2>/dev/null || true
