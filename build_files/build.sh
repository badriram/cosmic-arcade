#!/bin/bash
# Cosmic Arcade - Gaming packages and system configuration
set -ouex pipefail

FEDORA_VERSION="${FEDORA_VERSION:-45}"

# ============================================================================
# REPOSITORIES
# ============================================================================

dnf5 -y install dnf5-plugins

# Enable Bazzite COPRs
for copr in \
    ublue-os/bazzite \
    ublue-os/bazzite-multilib \
    ublue-os/staging \
    ublue-os/obs-vkcapture; \
do
    dnf5 -y copr enable $copr
    dnf5 -y config-manager setopt "copr:copr.fedorainfracloud.org:${copr////:}".priority=98
done

# Add Terra repo (Mesa)
dnf5 -y install --nogpgcheck --repofrompath 'terra,https://repos.fyralabs.com/terra$releasever' \
    terra-release
dnf5 -y config-manager setopt "terra".enabled=true

# Add RPM Fusion
dnf5 -y install \
    https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VERSION}.noarch.rpm \
    https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VERSION}.noarch.rpm

# Add Negativo17 repos
dnf5 -y config-manager addrepo --from-repofile=https://negativo17.org/repos/fedora-multimedia.repo
mv /etc/yum.repos.d/fedora-multimedia.repo /etc/yum.repos.d/negativo17-fedora-multimedia.repo 2>/dev/null || true
dnf5 -y config-manager addrepo --from-repofile=https://negativo17.org/repos/fedora-steam.repo

# Tailscale official repo
dnf5 -y config-manager addrepo --from-repofile=https://pkgs.tailscale.com/stable/fedora/tailscale.repo

# Set repo priorities
dnf5 -y config-manager setopt "*bazzite*".priority=1
# terra-glfw is 64-bit only and conflicts with the 32-bit glfw that mangohud.i686 needs.
dnf5 -y config-manager setopt "*terra*".priority=3 "*terra*".exclude="steam terra-glfw*"
# Keep Fedora/bazzite as the source for core mesa, but let mesa-va-drivers-freeworld
# come through from rpmfusion — Fedora's stock mesa-va-drivers is a stub without
# patent codec support.
dnf5 -y config-manager setopt "*rpmfusion*".priority=5 \
    "*rpmfusion*".exclude="mesa mesa-dri-drivers mesa-filesystem mesa-libEGL* mesa-libGL* mesa-libgbm* mesa-libOpenCL* mesa-vulkan-drivers*"

# ============================================================================
# PATCHED SYSTEM PACKAGES (Valve's versions from Bazzite)
# ============================================================================

# Swap to Bazzite's patched packages. The COPRs are priority=1, so the
# resolver may pull patched versions transitively (e.g. wireplumber's pipewire
# dep), making a later explicit swap a no-op. That's fine — assert provenance
# after the fact rather than requiring `swap` itself to have done the work.
dnf5 -y swap --repo=copr:copr.fedorainfracloud.org:ublue-os:bazzite wireplumber wireplumber || true
dnf5 -y swap --repo=copr:copr.fedorainfracloud.org:ublue-os:bazzite-multilib pipewire pipewire || true
dnf5 -y swap --repo=copr:copr.fedorainfracloud.org:ublue-os:bazzite-multilib bluez bluez || true
dnf5 -y swap --repo=copr:copr.fedorainfracloud.org:ublue-os:bazzite-multilib xorg-x11-server-Xwayland xorg-x11-server-Xwayland || true

