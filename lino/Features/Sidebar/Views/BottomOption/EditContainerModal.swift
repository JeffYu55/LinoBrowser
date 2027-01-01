import SwiftUI

struct EditContainerModal: View {
    let container: TabContainer
    let dismiss: () -> Void

    @Environment(\.theme) private var theme
    @EnvironmentObject var tabManager: TabManager

    @State private var name: String = ""
    @State private var emoji: String = ""
    @State private var isEmojiPickerOpen = false
    @State private var groupSelection: SpaceGroupSelection = .ungrouped
    @State private var newGroupName: String = ""
    @State private var environmentSettings: SpaceEnvironmentSettings = SpaceEnvironmentSettings()

    private var dialogHeight: CGFloat {
        let base = environmentSettings.isIsolationEnabled
            ? ContainerConstants.UI.newContainerDialogHeight + 265
            : ContainerConstants.UI.newContainerDialogHeight + 102
        return base + (groupSelection == .createNew ? 38 : 0)
    }

    var body: some View {
        LinoDialogCard(
            width: max(ContainerConstants.UI.newContainerDialogWidth, 440),
            height: dialogHeight
        ) {
            VStack(alignment: .leading, spacing: 0) {
                headerView
                containerForm

                SpaceGroupPickerSection(
                    selection: $groupSelection,
                    newGroupName: $newGroupName,
                    onSubmit: saveContainer
                )
                .padding(.top, 10)

                IsolatedEnvironmentSection(settings: $environmentSettings)

                Spacer(minLength: 0)

                actionButtons
            }
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: environmentSettings.isIsolationEnabled)
        .onAppear { setupInitialValues() }
    }

    private var headerView: some View {
        VStack(alignment: .leading, spacing: 16) {
            LinoIcons(icon: .spaceCards, size: .custom(48), color: theme.mutedForeground)
            VStack(alignment: .leading, spacing: 4) {
                Text("Edit Space")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(theme.foreground)
                Text("Update the name and icon")
                    .font(.system(size: 13))
                    .foregroundColor(theme.mutedForeground)
            }
        }
        .padding(.bottom, 20)
    }

    private var containerForm: some View {
        ContainerForm(
            name: $name,
            emoji: $emoji,
            isEmojiPickerOpen: $isEmojiPickerOpen,
            onSubmit: saveContainer,
            defaultEmoji: ContainerConstants.defaultEmoji
        )
    }

    private var actionButtons: some View {
        HStack {
            LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: dismiss)
            Spacer()
            LinoButton(label: "Save", isDisabled: name.isEmpty, keyboardShortcut: "return", action: saveContainer)
        }
    }

    private func setupInitialValues() {
        name = container.name
        emoji = container.emoji
        if let gid = SpaceGroupStore.shared.groupID(for: container.id) {
            groupSelection = .existing(gid)
        } else {
            groupSelection = .ungrouped
        }
        environmentSettings = SettingsStore.shared.environmentSettings(for: container.id)
    }

    private func saveContainer() {
        guard !name.isEmpty else { return }

        let finalEmoji = emoji.isEmpty ? ContainerConstants.defaultEmoji : emoji
        container.isEphemeral = environmentSettings.isEphemeral
        tabManager.renameContainer(container, name: name, emoji: finalEmoji)
        SettingsStore.shared.applyEnvironmentSettings(environmentSettings, for: container.id)
        let targetGroupID = groupSelection.resolveTargetGroupID(newGroupName: newGroupName)
        SpaceGroupStore.shared.assignSpace(container.id, to: targetGroupID)
        if let targetGroupID {
            SpaceGroupStore.shared.setExpanded(true, for: targetGroupID)
        }
        dismiss()
    }
}
