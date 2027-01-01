import SwiftUI

enum SpaceGroupSelection: Equatable, Hashable {
    case ungrouped
    case existing(UUID)
    case createNew

    @MainActor
    func resolveTargetGroupID(
        newGroupName: String,
        store: SpaceGroupStore? = nil
    ) -> UUID? {
        let resolvedStore = store ?? .shared
        switch self {
        case .ungrouped:
            return nil
        case .existing(let id):
            return resolvedStore.group(withID: id)?.id
        case .createNew:
            let trimmed = newGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let group = resolvedStore.findOrCreateGroup(name: trimmed, isExpanded: true)
            return group.id
        }
    }
}

struct SpaceGroupPickerSection: View {
    @Binding var selection: SpaceGroupSelection
    @Binding var newGroupName: String
    var onSubmit: (() -> Void)? = nil

    @ObservedObject private var groupStore = SpaceGroupStore.shared
    @Environment(\.theme) private var theme

    private var selectedDisplayLabel: String {
        switch selection {
        case .ungrouped:
            return L10n.string("Ungrouped")
        case .existing(let id):
            return groupStore.group(withID: id)?.name ?? L10n.string("Ungrouped")
        case .createNew:
            return L10n.string("New Group...")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundColor(theme.mutedForeground)

                Text("Space Group")
                    .font(.system(size: 13))
                    .foregroundColor(theme.foreground)

                Spacer(minLength: 8)

                Menu {
                    Button {
                        selection = .ungrouped
                    } label: {
                        HStack {
                            Text("Ungrouped")
                            if selection == .ungrouped {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    if !groupStore.groups.isEmpty {
                        Divider()
                        ForEach(groupStore.groups) { group in
                            Button {
                                selection = .existing(group.id)
                            } label: {
                                HStack {
                                    Text(verbatim: group.name)
                                    if selection == .existing(group.id) {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    Divider()
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selection = .createNew
                        }
                    } label: {
                        Label("New Group...", systemImage: "folder.badge.plus")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(verbatim: selectedDisplayLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.foreground)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(theme.mutedForeground)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(theme.invertedSolidWindowBackgroundColor.opacity(0.07))
                    )
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: true, vertical: false)

                if selection != .createNew {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selection = .createNew
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(theme.mutedForeground)
                            .frame(width: 22, height: 22)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(theme.invertedSolidWindowBackgroundColor.opacity(0.07))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("New Space Group"))
                }
            }

            if selection == .createNew {
                HStack(spacing: 6) {
                    LinoInput(
                        text: $newGroupName,
                        placeholder: "Enter group name...",
                        size: .sm,
                        onSubmit: onSubmit
                    )

                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            newGroupName = ""
                            selection = .ungrouped
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundColor(theme.mutedForeground)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(theme.mutedBackground.opacity(0.6))
        .cornerRadius(8)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .stroke(theme.border, lineWidth: 0.5)
        }
    }
}

struct SpaceGroupModal: View {
    let title: String
    let fieldLabel: String
    let hint: String
    let initialName: String
    let confirmLabel: String
    let onConfirm: (String) -> Void
    let onDismiss: () -> Void

    @Environment(\.theme) private var theme
    @State private var name: String = ""

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        LinoDialogCard(
            width: 440,
            height: 268
        ) {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(theme.mutedForeground)
                    .frame(height: 38, alignment: .leading)

                Text(LocalizedStringKey(title))
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(theme.foreground)

                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(fieldLabel))
                        .font(.system(size: 13))
                        .foregroundStyle(theme.mutedForeground)

                    LinoInput(
                        text: $name,
                        placeholder: "Enter group name...",
                        size: .md,
                        onSubmit: submit
                    )

                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 11))
                        Text(LocalizedStringKey(hint))
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(theme.mutedForeground)
                }

                Spacer(minLength: 0)

                HStack {
                    LinoButton(label: "Cancel", variant: .secondary, keyboardShortcut: "esc", action: onDismiss)
                    Spacer()
                    LinoButton(
                        label: confirmLabel,
                        isDisabled: trimmedName.isEmpty,
                        keyboardShortcut: "return",
                        action: submit
                    )
                }
            }
        }
        .onAppear {
            name = initialName
        }
    }

    private func submit() {
        guard !trimmedName.isEmpty else { return }
        onConfirm(trimmedName)
    }
}