# TODO(f45): ublue-os/bazzite-multilib has no f45 pipewire build yet (only f43).
# Accept Fedora's stock pipewire on f45 until the COPR catches up. Drop this
# exception once `pipewire` appears on the fedora-45-x86_64 chroot at
# https://copr.fedorainfracloud.org/coprs/ublue-os/bazzite-multilib/
# Same for Xwayland: the COPR's f45 build still needs OpenSSL 3 (libcrypto.so.3),
# which f45 no longer ships by default. Drop it once they rebuild.
for pkg in wireplumber pipewire bluez xorg-x11-server-Xwayland; do
    from_repo=$(dnf5 repoquery --installed --qf '%{from_repo}' "${pkg}" 2>/dev/null | head -1)
    if [[ "${from_repo}" == *bazzite* ]]; then
        echo "✓ ${pkg} from ${from_repo}"
        continue
    fi
    if [[ "${FEDORA_VERSION}" == "45" && ( "${pkg}" == "pipewire" || "${pkg}" == "xorg-x11-server-Xwayland" ) ]]; then
        echo "⚠ ${pkg} from '${from_repo}' (no usable f45 bazzite build yet — accepting Fedora stock)"
        continue
    fi
    echo "FATAL: ${pkg} installed from '${from_repo}', expected a *bazzite* COPR" >&2
    exit 1
done

# mesa-va-drivers-freeworld needs exactly its own version of mesa. rpmfusion often
# releases a new one while Fedora's mesa is still in updates-testing, which used to
# break the build for days. When it is ahead, take mesa (and only mesa) from there.
mesa_installed=$(rpm -q --qf '%{VERSION}\n' mesa-filesystem.x86_64)
mesa_wanted=$(dnf5 -q repoquery --enable-repo="*rpmfusion*" --latest-limit=1 --qf '%{version}\n' \
    mesa-va-drivers-freeworld.x86_64 | tail -1)
if [[ -n "${mesa_wanted}" && "${mesa_wanted}" != "${mesa_installed}" &&
      "$(printf '%s\n' "${mesa_installed}" "${mesa_wanted}" | sort -V | tail -1)" == "${mesa_wanted}" ]]; then
    echo "⚠ mesa ${mesa_installed} is older than freeworld ${mesa_wanted} — using updates-testing for mesa"
    # Stays on for the i686 mesa that Steam pulls in later; turned off in CLEANUP.
    dnf5 -y config-manager setopt updates-testing.enabled=1 "updates-testing.includepkgs=mesa*"
    # --from-repo: negativo17 has its own mesa, with an epoch that always looks newer.
    dnf5 -y upgrade --from-repo=updates-testing 'mesa*'
fi

# Lock patched packages
dnf5 versionlock add \
    pipewire pipewire-alsa pipewire-libs pipewire-pulseaudio \
    wireplumber wireplumber-libs \
    bluez bluez-libs \
    xorg-x11-server-Xwayland \
    mesa-dri-drivers mesa-filesystem mesa-libEGL mesa-libGL \
    mesa-libgbm mesa-va-drivers-freeworld mesa-vulkan-drivers || true

# VA hardware video decode — H.264/HEVC via freeworld build from rpmfusion.
dnf5 -y install --enable-repo="*rpmfusion*" \
    mesa-va-drivers-freeworld.x86_64 \
    mesa-va-drivers-freeworld.i686

# ============================================================================
# GAMING PACKAGES
# ============================================================================

# Core gaming
# TODO(f45): gamescope on f45 comes from Fedora as a single package, x86_64 only
# (Koji builds gamescope.i686 but Fedora doesn't tag it for multilib release;
# 32-bit gamescope libs aren't needed for normal Steam/Proton use anyway —
# gamescope runs as the x86_64 parent compositor, 32-bit games run as Wine/Proton
# clients inside it). No gamescope-libs subpackage split on Fedora; no
# gamescope-shaders for f45 — gamescope JITs shaders at runtime instead.
# When ublue-os/bazzite-multilib publishes a successful f45 gamescope build,
# revisit (their current builds are failing across all chroots).
dnf5 -y install \
    steam \
    lutris \
    gamescope \
    umu-launcher

# Overlays and capture
# TODO(f45): libobs_*capture.i686 not built for f45 in ublue-os/obs-vkcapture
# COPR. Only relevant for capturing from 32-bit games (rare on modern Proton).
# Revisit when the COPR ships multilib for f45.
dnf5 -y install \
    mangohud.x86_64 \
    mangohud.i686 \
    vkBasalt.x86_64 \
    vkBasalt.i686 \
    libobs_vkcapture.x86_64 \
    libobs_glcapture.x86_64

