# shellcheck shell=bash
# fm-install-pins.sh - the single place fleet bootstrap installs are pinned.
#
# Sourced by fm-bootstrap.sh (npm pins) and fm-install-pinned.sh (release
# binaries). To bump a tool, edit its version here; for treehouse and
# no-mistakes also replace the four SHA-256 values from the release's
# checksums.txt (https://github.com/<repo>/releases/download/<tag>/checksums.txt).
# A version bump without matching checksums makes the installer refuse.

# shellcheck disable=SC2034 # Pins are read by the sourcing installers.
FM_PIN_TREEHOUSE_VERSION=3.1.8
FM_PIN_TREEHOUSE_SHA256_darwin_amd64=6be7f71cc8c6a1fbf40311af8ee3c45459c72afbab2c93dc2f80a183427bcbeb
FM_PIN_TREEHOUSE_SHA256_darwin_arm64=007c55c26e0bd8b672b1a917465f06c3f89d93a66cd171364ffb65743d268601
FM_PIN_TREEHOUSE_SHA256_linux_amd64=bd6227d909ba8046263ae5d4e072ccbcf43010cac9d7289b1262126510edfeed
FM_PIN_TREEHOUSE_SHA256_linux_arm64=3d1c02c8ab13049709ace66be51d99b72fe7b6d0b73d0d0efd90f226e1aa87d1

FM_PIN_NO_MISTAKES_VERSION=1.106.1
FM_PIN_NO_MISTAKES_SHA256_darwin_amd64=a1df9a1e456e265c989ddb17968317f3d21bf80b23b9828cbd426777f279bfb1
FM_PIN_NO_MISTAKES_SHA256_darwin_arm64=3105ae3ffd9f5f6dc27674302dcd126a89ba9c23d43ecb8be5e266ac52f1472c
FM_PIN_NO_MISTAKES_SHA256_linux_amd64=fbf131356a278623a509b6b50ecb39c5375b1a82e7dcfc48e42d10e761416d1e
FM_PIN_NO_MISTAKES_SHA256_linux_arm64=8529f37d3b11a213abe9162851e84208e9c12e9d8ebf830e037f05e00558a656

FM_PIN_GH_AXI_VERSION=0.1.52
FM_PIN_CHROME_DEVTOOLS_AXI_VERSION=0.1.46
FM_PIN_LAVISH_AXI_VERSION=0.1.100
FM_PIN_TASKS_AXI_VERSION=0.2.6
FM_PIN_QUOTA_AXI_VERSION=0.1.70
