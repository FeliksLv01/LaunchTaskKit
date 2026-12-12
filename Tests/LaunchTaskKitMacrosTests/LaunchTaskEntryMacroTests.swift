import LaunchTaskKitMacros
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

final class LaunchTaskEntryMacroTests: XCTestCase {
    private let macros: [String: Macro.Type] = Dictionary(uniqueKeysWithValues: [
        "LaunchTaskEntry", "BootstrapTask", "LaunchTask", "ActiveTask", "IdleTask", "FirstFrameIdleTask",
    ].map { ($0, LaunchTaskEntryMacro.self) })

    private func checkExpansion(
        _ declaration: String,
        attribute: String? = nil,
        method: String,
        options: String = "phase: .launch",
        kind: String,
        requirement: String,
        annotated: String? = nil,
        call: String
    ) {
        let metadata = options.replacingOccurrences(of: ", execution: ." + kind, with: "")
        assertMacroExpansion(
            """
            \(attribute ?? "@LaunchTaskEntry(\(options))")
            \(declaration) Example {
                \(method) {}
            }
            """,
            expandedSource: """
            \(declaration) Example {
                \(annotated ?? method) {}

                private enum _LaunchRegistration: LaunchTaskKit._LaunchTaskRegistration {
                    @MainActor static var descriptor: LaunchTaskKit.LaunchTaskDescriptor {
                        LaunchTaskKit.LaunchTaskDescriptor(type: Example.self, \(metadata), body: .\(kind) {
                            \(call)
                        })
                    }
                }

                @section("__DATA_CONST,__launch_task")
                @used
                private nonisolated static let _launchTaskEntry: @convention(c) () -> UnsafeRawPointer = {
                    unsafeBitCast(_LaunchRegistration.self, to: UnsafeRawPointer.self)
                }
            }

            extension Example: LaunchTaskKit.\(requirement) {
            }
            """,
            macros: macros
        )
    }

    func testShortcutsWithoutArguments() {
        for (name, phase) in [
            ("BootstrapTask", "bootstrap"), ("LaunchTask", "launch"), ("ActiveTask", "active"),
            ("IdleTask", "idle"), ("FirstFrameIdleTask", "firstFrameIdle"),
        ] {
            checkExpansion("struct", attribute: "@\(name)", method: "func launch()",
                           options: "phase: .\(phase)", kind: "mainActor", requirement: "MainActorLaunchTask",
                           annotated: "@MainActor\n    func launch()", call: "Example().launch()")
        }
    }

    func testShortcutPassesOptionsToRegistration() {
        checkExpansion("struct",
                       attribute: "@IdleTask(id: .cache, execution: .background, priority: .low, dependencies: [.network])",
                       method: "nonisolated func launch() async throws",
                       options: "id: .cache, phase: .idle, priority: .low, dependencies: [.network]",
                       kind: "background", requirement: "BackgroundLaunchTask", call: "try await Example().launch()")
    }

    func testEntryGeneratesMetadataAndSectionGetter() {
        checkExpansion("struct", method: "@MainActor func launch()", options: "phase: .launch, priority: 100",
                       kind: "mainActor", requirement: "MainActorLaunchTask", call: "Example().launch()")
    }

    func testEntryPreservesPublicAndPackageAccessForAsyncTasks() {
        for access in ["public", "package"] {
            checkExpansion("\(access) final class", method: "nonisolated func launch() async throws",
                           options: "id: .refresh, phase: .active, execution: .background, priority: .high, dependencies: [.network]",
                           kind: "background", requirement: "BackgroundLaunchTask", call: "try await Example().launch()")
        }
    }

    func testMainActorOnMethodOrType() {
        checkExpansion("struct", method: "@MainActor func launch() async",
                       options: "phase: .launch, execution: .mainActorAsync",
                       kind: "mainActorAsync", requirement: "MainActorAsyncLaunchTask", call: "await Example().launch()")
        checkExpansion("@MainActor final class", method: "func launch() async throws",
                       options: "phase: .launch, execution: .mainActorAsync",
                       kind: "mainActorAsync", requirement: "MainActorAsyncLaunchTask", call: "try await Example().launch()")
    }

    func testAddsMainActorToUnannotatedMethod() {
        checkExpansion("struct", method: "func launch()", kind: "mainActor",
                       requirement: "MainActorLaunchTask", annotated: "@MainActor\n    func launch()",
                       call: "Example().launch()")
    }

    func testEntryRejectsNonFinalClass() {
        for declaration in ["class Example {}", "struct Example<T> {}"] {
            checkInvalid(declaration, requirement: nil, message: "@LaunchTaskEntry requires a non-generic struct or final class.")
        }
    }

    func testMissingMethodOffersMatchingFixIt() {
        for (execution, requirement, signature) in [
            ("mainActor", "MainActorLaunchTask", "func launch() throws"),
            ("mainActorAsync", "MainActorAsyncLaunchTask", "func launch() async throws"),
            ("background", "BackgroundLaunchTask", "nonisolated func launch() async throws"),
        ] {
            for attribute in ["@LaunchTaskEntry(phase: .launch, execution: .\(execution))",
                              "@LaunchTask(execution: .\(execution))"] {
                assertMacroExpansion(
                    attribute + "\nstruct Example {}",
                    expandedSource: "struct Example {}\n\nextension Example: LaunchTaskKit.\(requirement) {\n}",
                    diagnostics: [
                        DiagnosticSpec(message: ".\(execution) requires \(signature).", line: 1, column: 1,
                                       fixIts: [FixItSpec(message: "Add launch() for .\(execution)")])
                    ],
                    macros: macros,
                    fixedSource: attribute + "\nstruct Example {\n    \(signature) {\n    }\n}"
                )
            }
        }
    }

    func testEntryRejectsUnsupportedSignatures() {
        for method in ["@MainActor static func launch() {}", "@MainActor func launch(_ value: Int) {}", "@MainActor func launch() -> Int { 1 }"] {
            checkInvalid("struct Example {\n    \(method)\n}",
                         message: "Declare one nonmutating instance method launch() returning Void.")
        }
    }

    func testExecutionMustAgreeWithSignature() {
        checkInvalid("struct Example {\n    @MainActor func launch() async {}\n}",
                     message: ".mainActor requires synchronous launch(). Use .mainActorAsync or .background for async work.")
        checkInvalid("struct Example {\n    @MainActor func launch() {}\n}",
                     execution: ".mainActorAsync", requirement: "MainActorAsyncLaunchTask",
                     message: ".mainActorAsync requires async launch().")
        checkInvalid("struct Example {\n    @MainActor func launch() async {}\n}",
                     execution: ".background", requirement: "BackgroundLaunchTask",
                     message: ".background requires nonisolated launch().")
        checkInvalid("struct Example {\n    func launch() {}\n}",
                     execution: "config.execution", requirement: nil,
                     message: "Use .mainActor, .mainActorAsync or .background directly for execution.")
    }

    private func checkInvalid(
        _ declaration: String,
        execution: String = ".mainActor",
        requirement: String? = "MainActorLaunchTask",
        message: String
    ) {
        let conformance = requirement.map { "\n\nextension Example: LaunchTaskKit.\($0) {\n}" } ?? ""
        assertMacroExpansion(
            "@LaunchTaskEntry(phase: .launch, execution: \(execution))\n" + declaration,
            expandedSource: declaration + conformance,
            diagnostics: [DiagnosticSpec(message: message, line: 1, column: 1)],
            macros: macros
        )
    }
}
