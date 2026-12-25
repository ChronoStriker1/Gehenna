import Foundation
import GehennaCore
@testable import GehennaDaemonShared
import XCTest

final class RuntimeReloadTests: XCTestCase {
  func testMalformedProfilesReloadKeepsExistingProfilesAndReportsError() throws {
    let existingProfile = LayeredProfile(
      id: UUID(),
      name: "Working",
      layers: ["1": ["k01": Action(type: .key, keyCode: 30, modifiers: [])]]
    )
    let existingConfig = ProfilesConfig(
      version: 1,
      activeProfileId: existingProfile.id,
      profiles: [existingProfile]
    )
    let macroId = UUID()
    let existingMacro = Macro(id: macroId, name: "Existing", steps: [])
    let runtime = RuntimeState(
      profilesConfig: existingConfig,
      macroLookup: [macroId: existingMacro]
    )

    let badProfilesURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("gehenna-bad-profiles-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: badProfilesURL) }
    try "{ \"version\": 1, \"profiles\": [ }".data(using: .utf8)?.write(to: badProfilesURL)

    let result = runtime.reload(
      loadProfiles: { try JSONConfigLoader.load(ProfilesConfig.self, from: badProfilesURL, kind: "Profiles") },
      loadMacros: { MacroLibrary(macros: [existingMacro]) }
    )

    XCTAssertFalse(result.succeeded)
    XCTAssertFalse(result.profilesReloaded)
    XCTAssertTrue(result.macrosReloaded)
    XCTAssertNotNil(result.profilesError)
    XCTAssertNil(result.macrosError)

    let (snapshotProfiles, snapshotMacros) = runtime.snapshot()
    XCTAssertEqual(snapshotProfiles, existingConfig)
    XCTAssertEqual(snapshotMacros, [macroId: existingMacro])
  }

  func testMalformedMacrosReloadKeepsExistingMacrosAndReportsError() throws {
    let existingProfile = LayeredProfile(
      id: UUID(),
      name: "Working",
      layers: ["1": ["k01": Action(type: .key, keyCode: 30, modifiers: [])]]
    )
    let existingConfig = ProfilesConfig(
      version: 1,
      activeProfileId: existingProfile.id,
      profiles: [existingProfile]
    )
    let macroId = UUID()
    let existingMacro = Macro(id: macroId, name: "Existing", steps: [])
    let runtime = RuntimeState(
      profilesConfig: existingConfig,
      macroLookup: [macroId: existingMacro]
    )

    let badMacrosURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("gehenna-bad-macros-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: badMacrosURL) }
    try "{ \"macros\": [ }".data(using: .utf8)?.write(to: badMacrosURL)

    let result = runtime.reload(
      loadProfiles: { existingConfig },
      loadMacros: { try JSONConfigLoader.load(MacroLibrary.self, from: badMacrosURL, kind: "Macros") }
    )

    XCTAssertFalse(result.succeeded)
    XCTAssertTrue(result.profilesReloaded)
    XCTAssertFalse(result.macrosReloaded)
    XCTAssertNil(result.profilesError)
    XCTAssertNotNil(result.macrosError)

    let (snapshotProfiles, snapshotMacros) = runtime.snapshot()
    XCTAssertEqual(snapshotProfiles, existingConfig)
    XCTAssertEqual(snapshotMacros, [macroId: existingMacro])
  }

  func testDuplicateMacroIdsDoNotCrashLookupOrReload() {
    let sharedId = UUID()
    let first = Macro(id: sharedId, name: "First", steps: [])
    let second = Macro(id: sharedId, name: "Second", steps: [MacroStep(type: .keyDown, keyCode: 4)])
    let library = MacroLibrary(macros: [first, second])

    let lookup = library.lookupById()
    XCTAssertEqual(lookup.count, 1)
    XCTAssertEqual(lookup[sharedId]?.name, "Second")

    let runtime = RuntimeState(profilesConfig: nil, macroLookup: [:])
    let result = runtime.reload(
      loadProfiles: { ProfilesConfig(version: 1, profiles: []) },
      loadMacros: { library }
    )
    XCTAssertTrue(result.succeeded)
    XCTAssertEqual(runtime.snapshot().1[sharedId]?.name, "Second")
  }
}
