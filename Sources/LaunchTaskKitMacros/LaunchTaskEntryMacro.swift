import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct LaunchTaskEntryMacro: MemberMacro, MemberAttributeMacro, ExtensionMacro {
    private static let shortcutPhases = [
        "BootstrapTask": "bootstrap",
        "LaunchTask": "launch",
        "ActiveTask": "active",
        "IdleTask": "idle",
        "FirstFrameIdleTask": "firstFrameIdle",
    ]

    private static func arguments(of node: AttributeSyntax) -> LabeledExprListSyntax {
        if case .argumentList(let arguments) = node.arguments { return arguments }
        return []
    }

    private enum Execution: String {
        case mainActor, mainActorAsync, background

        var protocolName: String {
            switch self {
            case .mainActor: "MainActorLaunchTask"
            case .mainActorAsync: "MainActorAsyncLaunchTask"
            case .background: "BackgroundLaunchTask"
            }
        }

        init(arguments: LabeledExprListSyntax) throws {
            guard let argument = arguments.first(where: { $0.label?.text == "execution" }) else {
                self = .mainActor
                return
            }
            guard let member = argument.expression.as(MemberAccessExprSyntax.self),
                  [nil, "LaunchExecution", "LaunchTaskKit.LaunchExecution"].contains(member.base?.trimmedDescription),
                  let value = Self(rawValue: member.declName.baseName.text) else {
                throw MacroExpansionErrorMessage("Use .mainActor, .mainActorAsync or .background directly for execution.")
            }
            self = value
        }
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingAttributesFor member: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext
    ) throws -> [AttributeSyntax] {
        guard let method = member.as(FunctionDeclSyntax.self), method.name.text == "launch",
              let execution = try? Execution(arguments: arguments(of: node)), execution != .background,
              !isMainActor(method.attributes), !isMainActor(declaration.attributes),
              !method.modifiers.contains(where: { $0.name.text == "nonisolated" }) else { return [] }
        return ["@MainActor"]
    }

    public static func expansion(
        of node: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [ExtensionDeclSyntax] {
        // The member expansion diagnoses malformed arguments. Keep conformance
        // visible when launch() is missing so the compiler can suggest a witness.
        guard let execution = try? Execution(arguments: arguments(of: node)),
              taskName(declaration) != nil else { return [] }
        return [try ExtensionDeclSyntax("extension \(type): LaunchTaskKit.\(raw: execution.protocolName) {}")]
    }

    private static func taskName(_ declaration: some DeclGroupSyntax) -> String? {
        if let value = declaration.as(StructDeclSyntax.self), value.genericParameterClause == nil {
            return value.name.trimmedDescription
        }
        if let reference = declaration.as(ClassDeclSyntax.self),
           reference.genericParameterClause == nil,
           reference.modifiers.contains(where: { $0.name.text == "final" }) {
            return reference.name.trimmedDescription
        }
        return nil
    }

    public static func expansion(
        of node: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext
    ) throws -> [DeclSyntax] {
        let attribute = node.attributeName.trimmedDescription
        guard let name = taskName(declaration) else {
            throw MacroExpansionErrorMessage("@\(attribute) requires a non-generic struct or final class.")
        }
        var arguments = arguments(of: node)
        let macroName = attribute.split(separator: ".").last.map(String.init) ?? attribute
        if let phase = shortcutPhases[macroName] {
            // Match the descriptor's argument order, including an optional leading id.
            let position = arguments.first?.label?.text == "id" ? 1 : 0
            arguments.insert(
                LabeledExprSyntax(label: "phase", expression: ExprSyntax(".\(raw: phase)")),
                at: arguments.index(arguments.startIndex, offsetBy: position)
            )
        } else if !arguments.contains(where: { $0.label?.text == "phase" }) {
            throw MacroExpansionErrorMessage("@LaunchTaskEntry requires a phase argument.")
        }
        let execution = try Execution(arguments: arguments)
        let functions = declaration.memberBlock.members.compactMap { $0.decl.as(FunctionDeclSyntax.self) }
            .filter { $0.name.text == "launch" }
        if functions.isEmpty {
            let access = declaration.modifiers.first { ["public", "package"].contains($0.name.text) }
                .map { $0.name.text + " " } ?? ""
            let isolation = execution == .background ? "nonisolated " : ""
            let effects = execution == .mainActor ? "throws" : "async throws"
            let signature = access + isolation + "func launch() " + effects
            var block = declaration.memberBlock
            let stub: DeclSyntax = "\n    \(raw: signature) {\n    }\n"
            block.members.append(MemberBlockItemSyntax(decl: stub))
            context.diagnose(Diagnostic(
                node: node,
                message: MacroExpansionErrorMessage(".\(execution.rawValue) requires \(signature)."),
                fixIts: [.replace(
                    message: MacroExpansionFixItMessage("Add launch() for .\(execution.rawValue)"),
                    oldNode: declaration.memberBlock,
                    newNode: block
                )]
            ))
            return []
        }
        guard functions.count == 1, let method = functions.first,
              method.signature.parameterClause.parameters.isEmpty,
              method.genericParameterClause == nil,
              !method.modifiers.contains(where: { ["static", "class", "mutating"].contains($0.name.text) }),
              ["Void", "()", nil].contains(method.signature.returnClause?.type.trimmedDescription) else {
            throw MacroExpansionErrorMessage("Declare one nonmutating instance method launch() returning Void.")
        }
        let options = arguments.filter { $0.label?.text != "execution" }
            .map { $0.with(\.trailingComma, nil).trimmedDescription }
            .joined(separator: ", ")
        let effects = method.signature.effectSpecifiers
        let isAsync = effects?.asyncSpecifier != nil
        guard isAsync == (execution != .mainActor) else {
            throw MacroExpansionErrorMessage(execution == .mainActor
                ? ".mainActor requires synchronous launch(). Use .mainActorAsync or .background for async work."
                : ".\(execution.rawValue) requires async launch().")
        }
        let nonisolated = method.modifiers.contains { $0.name.text == "nonisolated" }
        if execution == .background {
            if isMainActor(method.attributes) || (!nonisolated && isMainActor(declaration.attributes)) {
                throw MacroExpansionErrorMessage(".background requires nonisolated launch().")
            }
        } else if nonisolated {
            throw MacroExpansionErrorMessage("Remove nonisolated from a main actor task's launch().")
        }
        let call = (effects?.throwsClause == nil ? "" : "try ") + (isAsync ? "await " : "") + name + "().launch()"
        return [
            """
            private enum _LaunchRegistration: LaunchTaskKit._LaunchTaskRegistration {
                @MainActor static var descriptor: LaunchTaskKit.LaunchTaskDescriptor {
                    LaunchTaskKit.LaunchTaskDescriptor(type: \(raw: name).self, \(raw: options), body: .\(raw: execution.rawValue) {
                        \(raw: call)
                    })
                }
            }
            """,
            """
            @section("__DATA_CONST,__launch_task")
            @used
            private nonisolated static let _launchTaskEntry: @convention(c) () -> UnsafeRawPointer = {
                unsafeBitCast(_LaunchRegistration.self, to: UnsafeRawPointer.self)
            }
            """,
        ]
    }

    private static func isMainActor(_ attributes: AttributeListSyntax) -> Bool {
        attributes.contains {
            $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription.split(separator: ".").last == "MainActor"
        }
    }
}
