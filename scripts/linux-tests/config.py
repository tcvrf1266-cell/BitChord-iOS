"""What of BitChordKit is built and tested on Linux, and what is left to the Mac and why."""

# The modules that need no Apple framework beyond the small stand-ins in Shims/.
MODULES = """BitChordCore InnerTube PlaybackQueue Lyrics Canvas Replay StreamResolution
ListenTogether Connect Integrations Sources PlaybackPolicy NetworkLibrary""".split()

# Files left out of a module (or of its tests), by the framework they are made of. A file of the
# same purpose in Stubs/<module>/ stands in where the rest of the module names it.
SKIP_FILES = {
    "InnerTube": ["YouTubeLoginWebController.swift"],  # WebKit
    "StreamResolution": ["Cipher/PlayerScriptRuntime.swift"],  # JavaScriptCore
    "StreamResolutionTests": ["StreamResolutionLiveTests.swift"],  # the real YouTube, AVFoundation
    "ListenTogether": ["PartyInviteQRMatrix.swift"],  # Core Image
    "ListenTogetherTests": ["PartyInviteQRMatrixTests.swift", "PartyHandshakeRefusalTests.swift"],  # Core Image, NWListener
    "Connect": ["ConnectLocalNetwork.swift"],  # NWListener, Bonjour
    "IntegrationsTests": ["DiscordGatewayHandshakeTests.swift"],  # NWListener
    "Sources": ["Dash/SourcePlaylistLoader.swift", "Module/ModuleScriptEngine.swift"],  # AVFoundation, JavaScriptCore
    "PlaybackPolicyTests": ["AudioFormatMeasurementTests.swift", "LiveStreamMeasurementTests.swift", "QualityCeilingTests.swift"],  # AVFoundation
    "NetworkLibrary": ["SmbConnection.swift", "WebDavUploads.swift"],  # AMSMB2, UIKit
    "NetworkLibraryTests": ["NetworkLibraryLiveTests.swift", "WebDavUploadsTests.swift"],  # a real server, UIKit
    "SourcesTests": ["JioSaavnTests.swift", "DeviceCodecsTests.swift", "ModuleSourceTests.swift",
                     "DashPlaybackTests.swift", "Support/LocalHTTPServer.swift"],  # DES, AudioToolbox, JavaScriptCore, AVFoundation, NWListener
}

# Only the part of a file from this line on (the rest is WebKit), or up to it (AVFoundation).
FROM_LINE = {"PoToken/WebViewPoTokenProvider.swift": "// MARK: - Timeout"}
UP_TO_LINE = {"AudioFormatMeasurement.swift": "/// Reads ``MeasuredAudioFormat`` off AVFoundation objects."}

# Tests that name something Linux has no counterpart of, cut before building.
CUT_TESTS = {
    "SmbConfigTests.swift": ["testGuestMapsToNilCredential"],
    "SmbClientTests.swift": ["testAmSmbNativePath"],
    "AddonSourceTests.swift": ["testARealTidalHiResAnswerIsConvertedFromDashToHLS"],
    "CipherTierTests.swift": ["testExportsAreInjectedInsideTheClosure"],
}

# Lines changed on the way in ("*": in every file). See Shims/LinuxShims/Routed.swift for the first.
REPLACE = {
    "*": [(r"URLSession\(configuration:", "URLSession(routed:")],
    "AppSettingsTests.swift": [(r"^import XCTest$", "import XCTest\nimport Observation")],
    "BitChordHTTP.swift": [(r"^.*configuration\.waitsForConnectivity = .*$", "")],
}

# Classes and tests that build but can't pass here, and why. Never a test that fails for the app's
# own reasons: those stay and fail.
SKIP_TESTS = {
    "StreamResolutionTests.PlayerScriptRuntimeTests": "JavaScriptCore",
    "StreamResolutionTests.StreamCipherSolverTests": "JavaScriptCore",
    "StreamResolutionTests.PlayerConfigTableTests/testDerivingFromTheRecordedPlayerAgreesWithTheTable": "no inflate in Foundation",
    "StreamResolutionTests.ClientCatalogWalkTests/testAgeGateAcrossTheCatalogIsAPermanentVerdict": "JavaScriptCore",
    "StreamResolutionTests.ClientCatalogWalkTests/testFailingPoTokenProviderDoesNotBlockTheWalk": "JavaScriptCore",
    "StreamResolutionTests.ClientCatalogWalkTests/testPoTokensAreAttachedToWebIdentitiesOnly": "JavaScriptCore",
    "StreamResolutionTests.ClientCatalogWalkTests/testSignedInSessionGoesOnlyToWebIdentities": "JavaScriptCore",
    "StreamResolutionTests.ClientCatalogWalkTests/testWebRemixFormatsAreDeciphered": "JavaScriptCore",
    "StreamResolutionTests.StreamResolverTests/testCipherTierResolvesWhenTheDirectClientsCannot": "JavaScriptCore",
    "StreamResolutionTests.StreamResolverTests/testPrewarmPaysTheColdCostsUpFront": "JavaScriptCore",
    "LyricsTests.WordSyncTests": "libxml2 refuses the undeclared ttm: prefix Apple's parser lets through",
    "NetworkLibraryTests.WebDavClientNetworkTests/testPutHonorsIfNoneMatch": "Foundation shows a stand-in no body of an upload",
    "BitChordCoreTests.DiagnosticLogTests/testTheFilesAreKeptOutOfBackups": "no backup attribute",
    "BitChordCoreTests.JSONFileStoreTests/testTheDefaultLocationIsApplicationSupport": "the folders have other names",
    "CanvasTests.CanvasClipCacheTests/testFetchLocalClipJoinsHLSIntoOneCachedFile": "Foundation crashes on a stubbed download",
    "CanvasTests.HLSClipAssemblerTests/testAssembleFetchesTheRangesAndJoinsThem": "Foundation crashes on a stubbed download",
    "ReplayTests.ReplayAggregationTests/testAMonthThatCannotBeReadIsNotOverwrittenAndItsPlaysMergeOnceItReads": "root reads every file",
    "SourcesTests.SourceRegistryTests/testAStoredListThatCannotBeReadIsNotOverwrittenWithTheSeeds": "root reads every file",
}