# Wine/Proton dependencies
dnf5 -y install \
    libFAudio.x86_64 \
    libFAudio.i686

# ROCm for AMD GPUs
dnf5 -y --setopt=install_weak_deps=False install \
    rocm-hip \
    rocm-opencl \
    rocm-clinfo \
    rocm-smi

# Media codecs
dnf5 -y install --enable-repo="*rpmfusion*" --disable-repo="*fedora-multimedia*" \
    libaacs \
    libbdplus \
    libbluray

# ============================================================================
# UTILITIES
# ============================================================================

dnf5 -y install \
    btop \
    fastfetch \
    fish \
    zsh \
    eza \
    gnome-disk-utility \
    vulkan-tools \
    p7zip \
    p7zip-plugins \
    tmux \
    libxcrypt-compat

# Winetricks
curl -Lo /usr/bin/winetricks https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks
chmod +x /usr/bin/winetricks

# ============================================================================
# VPN
# ============================================================================

# NetworkManager plugins cover OpenVPN, Cisco AnyConnect / GlobalProtect /
# Pulse (openconnect), IKEv2 (strongswan), and L2TP. WireGuard support is
# built into NetworkManager itself — wireguard-tools is for raw wg-quick use.
# The `-gnome` subpackages contain the editor plugins
# (libnm-vpn-plugin-*-editor.so) that nm-connection-editor loads — they are
# not GNOME Shell components, just GTK-based, and are required for GUI VPN
# import/edit on any desktop including COSMIC.
dnf5 -y install \
    NetworkManager-openvpn \
    NetworkManager-openvpn-gnome \
    NetworkManager-openconnect \
    NetworkManager-openconnect-gnome \
    NetworkManager-strongswan \
    NetworkManager-strongswan-gnome \
    NetworkManager-l2tp \
    NetworkManager-l2tp-gnome \
    nm-connection-editor \
    wireguard-tools

# Tailscale — daemon-based, so the unit needs to be enabled at build time
# (atomic systems can't easily enable services post-deploy).
dnf5 -y install tailscale
systemctl enable tailscaled.service

# ============================================================================
# SYSTEM CONFIGURATION
# ============================================================================

# Flathub
mkdir -p /etc/flatpak/remotes.d
curl --retry 3 -Lo /etc/flatpak/remotes.d/flathub.flatpakrepo https://dl.flathub.org/repo/flathub.flatpakrepo

# Copy system files (skeleton configs, etc.)
if [[ -d /ctx/system_files ]]; then
    cp -r /ctx/system_files/* /
fi

# Set zsh as default shell for new users
sed -i 's|^SHELL=.*|SHELL=/bin/zsh|' /etc/default/useradd 2>/dev/null || \
    echo 'SHELL=/bin/zsh' >> /etc/default/useradd

# ============================================================================
# CLEANUP
# ============================================================================

# Disable repos at runtime
for copr in \
    ublue-os/bazzite \
    ublue-os/bazzite-multilib \
    ublue-os/staging \
    ublue-os/obs-vkcapture; \
do
    dnf5 -y copr disable $copr
done

dnf5 -y config-manager setopt updates-testing.enabled=0
dnf5 -y config-manager unsetopt updates-testing.includepkgs || true
sed -i 's@enabled=1@enabled=0@g' /etc/yum.repos.d/fedora-steam.repo 2>/dev/null || true
sed -i 's@enabled=1@enabled=0@g' /etc/yum.repos.d/negativo17-fedora-multimedia.repo 2>/dev/null || true
sed -i 's@enabled=1@enabled=0@g' /etc/yum.repos.d/terra*.repo 2>/dev/null || true
sed -i 's@enabled=1@enabled=0@g' /etc/yum.repos.d/tailscale.repo 2>/dev/null || true

dnf5 clean all
rm -rf /tmp/* /var/tmp/*

echo "Cosmic Arcade build complete"
