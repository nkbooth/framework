ARG BASE_IMAGE="ghcr.io/ublue-os/silverblue-main"
ARG FEDORA_MAJOR_VERSION="45"

# ── clipse builder ────────────────────────────────────────────────────────────
# clipse 1.2.1 checks free space on "/", which composefs always reports as full,
# so the release refuses every history write on this image. The fix is on main
# but unreleased: pin the commit, and move to a release tag once one ships.
FROM registry.access.redhat.com/ubi9/go-toolset:1.27 AS clipse-builder
ARG CLIPSE_COMMIT=e15d21b79d7a0cdfb0afe96f3d9e7d90f56df8dc
RUN git init --quiet clipse && cd clipse && \
    git fetch --quiet --depth 1 https://github.com/savedra1/clipse "${CLIPSE_COMMIT}" && \
    git checkout --quiet FETCH_HEAD && \
    CGO_ENABLED=0 go build -trimpath -buildvcs=false -tags wayland -o /tmp/clipse . && \
    test -x /tmp/clipse

# ── akmods (prebuilt kmods) ───────────────────────────────────────────────────
# COPY --from cannot expand ARGs, so a named stage carries the Fedora version
# into the akmods tag; a version bump then cannot leave the kmods behind.
FROM ghcr.io/ublue-os/akmods:main-${FEDORA_MAJOR_VERSION} AS akmods

FROM ${BASE_IMAGE}:${FEDORA_MAJOR_VERSION}

# ── Repos ─────────────────────────────────────────────────────────────────────
# sdegler/hyprland — hyprland, eww-git, hyprpaper, swaylock-effects, etc.
# atim/starship + atim/gping — not in standard Fedora repos
RUN source /etc/os-release && \
    curl -fsSL -o /etc/yum.repos.d/sdegler-hyprland.repo \
      "https://copr.fedorainfracloud.org/coprs/sdegler/hyprland/repo/fedora-${VERSION_ID}/sdegler-hyprland-fedora-${VERSION_ID}.repo" && \
    curl -fsSL -o /etc/yum.repos.d/atim-starship.repo \
      "https://copr.fedorainfracloud.org/coprs/atim/starship/repo/fedora-${VERSION_ID}/atim-starship-fedora-${VERSION_ID}.repo" && \
    curl -fsSL -o /etc/yum.repos.d/atim-gping.repo \
      "https://copr.fedorainfracloud.org/coprs/atim/gping/repo/fedora-${VERSION_ID}/atim-gping-fedora-${VERSION_ID}.repo" && \
    curl -fsSL -o /etc/yum.repos.d/tailscale.repo \
      "https://pkgs.tailscale.com/stable/fedora/tailscale.repo"

# ── Hyprland compositor stack ─────────────────────────────────────────────────
# Podman + Buildah ship with silverblue-main; podman-docker adds the docker shim. Add the Hyprland desktop layer
# --setopt=install_weak_deps=False drops recommended-but-not-required packages
# (kitty, nwg-panel, wofi, etc.) that hyprland and waybar suggest but we don't use.
# hyprpwcenter is dropped entirely — its COPR package incorrectly lists build-time
# deps (cmake, gcc-c++) as runtime requirements, pulling in the full compiler toolchain.
RUN echo 'install_weak_deps=False' >> /etc/dnf/dnf.conf

# Sync base image packages with current repos before layering; rpm-ostree in
# container build mode cannot upgrade @System packages, but dnf can.
# The kernel stays at the base image's version: akmods:main-N is built for the
# silverblue-main:N kernel, and Fedora updates often carry a newer one before
# ublue rebuilds, which would leave the v4l2loopback kmod without a kernel.
RUN dnf upgrade -y --exclude='kernel*' && dnf clean all

RUN rpm-ostree install \
    cava \
    dunst \
    eww-git \
    hyprland \
    hyprland-contrib \
    hyprpaper \
    rofi \
    rofi-wayland \
    rofi-themes \
    swaylock-effects \
    waybar

