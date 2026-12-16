# Open-source licences and rebuilding with a modified mpv

The tvOS app plays video with [mpv](https://mpv.io) through
[MPVKit](https://github.com/mpvkit/MPVKit) (the `MPVKit` product, the LGPL build,
pinned to version 1.1.1 in `project.yml`). Settings > Licenses lists every
bundled library with its licence text; the texts live in
`Sashimi/Resources/Licenses/`.

## Bundled libraries and the licence text shipped for each

Versions are the ones MPVKit 1.1.1 pins in its build scripts. Each text is the
upstream file at that tag, unmodified apart from uavs3d's re-encoding to UTF-8 (`Sashimi/Resources/Licenses/<name>.txt`).

| Library | Version / tag | Licence | Text shipped from |
|---|---|---|---|
| mpv | `v0.42.0` | LGPL-2.1-or-later | <https://github.com/mpv-player/mpv/blob/v0.42.0/LICENSE.LGPL> |
| FFmpeg (LGPL build) | `n9.1` | LGPL-3.0-or-later | <https://github.com/FFmpeg/FFmpeg/blob/n9.1/COPYING.LGPLv3> |
| libplacebo | `v7.387.0` | LGPL-2.1-or-later | <https://github.com/haasn/libplacebo/blob/v7.387.0/LICENSE> |
| libass | `0.17.5` | ISC | <https://github.com/libass/libass/blob/0.17.5/COPYING> |
| MoltenVK | `v1.4.2` | Apache-2.0 | <https://github.com/KhronosGroup/MoltenVK/blob/v1.4.2/LICENSE> |
| FreeType | `VER-2-14-3` | FTL | <https://github.com/freetype/freetype/blob/VER-2-14-3/docs/FTL.TXT> |
| FriBidi | `v1.0.16` | LGPL-2.1-or-later | <https://github.com/fribidi/fribidi/blob/v1.0.16/COPYING> |
| HarfBuzz | `14.2.0` | MIT ("Old MIT") | <https://github.com/harfbuzz/harfbuzz/blob/14.2.0/COPYING> |
| libunibreak | `libunibreak_6_1` | Zlib | <https://github.com/adah1972/libunibreak/blob/libunibreak_6_1/LICENCE> |
| uchardet | `v0.0.8` | MPL-1.1 (tri-licensed with GPL-2.0-or-later and LGPL-2.1-or-later; the MPL text is shipped) | <https://gitlab.freedesktop.org/uchardet/uchardet/-/blob/v0.0.8/COPYING> |
| libbluray | `1.4.0` | LGPL-2.1-or-later | <https://code.videolan.org/videolan/libbluray/-/blob/1.4.0/COPYING> |
| Little CMS | `lcms2.17` | MIT | <https://github.com/mm2/Little-CMS/blob/lcms2.17/LICENSE> |
| libdovi | `libdovi-3.3.2` | MIT | <https://github.com/quietvoid/dovi_tool/blob/libdovi-3.3.2/dolby_vision/LICENSE> |
| dav1d | `1.5.3` | BSD-2-Clause | <https://github.com/videolan/dav1d/blob/1.5.3/COPYING> |
| uavs3d | `1.0 (MPVKit tag 1.2.1-fix)` | Open-Intelligence Open Source License v1.1 (BSD-style; Chinese original and English text, converted to UTF-8) | <https://github.com/uavs3/uavs3d/blob/1.0/COPYING> |
| shaderc | `v2025.5` | Apache-2.0 | <https://github.com/google/shaderc/blob/v2025.5/LICENSE> |
| glslang (inside shaderc) | `7a47e2531cb3 (shaderc v2025.5 DEPS)` | mix: BSD-3-Clause, BSD-2-Clause, MIT, Apache-2.0 (upstream's own LICENSE.txt) | <https://github.com/KhronosGroup/glslang/blob/7a47e2531cb334982b2a2dd8513dca0a3de4373d/LICENSE.txt> |
| SPIRV-Tools (inside shaderc) | `262bdab48146 (shaderc v2025.5 DEPS)` | Apache-2.0 | <https://github.com/KhronosGroup/SPIRV-Tools/blob/262bdab48146c937467f826699a40da0fdfc0f1a/LICENSE> |
| SPIRV-Cross (used by libplacebo) | `vulkan-sdk-1.4.309.0` | Apache-2.0 | <https://github.com/KhronosGroup/SPIRV-Cross/blob/vulkan-sdk-1.4.309.0/LICENSE> |
| OpenSSL | `3.3.5` | Apache-2.0 | <https://github.com/openssl/openssl/blob/openssl-3.3.5/LICENSE.txt> |
| GnuTLS | `3.8.11` | LGPL-2.1-or-later | <https://gitlab.com/gnutls/gnutls/-/blob/3.8.11/COPYING.LESSERv2> |
| Nettle | `nettle_3.10_release_20240616` | LGPL-3.0-or-later OR GPL-2.0-or-later (Sashimi uses the LGPLv3 option) | <https://git.lysator.liu.se/nettle/nettle/-/blob/nettle_3.10_release_20240616/COPYING.LESSERv3> |
| GMP | `v6.2.1` | LGPL-3.0-or-later OR GPL-2.0-or-later (Sashimi uses the LGPLv3 option) | <https://github.com/alisw/GMP/blob/v6.2.1/COPYING.LESSERv3> |

## Static linking and your right to replace the libraries

MPVKit's xcframeworks are static archives, so mpv, FFmpeg, libplacebo, libass,
GnuTLS, Nettle, GMP and the other libraries are statically linked into the
Sashimi executable. Several of them are LGPL (mpv, FFmpeg, libplacebo, FriBidi,
libbluray and GnuTLS; Nettle and GMP under their LGPLv3 option). Sashimi's own source is public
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
