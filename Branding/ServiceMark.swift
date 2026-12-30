/// The picture that stands for each service, in every app and widget.
///
/// There are two builds. The App Store build uses AIQuota's own sparkle for both
/// services. The owner's TestFlight build and the direct Mac download show the
/// real logos: those targets or configurations set `SERVICE_LOGOS` and include
/// `ServiceLogos.xcassets`, which no App Store build may contain.
///
/// Always go through these names. A logo asset named directly in a view would be
/// a missing picture in the App Store build. See docs/service-logos.md.
enum ServiceMark {
    #if SERVICE_LOGOS
    static let showsLogos = true
    static let codex = "logo-openai"
    static let claude = "logo-claude"
    #else
    static let showsLogos = false
    static let codex = "service-mark"
    static let claude = "service-mark"
    #endif
}