# ── River compositor ──────────────────────────────────────────────────────────
# Mainline Fedora packages — no COPR needed. River is the compositor the buoy
# login session runs on, and buoy-wm's RPM Requires it. River ships no launcher
# of its own, so fuzzel comes along here rather than in the Hyprland stack.
# xdg-desktop-portal-wlr backs ScreenCast/Screenshot under river; the hyprland
# portal in the block above needs Hyprland's IPC and cannot serve river.
# River delegates output enable/disable to a wlr-output-management client and
# ships none, so kanshi (a user unit bound to graphical-session.target) is what
# turns the laptop panel off when docked — it lives in the image, not in a
# local layer, like anything else the session requires.
RUN rpm-ostree install \
    fuzzel \
    kanshi \
    river \
    xdg-desktop-portal-wlr

# ── clipse clipboard history ──────────────────────────────────────────────────
# The listener units run wl-paste from the base image's wl-clipboard; assert it
# so a base change that drops it fails the build instead of silently recording
# nothing.
COPY --from=clipse-builder /tmp/clipse /usr/bin/clipse
RUN test -x /usr/bin/clipse && test -x /usr/bin/wl-paste

# ── CLI tooling ───────────────────────────────────────────────────────────────
# gcc + binutils needed for nvim-treesitter to compile parsers at runtime
RUN rpm-ostree install \
    binutils \
    gcc \
    just \
    podman-docker \
    task

# ── AppImage support ──────────────────────────────────────────────────────────
# electron-builder AppImages (e.g. NEO) still use the legacy runtime that
# dlopen()s libfuse.so.2; the base image only ships FUSE 3.
RUN rpm-ostree install \
    fuse-libs

# ── User CLI tools ────────────────────────────────────────────────────────────
RUN rpm-ostree install \
    aerc \
    bat \
    btop \
    direnv \
    fd-find \
    gh \
    git-delta \
    glab \
    gping \
    mpv \
    ShellCheck \
    starship \
    yt-dlp \
    zoxide

# atuin Fedora package omits daemon feature; install official musl binary
RUN curl -fsSL "https://github.com/atuinsh/atuin/releases/latest/download/atuin-x86_64-unknown-linux-musl.tar.gz" \
    | tar -xz -C /tmp && \
    install -m 755 /tmp/atuin-x86_64-unknown-linux-musl/atuin /usr/bin/atuin && \
    rm -rf /tmp/atuin-x86_64-unknown-linux-musl

# eza has no Fedora 43 RPM; install musl binary from GitHub releases
RUN curl -fsSL "https://github.com/eza-community/eza/releases/latest/download/eza_x86_64-unknown-linux-musl.tar.gz" \
    | tar -xz -C /tmp && \
    install -m 755 /tmp/eza /usr/bin/eza && \
    rm /tmp/eza

# zellij has no Fedora 43 RPM; install static musl binary from GitHub releases
RUN curl -fsSL "https://github.com/zellij-org/zellij/releases/latest/download/zellij-x86_64-unknown-linux-musl.tar.gz" \
    | tar -xz -C /tmp && \
    install -m 755 /tmp/zellij /usr/bin/zellij && \
    rm /tmp/zellij

# taskwarrior-tui has no Fedora RPM; install static musl binary from GitHub releases
RUN curl -fsSL "https://github.com/kdheepak/taskwarrior-tui/releases/latest/download/taskwarrior-tui-x86_64-unknown-linux-musl.tar.gz" \
    | tar -xz -C /tmp && \
    install -m 755 /tmp/taskwarrior-tui /usr/bin/taskwarrior-tui && \
    rm /tmp/taskwarrior-tui

