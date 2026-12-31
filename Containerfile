# syntax=docker/dockerfile:1.7
# Dakota + pinned GlobalProtect SAML NetworkManager plugin.
# Update GPCLIENT_REF and GPCLIENT_COMMIT together; review FDSDK_IMAGE
# against Dakota's freedesktop-sdk.bst junction before changing it.
ARG BASE_IMAGE=ghcr.io/projectbluefin/dakota:stable
ARG FDSDK_IMAGE=docker.io/freedesktopsdk/sdk:26.08-x86_64
ARG RUST_IMAGE=docker.io/library/rust:1.91-slim
ARG GPCLIENT_REPO=https://github.com/WMP/GlobalProtect-SAML-NetworkManager.git
ARG GPCLIENT_REF=v2.0.1
ARG GPCLIENT_COMMIT=fea5b5e66152c73335c54f9028295e2a26534345
ARG SDBUS_VERSION=0.14.3
ARG SDBUS_SHA256=4ec4fa4108629bae5ab2775e5575b0251fdb555d4a3613c9ddb37fc73f882983

FROM ${RUST_IMAGE} AS rust

FROM ${FDSDK_IMAGE} AS gpclient-src
ARG GPCLIENT_REPO
ARG GPCLIENT_REF
ARG GPCLIENT_COMMIT
RUN git clone --branch "${GPCLIENT_REF}" --depth 1 \
        --recurse-submodules --shallow-submodules "${GPCLIENT_REPO}" /src && \
    test "$(git -C /src rev-parse HEAD)" = "${GPCLIENT_COMMIT}"

FROM gpclient-src AS gpclient-builder
ARG SDBUS_VERSION
ARG SDBUS_SHA256
COPY --from=rust /usr/local/cargo /usr/local/cargo
COPY --from=rust /usr/local/rustup /usr/local/rustup
ENV CARGO_HOME=/usr/local/cargo \
    RUSTUP_HOME=/usr/local/rustup \
    PATH=/usr/local/cargo/bin:${PATH}
WORKDIR /src/external/GlobalProtect-openconnect
RUN export RUSTUP_TOOLCHAIN="$(rustup default | cut -d' ' -f1)" && \
    cargo build --locked --release --no-default-features -p gpclient && \
    cargo build --locked --release --no-default-features -p gpauth && \
    install -D -m 755 target/release/gpclient /out/usr/bin/gpclient && \
    install -D -m 755 target/release/gpauth /out/usr/bin/gpauth
WORKDIR /src
RUN curl -fsSL --retry 3 -o /tmp/sdbus.tar.gz \
        "https://files.pythonhosted.org/packages/source/s/sdbus/sdbus-${SDBUS_VERSION}.tar.gz" && \
    echo "${SDBUS_SHA256} /tmp/sdbus.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/sdbus.tar.gz -C /tmp && \
    python3 -m pip install --no-deps --no-build-isolation --no-index \
        --no-compile --root /out --prefix /usr "/tmp/sdbus-${SDBUS_VERSION}" && \
    make install-mo MO_DOMAIN=NetworkManager-gpclient DESTDIR=/out

FROM registry.fedoraproject.org/fedora:44 AS gnome-editor-builder
RUN dnf install -y --repo=fedora --setopt=install_weak_deps=False \
        gcc make pkgconf-pkg-config glib2-devel NetworkManager-libnm-devel \
        gtk3-devel gtk4-devel libnma-devel libnma-gtk4-devel && \
    dnf clean all
COPY --from=gpclient-src /src/plugins/gnome /src
RUN make -C /src all MULTIARCH=x86_64-linux-gnu CFLAGS="-O2 -g0" && \
    test -f /src/libnm-gtk4-vpn-plugin-gpclient-editor.so

FROM ${BASE_IMAGE}
ARG NM_PLUGIN_DIR=/usr/lib/x86_64-linux-gnu/NetworkManager
COPY --from=gpclient-builder /out/ /
COPY --from=gnome-editor-builder \
    /src/libnm-vpn-plugin-gpclient.so \
    /src/libnm-vpn-plugin-gpclient-editor.so \
    /src/libnm-gtk4-vpn-plugin-gpclient-editor.so \
    ${NM_PLUGIN_DIR}/
COPY --from=gpclient-src /src /tmp/gpclient-src

