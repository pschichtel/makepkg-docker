ARG TARGETARCH

# x86_64: the official Arch Linux image
FROM ghcr.io/archlinux/archlinux:base-devel@sha256:1df16287618214a4c886e3a8c37b495e0fabd0f1d2403f8f284be962af0eb058 AS base-amd64

# aarch64: Arch Linux has no official image (or port), so an equivalent of the base-devel image is bootstrapped
# from the official Arch Linux ARM root filesystem.
FROM --platform=$BUILDPLATFORM docker.io/library/alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS alarm-download
RUN apk add --no-cache curl gnupg libarchive-tools
COPY archlinuxarm/build-system.asc /build-system.asc
# The files are only available via plain HTTP and change in place, the signature is what makes them trustworthy.
RUN url="http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz" \
 && gpg --dearmor -o /build-system.gpg /build-system.asc \
 && curl -fsSL --retry 5 -o /rootfs.tar.gz "$url" \
 && curl -fsSL --retry 5 -o /rootfs.tar.gz.sig "$url.sig" \
 && gpgv --keyring /build-system.gpg /rootfs.tar.gz.sig /rootfs.tar.gz \
 && mkdir /rootfs \
 && bsdtar -xpf /rootfs.tar.gz -C /rootfs --exclude './boot/*' --exclude './usr/lib/firmware/*' --exclude './usr/lib/modules/*' \
 && rm /rootfs.tar.gz

# The upstream root filesystem targets real devices (kernel, firmware, default users, ...), so it is only used to
# install a clean system. This mirrors https://gitlab.archlinux.org/archlinux/archlinux-docker
FROM scratch AS alarm-bootstrap
COPY --from=alarm-download /rootfs/ /
COPY archlinuxarm/noextract.conf /noextract.conf
RUN pacman-key --init \
 && pacman-key --populate archlinuxarm \
 && mkdir -p /rootfs/var/lib/pacman /rootfs/etc/pacman.d /no-hooks \
 && for hook in /usr/share/libalpm/hooks/*.hook; do ln -s /dev/null "/no-hooks/${hook##*/}"; done \
 && cp /etc/pacman.d/mirrorlist /rootfs/etc/pacman.d/mirrorlist \
 && sed 's/^#DisableSandboxFilesystem/DisableSandboxFilesystem/' /etc/pacman.conf > /rootfs/etc/pacman.conf \
 && cat /noextract.conf >> /rootfs/etc/pacman.conf \
 && pacman -Sy -r /rootfs --config /rootfs/etc/pacman.conf --hookdir /no-hooks --disable-sandbox --noscriptlet --noconfirm \
      base base-devel archlinuxarm-keyring \
 && rm -Rf /rootfs/var/cache/pacman/pkg/* /rootfs/var/lib/pacman/sync/*

FROM scratch AS base-arm64
COPY --from=alarm-bootstrap /rootfs/ /
# - pacman's syscall filter can't be installed under qemu user emulation, so it is disabled to keep the image usable there
# - the private part of the pacman keyring must not be shared by everyone using the image, so it is removed
RUN ln -sf ../usr/lib/os-release /etc/os-release \
 && echo 'LANG=C.UTF-8' > /etc/locale.conf \
 && sed -i 's/^#DisableSandboxSyscalls/DisableSandboxSyscalls/' /etc/pacman.conf \
 && ldconfig \
 && update-ca-trust \
 && systemd-sysusers \
 && sed -i 's/^root::/root:!:/' /etc/shadow \
 && pacman-key --init \
 && pacman-key --populate archlinuxarm \
 && { gpgconf --homedir /etc/pacman.d/gnupg --kill all || true; } \
 && rm -Rf /etc/pacman.d/gnupg/openpgp-revocs.d /etc/pacman.d/gnupg/private-keys-v1.d /etc/pacman.d/gnupg/pubring.gpg~ /etc/pacman.d/gnupg/S.*
ENV LANG=C.UTF-8
CMD ["/usr/bin/bash"]

FROM base-$TARGETARCH

RUN pacman -Syu --noconfirm \
 && pacman -S --needed --noconfirm sudo curl git \
 && pacman -Sccc --noconfirm

RUN echo "%wheel ALL=(ALL:ALL) NOPASSWD: ALL" > /etc/sudoers.d/wheel

ARG USERNAME="builder"
ARG HOME="/home/$USERNAME"
RUN useradd -d "$HOME" -m "$USERNAME" \
 && gpasswd -a "$USERNAME" wheel

USER "$USERNAME"
WORKDIR "$HOME"

RUN dir="$(mktemp -d)" \
 && pkg="yay" \
 && git clone "https://aur.archlinux.org/$pkg.git" "$dir" \
 && pushd "$dir" \
 && makepkg --sync --rmdeps --noconfirm \
 && sudo pacman -U --noconfirm "$pkg"-*.pkg.tar.* \
 && popd \
 && rm -Rf "$dir" "$HOME/.cache" \
 && sudo rm -Rf /var/cache/pacman/pkg

ARG OUTPUT_DIR="/packages"
USER "root"
RUN mkdir "$OUTPUT_DIR" \
 && chown "$USERNAME:$USERNAME" "$OUTPUT_DIR"
COPY makepkg.conf /etc/makepkg.conf.d/z-makepkg.conf
USER "$USERNAME"
VOLUME "$OUTPUT_DIR"
