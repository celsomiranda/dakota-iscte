# Dakota ISCTE

Standard [Dakota](https://github.com/projectbluefin/dakota) plus the
[GlobalProtect SAML NetworkManager plugin](https://github.com/WMP/GlobalProtect-SAML-NetworkManager)
for Palo Alto GlobalProtect VPNs with SAML/SSO sign-in.

## What the image adds

The [Containerfile](./Containerfile) builds a pinned plugin release
(`GPCLIENT_REF`/`GPCLIENT_COMMIT`) and layers it onto
`ghcr.io/projectbluefin/dakota:stable`:

- `gpclient`, `gpauth` and the bundled `python-sdbus`, built in the
  freedesktop-sdk SDK image (`FDSDK_IMAGE`) that matches Dakota's runtime
  libraries. Upstream's Fedora RPMs do not run on Dakota because Dakota ships
  different libxml2 and nettle sonames.
- The GTK3/GTK4 connection editors, built in Fedora 44. They link only libnm,
  libnma, GTK and GLib.
- The NetworkManager service, auth dialog, browser wrappers, vpnc hooks,
  D-Bus policy and systemd unit, in the same layout as upstream's packages.

Add a connection under **Settings → Network → VPN → GlobalProtect**. Sign-in
opens in a browser; the embedded webview (`webview-auth`) is not built.

When Dakota moves to a new freedesktop-sdk release (its
`elements/freedesktop-sdk.bst` junction), bump `FDSDK_IMAGE` with it. The last
build step fails if any plugin library no longer resolves in the base image.

## Plugin updates

[check-upstream.sh](./check-upstream.sh) tracks the plugin's semver release
tags. Each release declares its own dependencies: `rpm/sources` pins
python-sdbus and the vendored GlobalProtect-openconnect submodule's
`rust-toolchain.toml` pins the Rust channel.

- `./check-upstream.sh` reports the pinned and latest releases.
- `./check-upstream.sh --verify` fails unless `GPCLIENT_REF` still resolves to
  `GPCLIENT_COMMIT` and `SDBUS_VERSION`, `SDBUS_SHA256` and `RUST_IMAGE` match
  what that release declares.
- `./check-upstream.sh --apply` moves all of those pins to the latest release
  together.

[Update plugin pins](./.github/workflows/update-pins.yml) runs daily before
the image build. On a new release it pushes `update/gpclient-<tag>`, opens or
refreshes a pull request, closes pull requests for older releases, and
dispatches the image build on that branch. Closing an update pull request
without merging declines that release. Pull requests opened with
`GITHUB_TOKEN` do not start `pull_request` runs on their own, which is why the
build is dispatched; enable **Settings → Actions → General → Allow GitHub
Actions to create and approve pull requests** so the workflow can open them.

## Image publication

[Build and publish](./.github/workflows/build.yml) builds one image. Every run
verifies the plugin pins, runs `bootc container lint`, and runs
[tests/validate-image.sh](./tests/validate-image.sh) in the built image: the
NetworkManager descriptor targets and every plugin library must resolve, and
the `globalprotectcallback` URI scheme must resolve through GIO to
`gpclient launch-gui`. Pull requests and update branches only build; runs on
`main` can publish `:testing`, sign its digest,
and attest its SBOM. [Promote stable](./.github/workflows/promote-stable.yml)
verifies the signature before copying that exact digest to `:stable`.

GNOME Settings (**System → About → OS Build**) and `bootc status` show the
Dakota ISCTE build date in UTC (`YYYYMMDD`). The upstream Dakota release is
still recorded in `VERSION_ID` in `/etc/os-release`. For a local build, pass
the same date format:

```sh
podman build --pull=always --build-arg ISCTE_BUILD_VERSION="$(date -u +%Y%m%d)" -t dakota-iscte:local .
```

Before enabling publication, configure `SIGNING_SECRET` and `COSIGN_PASSWORD`
in GitHub Actions and add the corresponding public key as `cosign.pub` at the
repository root. Never commit the private key.
