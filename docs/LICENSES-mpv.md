# Open-source licences and rebuilding with a modified mpv

The tvOS app plays video with [mpv](https://mpv.io) through
[MPVKit](https://github.com/mpvkit/MPVKit) (the `MPVKit` product, the LGPL build,
pinned to version 1.1.1 in `project.yml`). Settings > Licenses lists every
bundled library with its licence text; the texts live in
`Sashimi/Resources/Licenses/`.

## Static linking and your right to replace the libraries

MPVKit's xcframeworks are static archives, so mpv, FFmpeg, libplacebo, libass,
GnuTLS, Nettle, GMP and the other libraries are statically linked into the
Sashimi executable. Several of them are LGPL (mpv, FFmpeg, libplacebo, FriBidi,
libbluray; GnuTLS, Nettle and GMP under LGPLv3). Sashimi's own source is public
under the MIT licence at <https://github.com/bitstorm-labs/sashimi-apple>, so
anyone can rebuild the app against a modified copy of these libraries.

## Rebuilding with a modified MPVKit or libmpv

1. Clone the repository and install XcodeGen.
2. Fork MPVKit (<https://github.com/mpvkit/MPVKit>) and rebuild the libraries you
   want to change with its build scripts (`make build`, see its README), or edit
   the library sources it fetches. This produces new `*.xcframework` files.
3. Point the package at your fork. In `project.yml`, change the `MPVKit` package
   entry to your fork's URL and tag (or a local `path:`), then run
   `xcodegen generate`.
4. Build the `Sashimi` scheme for tvOS in Xcode and run it on your own Apple TV
   with your own signing team.

The Apple-only player (default) does not use any of these libraries.