# neovim — install latest release tarball from GitHub (newer than Fedora RPM)
RUN curl -fsSL "https://github.com/neovim/neovim/releases/latest/download/nvim-linux-x86_64.tar.gz" \
    | tar -xz -C /tmp && \
    cp -r /tmp/nvim-linux-x86_64/* /usr/ && \
    rm -rf /tmp/nvim-linux-x86_64

# SubTUI — music player TUI; installed from GitHub RPM release
# The RPM is unsigned, so the pinned digest is the only thing tying the image to
# known bytes: dnf skips signature checks on a file it is handed, and from
# Fedora 45 rpm-ostree refuses an unsigned package outright. A bump is an edit
# to SUBTUI_VERSION and SUBTUI_SHA256 (from the release's checksums.txt).
RUN SUBTUI_VERSION=2.14.3 && \
    SUBTUI_SHA256=e82d542f19209f49ffdf64e2df9cfee265302a47afcadc6d2fccd1bac21907f3 && \
    SUBTUI_RPM="SubTUI_${SUBTUI_VERSION}_linux_amd64.rpm" && \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 -o "/tmp/${SUBTUI_RPM}" \
      "https://github.com/MattiaPun/SubTUI/releases/download/v${SUBTUI_VERSION}/${SUBTUI_RPM}" && \
    echo "${SUBTUI_SHA256}  /tmp/${SUBTUI_RPM}" | sha256sum -c - && \
    dnf -y install "/tmp/${SUBTUI_RPM}" && \
    dnf clean all && \
    rm -f "/tmp/${SUBTUI_RPM}"

# yubikey-touch-detector — desktop notification when the YubiKey blinks for a
# touch (gpg sign/decrypt, ssh, u2f); no Fedora RPM. Pinned rather than latest:
# the upstream binary links libgpgme.so.11, which Fedora (44 and 45) only ships via
# compat-gpgme124, so a new release could change the soname under us.
RUN YTD_VERSION=1.15.0 && \
    rpm-ostree install compat-gpgme124 && \
    cd /tmp && \
    curl -fsSLO "https://github.com/maximbaz/yubikey-touch-detector/releases/download/${YTD_VERSION}/yubikey-touch-detector-x86_64-linux-gnu" && \
    curl -fsSLO "https://github.com/maximbaz/yubikey-touch-detector/releases/download/${YTD_VERSION}/SHA256SUMS" && \
    grep ' yubikey-touch-detector-x86_64-linux-gnu$' SHA256SUMS | sha256sum -c - && \
    install -m 755 yubikey-touch-detector-x86_64-linux-gnu /usr/bin/yubikey-touch-detector && \
    rm yubikey-touch-detector-x86_64-linux-gnu SHA256SUMS

# ── Offsite DR backup (homelab-backup) ────────────────────────────────────────
# rustic backs the laptop up to Backblaze B2 from homelab-backup.timer. Pinned
# by version and digest, in lockstep with the homelab-backup repo, because a
# backup tool upgrade should be a deliberate edit. The units, homelab-backup-pre
# and dotnet-bin-globs are vendored under config/files; the secret profile
# (/etc/rustic/backup.toml) is deployed per host and never baked in.
RUN RUSTIC_VERSION=0.11.4 && \
    RUSTIC_SHA256=628b26785f3787fa1d52e61b3289493f483230a1ed6e86a84ae9c76d7a41a81e && \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 -o /tmp/rustic.tgz \
      "https://github.com/rustic-rs/rustic/releases/download/v${RUSTIC_VERSION}/rustic-v${RUSTIC_VERSION}-x86_64-unknown-linux-musl.tar.gz" && \
    echo "${RUSTIC_SHA256}  /tmp/rustic.tgz" | sha256sum -c - && \
    tar -xzf /tmp/rustic.tgz -C /usr/bin rustic && \
    rm /tmp/rustic.tgz && \
    test "$(/usr/bin/rustic --version)" = "rustic v${RUSTIC_VERSION}"

# ── Fonts ─────────────────────────────────────────────────────────────────────
RUN rpm-ostree install \
    adwaita-fonts-all \
    liberation-fonts-all \
    opendyslexic-fonts

# JetBrains Mono NF + Cascadia Code NF from nerd-fonts releases (NF builds are
# supersets of the upstream fonts, so we skip the plain RPM packages)
RUN mkdir -p /usr/share/fonts/nerd-fonts && \
    curl -fsSL "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.tar.xz" \
      | tar -xJ -C /usr/share/fonts/nerd-fonts && \
    curl -fsSL "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/CascadiaCode.tar.xz" \
      | tar -xJ -C /usr/share/fonts/nerd-fonts && \
    fc-cache -f

# ── Tailscale ─────────────────────────────────────────────────────────────────
RUN rpm-ostree install tailscale

# ── 1Password ─────────────────────────────────────────────────────────────────
# CLI: rpm-ostree, straightforward.
# Desktop: /opt is a read-only symlink (→ var/opt) in the base image's overlayfs
# layer, which causes every rpm/dnf5 install to fail with cpio EEXIST. Extract
# the RPM to a temp dir instead, then place files in /usr/lib/opt/1Password
# (ostree read-only layer — updates on rebase, same pattern as forticlient/google
# on this system). /var/opt/1Password → /usr/lib/opt/1Password is created at boot
# by tmpfiles.d/1password-opt.conf (can't rely on image /var for existing systems).
# Groups get pinned GIDs, created before the CLI's scriptlet (which reuses an
# existing onepassword-cli group): a host keeps its own /etc/group across
# updates, so the setgid binaries carry raw GIDs that must mean the same group
# there. sysusers.d/onepassword.conf creates them on the host with these GIDs.
# onepassword-cli must be >= 1000: the desktop app rejects CLI peers whose
# effective GID is in the system range ("invalid group attempted to connect"),
# which is why the RPM's own scriptlet uses a non-system groupadd.
RUN groupadd -g 1500 onepassword-cli && \
    groupadd -g 911 onepassword && \
    groupadd -g 912 onepassword-mcp && \
    rpm --import https://downloads.1password.com/linux/keys/1password.asc && \
    printf '[1password]\nname=1Password Stable Channel\nbaseurl=https://downloads.1password.com/linux/rpm/stable/x86_64\nenabled=1\ngpgcheck=1\nrepo_gpgcheck=1\ngpgkey=https://downloads.1password.com/linux/keys/1password.asc\n' \
      > /etc/yum.repos.d/1password.repo && \
    rpm-ostree install 1password-cli && \
    rm -f /etc/yum.repos.d/1password.repo && \
    curl -fsSL -o /tmp/1password.rpm \
      https://downloads.1password.com/linux/rpm/stable/x86_64/1password-latest.rpm && \
    mkdir /tmp/1pw && \
    (cd /tmp/1pw && rpm2cpio /tmp/1password.rpm | cpio -idm 2>/dev/null) && \
    cp -a /tmp/1pw/usr/. /usr/ && \
    mkdir -p /usr/lib/opt && \
    cp -a /tmp/1pw/opt/1Password /usr/lib/opt/1Password && \
    rm -rf /tmp/1pw /tmp/1password.rpm && \
    chgrp onepassword /usr/lib/opt/1Password/1Password-BrowserSupport && \
    chmod g+s /usr/lib/opt/1Password/1Password-BrowserSupport && \
    { [ -f /usr/lib/opt/1Password/onepassword-mcp ] && \
      chgrp onepassword-mcp /usr/lib/opt/1Password/onepassword-mcp && \
      chmod g+s /usr/lib/opt/1Password/onepassword-mcp || true; } && \
    install -Dm0644 /usr/lib/opt/1Password/resources/custom_allowed_browsers \
      -t /etc/1password/ && \
    ln -sf /usr/lib/opt/1Password/1password /usr/bin/1password && \
    (chmod 4755 /usr/lib/opt/1Password/chrome-sandbox || true)

# ── Virtualization ────────────────────────────────────────────────────────────
# libvirt-daemon-driver-qemu provides virtqemud (modular daemon replaces libvirtd)
# libvirt-daemon-config-network provides the default NAT network
# qemu-kvm-core is the minimal KVM-enabled QEMU binary
RUN rpm-ostree install \
    libvirt-daemon-config-network \
    libvirt-daemon-driver-qemu \
    qemu-kvm

# ── btrfs maintenance ─────────────────────────────────────────────────────────
# Weekly filtered balance and monthly scrub. Without the balance, container
# layer churn leaves data chunks half empty but still allocated, until metadata
# has no room to grow and writes fail with ENOSPC while df still shows space.
# The shipped default targets "/", which here is composefs, not btrfs; /var is
# the btrfs filesystem (shared with /var/home), and is writable where /sysroot
# is not. The refresh script writes the timer schedules into /etc and enables
# the timers, which systemd needs no running instance for; the refresh path
# unit re-runs it when the host edits /etc/sysconfig/btrfsmaintenance. Trim
# stays off because fstrim.timer already covers it.
RUN rpm-ostree install btrfsmaintenance && \
    sed -i -E 's|^(BTRFS_(BALANCE\|SCRUB)_MOUNTPOINTS)="/"$|\1="/var"|' \
      /etc/sysconfig/btrfsmaintenance && \
    /usr/share/btrfsmaintenance/btrfsmaintenance-refresh-cron.sh systemd-timer && \
    systemctl enable btrfsmaintenance-refresh.path && \
    grep -qx 'BTRFS_BALANCE_MOUNTPOINTS="/var"' /etc/sysconfig/btrfsmaintenance && \
    grep -qx 'BTRFS_SCRUB_MOUNTPOINTS="/var"' /etc/sysconfig/btrfsmaintenance && \
    grep -qx 'OnCalendar=weekly' /etc/systemd/system/btrfs-balance.timer.d/schedule.conf && \
    grep -qx 'OnCalendar=monthly' /etc/systemd/system/btrfs-scrub.timer.d/schedule.conf && \
    systemctl is-enabled -q btrfs-balance.timer btrfs-scrub.timer btrfsmaintenance-refresh.path && \
    ! systemctl is-enabled -q btrfs-trim.timer && \
    ! systemctl is-enabled -q btrfs-defrag.timer

# ── v4l2loopback (virtual camera) ─────────────────────────────────────────────
# Out-of-tree kmod: pulled prebuilt+signed from ublue akmods (main-N tracks the
# silverblue-main:N kernel). ublue-os-akmods-addons (signing key/repos) already
# ships in the base image, so we install only the kmod and its -common sibling.
# dnf, not rpm-ostree: the kmod RPM carries no package signature and the
# -common one is signed by RPM Fusion's unimported key. From Fedora 45 rpm
# enforces signatures (%_pkgverify_level all) and rpm-ostree refuses both, while
# dnf5 does not check local files it is handed (ublue's own images install
# akmods the same way). What vouches for the module instead is its kernel
# signature: "ublue kernel" is the key Secure Boot already trusts on the host,
# and anything else would install fine and then never load.
# The kernel is excluded because akmods:main-N can be rebuilt for a newer kernel
# before silverblue-main:N ships it, and dnf (unlike rpm-ostree) would then
# satisfy the kmod's kernel-uname-r by replacing the base kernel with one the
# base never built an initramfs for. Excluded, the install fails until the two
# agree again, which is the outcome wanted.
# The kmod's kernel-uname-r requirement only proves the RPM installed; the
# checks after it prove the module the image boots is built for the base
# image's one kernel (vermagic) and that modules-load.d can find it
# (modules.dep), since a mismatch otherwise surfaces only as a missing camera
# after a reboot.
COPY --from=akmods /rpms/ /tmp/akmods-rpms/
RUN KVER=$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core) && \
    test "$(printf '%s\n' "${KVER}" | wc -l)" -eq 1 && \
    dnf -y install --exclude='kernel*' \
      /tmp/akmods-rpms/kmods/kmod-v4l2loopback*.rpm \
      /tmp/akmods-rpms/common/v4l2loopback-*.rpm && \
    dnf clean all && \
    rm -rf /tmp/akmods-rpms && \
    test "$(rpm -q --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' kernel-core)" = "${KVER}" && \
    KO=$(find "/usr/lib/modules/${KVER}/extra" -name 'v4l2loopback.ko*') && \
    test -n "${KO}" && \
    modinfo -F vermagic "${KO}" | grep -q "^${KVER} " && \
    test "$(modinfo -F signer "${KO}")" = "ublue kernel" && \
    grep -q 'v4l2loopback\.ko' "/usr/lib/modules/${KVER}/modules.dep"

# ── buoy-wm (packaged login session) ──────────────────────────────────────────
# A GitHub release asset, not a COPR package (buoy-wm ADR-011: RPL keeps buoy
# out of Fedora proper, and no COPR project exists). Pinned by version *and*
# digest rather than releases/latest so the image definition names the exact
# bytes it ships; a bump is an edit to BUOY_VERSION, BUOY_RELEASE and
# BUOY_SHA256, nothing else.
# The spec's hard dependencies (river, systemd, dbus-tools) are already in the
# image. foot is named explicitly: the packaged session (buoy.desktop →
# river -c /usr/libexec/buoy-wm/buoy-session) never sources a shell profile,
# so Homebrew's foot is invisible to it and buoy's default terminal = "foot"
# must be in /usr/bin — otherwise every tag's pinned terminal and Super+Return
# fail silently, the failure the hand-written river/init works around with
# brew shellenv. Installed with dnf, which honours install_weak_deps=False, so
# none of buoy's or foot's Recommends come along; every one of them is in the
# base image or installed explicitly elsewhere in this file (zellij as the
# musl binary). dnf rather than rpm-ostree because the RPM is unsigned and,
# from Fedora 45, rpm-ostree refuses it; the digest check is what vouches for
# it, since dnf skips signature checks on a file it is handed. The dist tag and arch come
# from the base image, as the COPR repo URLs do above, so a Fedora bump 404s
# on a missing asset instead of silently layering last release's RPM; the
# digest still has to change by hand. Story 5.4 is where the RPM gains a
# per-release name. The retry covers the weekly cron build, which has no
# layer cache to fall back on. The final test guards the exact failure the
# session cannot report: no /usr/bin/foot, or no session entry for greetd.
RUN source /etc/os-release && \
    BUOY_VERSION=1.0.0-rc.3 && \
    BUOY_RELEASE=1 && \
    BUOY_RPM="buoy-wm-${BUOY_VERSION}-${BUOY_RELEASE}.fc${VERSION_ID}.$(uname -m).rpm" && \
    BUOY_SHA256=956fa64155d671b08a26579376a4471f59da7d27385e3771b39e61c55d3448d7 && \
    curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 -o "/tmp/${BUOY_RPM}" \
      "https://github.com/nkbooth/buoy-wm/releases/download/v${BUOY_VERSION}/${BUOY_RPM}" && \
    echo "${BUOY_SHA256}  /tmp/${BUOY_RPM}" | sha256sum -c - && \
    dnf -y install foot "/tmp/${BUOY_RPM}" && \
    dnf clean all && \
    rm -f "/tmp/${BUOY_RPM}" && \
    test -x /usr/bin/foot && \
    test -f /usr/share/wayland-sessions/buoy.desktop

# ── Overlay files ─────────────────────────────────────────────────────────────
COPY config/files/etc/ /etc/
COPY config/files/usr/ /usr/

# oo7-daemon (F45's Secret Service) starts only when pam_oo7 is handed a login
# password or when its unit is enabled, and oo7 ships no D-Bus activation file
# the way gnome-keyring did. A FIDO2 login (pam_u2f) hands over no password, so
# nothing ever owned org.freedesktop.secrets and 1Password could not save. The
# overlaid activation file starts the daemon on the first secret request, which
# then prompts to unlock. On demand rather than enabled at default.target,
# because that runs before the compositor's environment reaches the user
# manager and the unlock prompt never shows (oo7 #717). The rpm -qf test fails
# the build once a package ships this file, so the overlay gets dropped then.
RUN F=/usr/share/dbus-1/services/org.freedesktop.secrets.service && \
    grep -qx 'Name=org.freedesktop.secrets' "${F}" && \
    grep -qx 'SystemdService=dbus-org.freedesktop.secrets.service' "${F}" && \
    test -x "$(sed -n 's/^Exec=//p' "${F}")" && \
    test "$(readlink -f /usr/lib/systemd/user/dbus-org.freedesktop.secrets.service)" = \
      /usr/lib/systemd/user/oo7-daemon.service && \
    ! rpm -qf "${F}" >/dev/null 2>&1

# The base image ships policy.json whole (no ublue merge script), so an overlay
# copy would drop its ublue-os/toolbx entries and go stale on every base bump.
# Patch it in place instead; without this entry the image falls to the default
# insecureAcceptAnything and rpm-ostree pulls it unverified.
# Both keys are trusted so CI can move to the RSA one without locking out hosts
# still on an older image. RSA because the host's verifier
# rejects P-384 signatures made by cosign v3.
RUN jq '.transports.docker["ghcr.io/nkbooth/framework"] = [{"type": "sigstoreSigned", "keyPaths": ["/etc/pki/containers/nkbooth-framework.pub", "/etc/pki/containers/nkbooth-framework-rsa.pub"], "signedIdentity": {"type": "matchRepository"}}]' \
      /etc/containers/policy.json > /tmp/policy.json && \
    mv /tmp/policy.json /etc/containers/policy.json && \
    jq -e '.transports.docker["ghcr.io/nkbooth/framework"][0] | .type == "sigstoreSigned" and (.keyPaths | length) == 2' \
      /etc/containers/policy.json && \
    test -f /etc/pki/containers/nkbooth-framework.pub && \
    test -f /etc/pki/containers/nkbooth-framework-rsa.pub

# containers-common moved Red Hat registries to sigstore attachments, but the
# base image's whole-file policy.json still demands GPG signedBy with a key that
# no longer ships, so every UBI pull is refused. Take Fedora's own entries.
RUN jq --slurpfile up /usr/share/containers/policy.json \
      '.transports.docker |= . + ($up[0].transports.docker | with_entries(select(.key == "registry.access.redhat.com" or .key == "registry.redhat.io")))' \
      /etc/containers/policy.json > /tmp/policy.json && \
    mv /tmp/policy.json /etc/containers/policy.json && \
    jq -e '[.transports.docker["registry.access.redhat.com","registry.redhat.io"][0].type] == ["sigstoreSigned","sigstoreSigned"]' \
      /etc/containers/policy.json && \
    test -f /etc/pki/sigstore/SIGSTORE-redhat-release3 && \
    test -f /etc/pki/sigstore/REKOR-signing-key

# kanshi's unit is WantedBy=graphical-session.target, which buoy-session.target
# binds to, but Fedora ships it disabled: without this enable the panel stays
# on when docked under the packaged session, which never runs river/init.
# systemd-sysusers.service never runs on ostree (/usr's mtime is pinned, so
# ConditionNeedsUpdate=/etc stays false); onepassword-sysusers applies just the
# 1Password groups on every boot instead.
# clipse's listeners are this image's own units, so nothing enables them but us.
# homelab-backup.timer fails loudly until /etc/rustic/backup.toml is deployed,
# which is intended: a silently skipped backup is worse than a red unit.
RUN systemctl --global enable yubikey-touch-detector.service && \
    systemctl --global enable clipse-text.service clipse-image.service && \
    systemctl --global enable brew-upgrade.timer && \
    systemctl --global enable kanshi.service && \
    systemctl enable onepassword-sysusers.service && \
    systemctl enable homelab-backup.timer && \
    test -x /usr/bin/homelab-backup-pre && \
    test -x /usr/libexec/homelab-backup/dotnet-bin-globs

# ostree container commit is deprecated; lint once here so bootc-incompatible
# state fails the build, not the boot. The rm drops dnf/rpm leftovers that would
# only seed fresh installs. Skipped: var-tmpfiles, because what it still lists
# are RPM-owned /var dirs (libvirt, swtpm, tailscale) that their daemons create
# at runtime; nonempty-run-tmp, because /run and /tmp are tmpfs at boot and the
# dnf, SELinux and rpm-ostree scriptlets that litter them change every base bump.
RUN rm -rf /var/lib/dnf /var/lib/rpm-state /var/log/dnf5.log* && \
    bootc container lint --fatal-warnings --skip var-tmpfiles --skip nonempty-run-tmp
