import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

@Suite("Naming labels in the sidebar")
@MainActor
struct LabelEditingTests {
    @Test("Leaving an empty field closes it without making a label")
    func emptyField() async {
        let controller = WorkspaceController(inMemory: true)
        let before = controller.folders.count
        controller.startNewLabel()
        controller.newFolderNameInput = "  "
        await controller.finishNewLabel()
        #expect(!controller.isCreatingFolderInline)
        #expect(controller.newFolderNameInput.isEmpty)
        #expect(controller.folders.count == before)
    }

    @Test("Leaving a typed name saves it, once")
    func typedName() async {
        let controller = WorkspaceController(inMemory: true)
        controller.startNewLabel()
        controller.newFolderNameInput = "Launch"
        controller.startNewLabel()
        #expect(controller.newFolderNameInput == "Launch")

        // Return and a click right after it must not make two labels.
        async let first: Void = controller.finishNewLabel()
        async let second: Void = controller.finishNewLabel()
        _ = await (first, second)
        #expect(controller.folders.filter { $0.name == "Launch" }.count == 1)
        #expect(!controller.isCreatingFolderInline)
    }

    @Test("Leaving a rename saves it, and an empty name keeps the old one")
    func rename() async throws {
        let controller = WorkspaceController(inMemory: true)
        let first = try #require(await controller.createFolder(name: "First"))
        let second = try #require(await controller.createFolder(name: "Second"))
        func name(_ folder: InboxFolder) -> String? { controller.folders.first { $0.id == folder.id }?.name }

        await controller.startRenaming(first)
        controller.renameFolderDraft = "Launch"
        await controller.startRenaming(second)
        #expect(name(first) == "Launch")
        #expect(controller.renameFolderDraft == "Second")

        // Stale click-outside callback from first row does not commit second row's rename.
        await controller.finishRenaming(id: first.id)
        #expect(controller.renamingFolderId == second.id)

        controller.renameFolderDraft = " "
        await controller.finishRenaming(id: second.id)
        #expect(name(second) == "Second")
        #expect(controller.renamingFolderId == nil)
    }
}
