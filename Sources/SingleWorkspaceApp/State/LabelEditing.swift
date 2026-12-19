import SingleWorkspaceCore

/// Naming a new label and renaming an existing one, in the sidebar.
extension WorkspaceController {
    func startNewLabel() {
        sidebarCollapsed = false
        foldersSectionExpanded = true
        if renamingFolderId != nil {
            renamingFolderId = nil
        }
        // Already open: keep what was typed.
        guard !isCreatingFolderInline else { return }
        newFolderNameInput = ""
        isCreatingFolderInline = true
    }

    /// Return or a click elsewhere. Saves a typed name, and an empty field just closes.
    func finishNewLabel() async {
        guard isCreatingFolderInline else { return }
        let name = newFolderNameInput
        cancelNewLabel()
        await createFolder(name: name)
    }

    func cancelNewLabel() {
        isCreatingFolderInline = false
        newFolderNameInput = ""
    }

    func startRenaming(_ folder: InboxFolder) async {
        cancelNewLabel()
        await finishRenaming()
        renameFolderDraft = folder.name
        renamingFolderId = folder.id
    }

    func finishRenaming(id expectedId: String? = nil) async {
        guard let id = renamingFolderId else { return }
        if let expectedId, id != expectedId { return }
        let name = renameFolderDraft
        renamingFolderId = nil
        guard name != folders.first(where: { $0.id == id })?.name else { return }
        await renameFolder(id: id, name: name)
    }

    func cancelRenaming() {
        renamingFolderId = nil
        renameFolderDraft = ""
    }
}