RUN set -eux; \
    src=/tmp/gpclient-src; \
    test -d "${NM_PLUGIN_DIR}"; \
    install -D -m 644 "$src/plugins/gnome/nm-gpclient-service.name" \
        /usr/lib/NetworkManager/VPN/nm-gpclient-service.name; \
    install -D -m 755 "$src/service/nm-gpclient-service.py" \
        /usr/lib/NetworkManager/nm-gpclient-service; \
    install -D -m 755 "$src/config/gpclient-nm-script" \
        /usr/lib/NetworkManager/gpclient-nm-script; \
    install -d /usr/libexec/NetworkManager; \
    ln -sf /usr/lib/NetworkManager/nm-gpclient-service \
        /usr/libexec/NetworkManager/gpclient-nm-service; \
    install -D -m 755 "$src/scripts/browser-wrapper.sh" /usr/libexec/gpclient/browser-wrapper; \
    install -D -m 755 "$src/scripts/edge-wrapper.sh" /usr/libexec/gpclient/edge-wrapper; \
    install -D -m 755 "$src/auth-dialog/nm-gpclient-auth-dialog.py" \
        /usr/libexec/nm-gpclient-auth-dialog; \
    ln -sf "${NM_PLUGIN_DIR}/libnm-vpn-plugin-gpclient-editor.so" /usr/lib/libnm-gpclient-properties; \
    install -D -m 755 "$src/config/90-gpclient-routing" /etc/vpnc/connect.d/90-gpclient-routing; \
    install -D -m 755 "$src/config/90-gpclient-routing" /etc/vpnc/disconnect.d/90-gpclient-routing; \
    install -D -m 755 "$src/config/gpclient-nm-notify" /etc/vpnc/post-connect.d/90-gpclient-notify; \
    install -D -m 755 "$src/config/gpclient-nm-notify" /etc/vpnc/reconnect.d/90-gpclient-notify; \
    install -D -m 644 "$src/config/nm-gpclient.conf" /usr/share/dbus-1/system.d/nm-gpclient.conf; \
    install -D -m 644 "$src/config/org.freedesktop.NetworkManager.gpclient.service" \
        /usr/share/dbus-1/system-services/org.freedesktop.NetworkManager.gpclient.service; \
    install -D -m 644 "$src/config/nm-gpclient.service" /usr/lib/systemd/system/nm-gpclient.service; \
    install -D -m 644 "$src/LICENSE" /usr/share/licenses/network-manager-gpclient/LICENSE; \
    install -D -m 644 "$src/external/GlobalProtect-openconnect/LICENSE" \
        /usr/share/licenses/network-manager-gpclient/LICENSE.GPL-3.0; \
    rm -rf "$src"; \
    missing="$(ldd /usr/bin/gpclient /usr/bin/gpauth \
        "${NM_PLUGIN_DIR}"/libnm-*gpclient*.so \
        /usr/lib/python3*/site-packages/sdbus/sd_bus_internals*.so | grep 'not found' || true)"; \
    if [ -n "$missing" ]; then echo "Unresolved libraries:" >&2; echo "$missing" >&2; exit 1; fi; \
    python3 -c 'import sdbus'; \
    python3 -c 'import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk'; \
    test -x /usr/share/vpnc-scripts/vpnc-script; \
    gpclient --version

# Install a system-wide callback handler. Preserve the base image's MIME
# defaults: use a separate administrator override in /etc/xdg/mimeapps.list
# and edit only the relevant key, without replacing unrelated entries.
RUN set -eux; \
    install -d -m 755 /usr/share/applications /etc/xdg; \
    printf '%s\n' \
      '[Desktop Entry]' \
      'Type=Application' \
      'Name=GlobalProtect SAML Callback' \
      'Comment=Handles GlobalProtect browser authentication callbacks' \
      'Exec=/usr/bin/gpclient launch-gui %u' \
      'MimeType=x-scheme-handler/globalprotectcallback;' \
      'NoDisplay=true' \
      'Terminal=false' \
      > /usr/share/applications/gpgui.desktop; \
    chmod 644 /usr/share/applications/gpgui.desktop; \
    python3 -c 'import configparser,pathlib; p=pathlib.Path("/etc/xdg/mimeapps.list"); c=configparser.ConfigParser(interpolation=None,strict=False,delimiters=("=",)); c.optionxform=str; c.read(p); section="Default Applications"; c.add_section(section) if not c.has_section(section) else None; c.set(section,"x-scheme-handler/globalprotectcallback","gpgui.desktop"); f=p.open("w"); c.write(f,space_around_delimiters=False); f.close()'; \
    if command -v update-desktop-database >/dev/null 2>&1; then \
      update-desktop-database /usr/share/applications; \
    fi; \
    gpclient launch-gui --help > /tmp/gpclient-callback-help.txt; \
    grep -q 'CALLBACK' /tmp/gpclient-callback-help.txt; \
    grep -q 'globalprotectcallback' /usr/share/applications/gpgui.desktop; \
    grep -Fxq 'Exec=/usr/bin/gpclient launch-gui %u' /usr/share/applications/gpgui.desktop; \
    grep -q '^x-scheme-handler/globalprotectcallback=gpgui.desktop$' /etc/xdg/mimeapps.list; \
    if command -v desktop-file-validate >/dev/null 2>&1; then \
      desktop-file-validate /usr/share/applications/gpgui.desktop; \
    fi; \
    rm -f /tmp/gpclient-callback-help.txt

# GNOME shows IMAGE_VERSION as OS Build; leave Dakota's VERSION_ID intact.
ARG ISCTE_BUILD_VERSION
RUN set -eu; \
    case "${ISCTE_BUILD_VERSION:-}" in \
      [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;; \
      *) echo 'Set ISCTE_BUILD_VERSION to the UTC build date (YYYYMMDD)' >&2; exit 1 ;; \
    esac; \
    sed -i '/^IMAGE_VERSION=/d' /usr/lib/os-release; \
    printf '\nIMAGE_VERSION="%s"\n' "$ISCTE_BUILD_VERSION" >> /usr/lib/os-release
LABEL org.opencontainers.image.version="${ISCTE_BUILD_VERSION}"
