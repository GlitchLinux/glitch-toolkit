#!/bin/bash
# build-ipxe-multiboot.sh - build + publish the iPXE MultiBoot ISOs
#
# Fetches and runs the latest multi-iso/build-release.sh from
# https://github.com/GlitchLinux/netbootxyz-standalone-ipxe (which clones
# the repo itself, sparse: ipxe/ standalone/ tools/ multi-iso/).
#
#   1. iPXE-MultiBoot-MM-DD.iso         public, netboot.xyz menus only
#                                       -> committed + pushed to the repo (multi-iso/)
#   2. Glitch-iPXE-MultiBoot-MM-DD.iso  + glitchlinux.wtf/ipxe menu
#                                       -> glitchlinux.wtf/ipxe/Bootloaders/IPXE-BOOT/
#                                          (newest 3 kept, menu republished)
#
# Each run: updates iPXE, scrapes boot.netboot.xyz for new menus,
# regenerates standalone/ if anything changed, builds both ISOs.
#
# Needs: git curl python3 gcc make xorriso mtools dosfstools imagemagick
#        isolinux syslinux-common liblzma-dev
# Push : /tmp/.token (run git-token-get first; /tmp/token-timer is started
#        automatically when /tmp/.token is still the placeholder)
# Deploy: local /IPXE (on gLiTcH-SERVER) or ssh x@glitchserver.com -p 2222
#
# usage: build-ipxe-multiboot.sh
#   env NOSCRAPE=1   keep the menus already in the repo
#   env NOPUSH=1     build + commit locally, no git push
#   env NODEPLOY=1   don't copy the Glitch ISO to glitchlinux.wtf/ipxe
#   env KEEP=3       Glitch-iPXE-MultiBoot builds kept in IPXE-BOOT/
#
# install: sudo install -m 755 build-ipxe-multiboot.sh /usr/local/bin/build-ipxe-multiboot
set -euo pipefail

URL=https://raw.githubusercontent.com/GlitchLinux/netbootxyz-standalone-ipxe/main/multi-iso/build-release.sh
DIR=/tmp/build-ipxe-multiboot

mkdir -p "$DIR"
curl -fsSL -o "$DIR/build-release.sh" "$URL?$(date +%s)"
exec bash "$DIR/build-release.sh" "$@"
