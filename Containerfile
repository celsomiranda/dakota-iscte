# syntax=docker/dockerfile:1.7
#
# Standard Dakota plus the GlobalProtect SAML NetworkManager VPN plugin
# (https://github.com/WMP/GlobalProtect-SAML-NetworkManager), built from a
# pinned upstream release and layered onto the published Dakota image.
#
# Dakota is not Fedora: it is built from freedesktop-sdk/gnome-build-meta and
# ships e.g. libxml2.so.16 and nettle 4 (libhogweed.so.7). Upstream's Fedora
# RPMs therefore do not run on it. Everything that links those libraries is
# built in the freedesktop-sdk SDK image of the same release Dakota's
# elements/freedesktop-sdk.bst junction tracks. Bump FDSDK_IMAGE together with
# that junction; the final stage fails the build if a library no longer
# resolves in the Dakota base.

ARG BASE_IMAGE=ghcr.io/projectbluefin/dakota:stable
ARG FDSDK_IMAGE=docker.io/freedesktopsdk/sdk:26.08-x86_64
ARG RUST_IMAGE=docker.io/library/rust:1.91-slim

ARG GPCLIENT_REPO=https://github.com/WMP/GlobalProtect-SAML-NetworkManager.git
ARG GPCLIENT_REF=v2.0.1
ARG GPCLIENT_COMMIT=fea5b5e66152c73335c54f9028295e2a26534345
# Same python-sdbus upstream bundles in its RPMs (rpm/sources).
ARG SDBUS_VERSION=0.14.3
ARG SDBUS_SHA256=4ec4fa4108629bae5ab2775e5575b0251fdb555d4a3613c9ddb37fc73f882983

FROM ${RUST_IMAGE} AS rust

# ---------------------------------------------------------------------
# gpclient-src — the pinned plugin release with its submodules
# (GlobalProtect-openconnect, which in turn vendors openconnect + libxml2).
# ---------------------------------------------------------------------
FROM ${FDSDK_IMAGE} AS gpclient-src
ARG GPCLIENT_REPO
ARG GPCLIENT_REF
ARG GPCLIENT_COMMIT
RUN git clone --branch "${GPCLIENT_REF}" --depth 1 \
        --recurse-submodules --shallow-submodules "${GPCLIENT_REPO}" /src && \
    test "$(git -C /src rev-parse HEAD)" = "${GPCLIENT_COMMIT}"

# ---------------------------------------------------------------------
# gpclient-builder — gpclient, gpauth, python-sdbus and the translations,
# built against Dakota's own freedesktop-sdk libraries.
#
# The webview-auth feature (Tauri + webkit2gtk-4.1 headers, not in the SDK)
# is left out: the NetworkManager service always starts gpclient with
# --browser, so SAML sign-in happens in the user's browser.
# ---------------------------------------------------------------------
FROM gpclient-src AS gpclient-builder
ARG SDBUS_VERSION
ARG SDBUS_SHA256
COPY --from=rust /usr/local/cargo /usr/local/cargo
COPY --from=rust /usr/local/rustup /usr/local/rustup
ENV CARGO_HOME=/usr/local/cargo \
    RUSTUP_HOME=/usr/local/rustup \
    PATH=/usr/local/cargo/bin:${PATH}
WORKDIR /src/external/GlobalProtect-openconnect
# rust-toolchain.toml asks for channel "1.91"; use the toolchain already in
# RUST_IMAGE instead of letting rustup download another one.
RUN export RUSTUP_TOOLCHAIN="$(rustup default | cut -d' ' -f1)" && \
    cargo build --locked --release --no-default-features -p gpclient && \
    cargo build --locked --release --no-default-features -p gpauth && \
    install -D -m 755 target/release/gpclient /out/usr/bin/gpclient && \
    install -D -m 755 target/release/gpauth /out/usr/bin/gpauth
WORKDIR /src
RUN curl -fsSL --retry 3 -o /tmp/sdbus.tar.gz \
        "https://files.pythonhosted.org/packages/source/s/sdbus/sdbus-${SDBUS_VERSION}.tar.gz" && \
    echo "${SDBUS_SHA256}  /tmp/sdbus.tar.gz" | sha256sum -c - && \
    tar -xzf /tmp/sdbus.tar.gz -C /tmp && \
    python3 -m pip install --no-deps --no-build-isolation --no-index \
        --no-compile --root /out --prefix /usr "/tmp/sdbus-${SDBUS_VERSION}" && \
    make install-mo MO_DOMAIN=NetworkManager-gpclient DESTDIR=/out

# ---------------------------------------------------------------------
# gnome-editor-builder — the GTK3/GTK4 connection editor plugins. They link
# only libnm, libnma(-gtk4), GTK and GLib, whose sonames Dakota shares; the
# freedesktop-sdk SDK has no libnm/libnma/GTK4 headers. Only the frozen
# release repo is used: headers are all that is needed, and it does not
# move under the build like "updates" does.
# ---------------------------------------------------------------------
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

# Same file layout as upstream's Debian/RPM packages (debian/rules), with
# the NetworkManager plugin libraries in Dakota's multiarch directory. The
# closing checks fail the build, not a user's machine, if anything stops
# matching the base.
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
