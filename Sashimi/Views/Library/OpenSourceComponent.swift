import Foundation

/// An open-source library linked into the tvOS app through the MPVKit product
/// (version 1.1.1). `resource` is the bundled licence text, `<resource>.txt`.
/// Versions and sources of each text are listed in docs/LICENSES-mpv.md.
struct OpenSourceComponent: Identifiable, Equatable {
    let name: String
    let licence: String
    let resource: String

    var id: String { name }

    static let bundled: [OpenSourceComponent] = [
        OpenSourceComponent(name: "mpv", licence: "LGPL-2.1-or-later", resource: "mpv"),
        OpenSourceComponent(name: "FFmpeg", licence: "LGPL-3.0-or-later", resource: "FFmpeg"),
        OpenSourceComponent(name: "libplacebo", licence: "LGPL-2.1-or-later", resource: "libplacebo"),
        OpenSourceComponent(name: "libass", licence: "ISC", resource: "libass"),
        OpenSourceComponent(name: "MoltenVK", licence: "Apache-2.0", resource: "MoltenVK"),
        OpenSourceComponent(name: "FreeType", licence: "FTL", resource: "freetype"),
        OpenSourceComponent(name: "FriBidi", licence: "LGPL-2.1-or-later", resource: "fribidi"),
        OpenSourceComponent(name: "HarfBuzz", licence: "MIT", resource: "harfbuzz"),
        OpenSourceComponent(name: "libunibreak", licence: "Zlib", resource: "libunibreak"),
        OpenSourceComponent(name: "uchardet", licence: "MPL-1.1 (or GPL-2.0-or-later, LGPL-2.1-or-later)", resource: "uchardet"),
        OpenSourceComponent(name: "libbluray", licence: "LGPL-2.1-or-later", resource: "libbluray"),
        OpenSourceComponent(name: "Little CMS", licence: "MIT", resource: "lcms2"),
        OpenSourceComponent(name: "libdovi", licence: "MIT", resource: "libdovi"),
        OpenSourceComponent(name: "dav1d", licence: "BSD-2-Clause", resource: "dav1d"),
        OpenSourceComponent(name: "uavs3d", licence: "Open-Intelligence Open Source License v1.1", resource: "uavs3d"),
        OpenSourceComponent(name: "shaderc", licence: "Apache-2.0", resource: "shaderc"),
        OpenSourceComponent(name: "glslang", licence: "BSD-3-Clause, Apache-2.0 and others", resource: "glslang"),
        OpenSourceComponent(name: "SPIRV-Tools", licence: "Apache-2.0", resource: "spirv-tools"),
        OpenSourceComponent(name: "SPIRV-Cross", licence: "Apache-2.0", resource: "spirv-cross"),
        OpenSourceComponent(name: "OpenSSL", licence: "Apache-2.0", resource: "OpenSSL"),
        OpenSourceComponent(name: "GnuTLS", licence: "LGPL-2.1-or-later", resource: "gnutls"),
        OpenSourceComponent(name: "Nettle", licence: "LGPL-3.0-or-later (or GPL-2.0-or-later)", resource: "nettle"),
        OpenSourceComponent(name: "GMP", licence: "LGPL-3.0-or-later (or GPL-2.0-or-later)", resource: "gmp")
    ]
}
