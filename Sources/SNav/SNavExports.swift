// sNav for iOS and macOS: the sMap types the guidance view takes (SMapOptions, SMapStyle…) come with `import SNav`.
#if os(iOS)
@_exported import SMap
#elseif os(macOS)
@_exported import SMapMac
#endif

// sTTS's types the speaker takes and gives (STtsSpeaker, STtsVoice, STts…) come with `import SNav` too (from 0.2.20).
@_exported import STTS

// The lock screen's Live Activity types (SNavLiveActivityAttributes, SNavLiveActivityContent, SNavLiveActivityWidget)
// come with `import SNav` too (from 0.2.26); a Widget Extension imports `SNavLiveActivity` alone.
@_exported import SNavLiveActivity
