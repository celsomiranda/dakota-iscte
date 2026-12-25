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

## Image publication

[Build and publish](./.github/workflows/build.yml) builds one image. Pull
requests only build; runs on `main` can publish `:testing`, sign its digest,
and attest its SBOM. [Promote stable](./.github/workflows/promote-stable.yml)
verifies the signature before copying that exact digest to `:stable`.

Before enabling publication, configure `SIGNING_SECRET` and `COSIGN_PASSWORD`
in GitHub Actions and add the corresponding public key as `cosign.pub` at the
repository root. Never commit the private key.
