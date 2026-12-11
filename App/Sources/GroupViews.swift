import MiQatCore
import MiQatEngine
import MiQatCrypto
import SwiftUI

struct GroupRow: View {
    let group: GroupState
    var unread: Int = 0

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.3.fill")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(group.name).fontWeight(unread > 0 ? .semibold : .regular)
                Text("\(group.members.count) members").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if unread > 0 {
                Text("\(unread)")
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.tint, in: .capsule)
            }
        }
    }
}

/// Picks contacts with checkmarks.
struct ContactPicker: View {
    let contacts: [Contact]
    @Binding var selection: Set<IdentityKey>

    var body: some View {
        List(contacts) { contact in
            Button {
                if selection.contains(contact.id) { selection.remove(contact.id) } else { selection.insert(contact.id) }
            } label: {
                HStack {
                    Image(systemName: selection.contains(contact.id) ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selection.contains(contact.id) ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    Text(contact.displayName)
                    Spacer()
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .frame(minHeight: 180)
    }
}

struct NewGroupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var members: Set<IdentityKey> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New group").font(.title2.bold())
            TextField("Group name", text: $name).textFieldStyle(.roundedBorder)
            Text("Members").font(.headline)
            ContactPicker(contacts: model.visibleContacts, selection: $members)
            Text("Up to \(GroupState.maxMembers) people. Messages go directly to each member and wait for whoever is offline.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Create") {
                    Task {
                        await model.createGroup(name: name, members: members)
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || members.isEmpty
                          || members.count >= GroupState.maxMembers)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

struct GroupInfoSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let groupID: UUID
    @State private var name = ""
    @State private var adding: Set<IdentityKey> = []
    @State private var showingAdd = false

    private var group: GroupState? { model.groups.first { $0.id == groupID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let group, let me = model.myID {
                let isMember = group.isMember(me)
                let isAdmin = group.admin == me.rawValue
                HStack {
                    TextField("Group name", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await model.renameGroup(groupID, to: name) } }
                        .disabled(!isMember)
                    if name != group.name {
                        Button("Rename") { Task { await model.renameGroup(groupID, to: name) } }
                    }
                }
                Text("\(group.members.count) members").font(.headline)
                List(group.members, id: \.identityKey) { member in
                    HStack {
                        Circle()
                            .fill(model.online.contains(member.id) ? Color.green : Color.gray.opacity(0.5))
                            .frame(width: 8, height: 8)
                        Text(member.id == me ? "You" : member.displayName)
                        if member.identityKey == group.admin {
                            Text("Admin").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isAdmin && member.id != me {
                            Button("Remove", role: .destructive) {
                                Task { await model.removeMember(member.id, from: groupID) }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                .frame(minHeight: 160)

                if isMember {
                    let candidates = model.visibleContacts.filter { !group.isMember($0.id) }
                    if showingAdd {
                        ContactPicker(contacts: candidates, selection: $adding)
                        Button("Add \(adding.count) to group") {
                            Task {
                                await model.addMembers(adding, to: groupID)
                                adding = []
                                showingAdd = false
                            }
                        }
                        .disabled(adding.isEmpty || group.members.count + adding.count > GroupState.maxMembers)
                    } else if !candidates.isEmpty {
                        Button("Add members…", systemImage: "person.badge.plus") { showingAdd = true }
                    }
                }

                HStack {
                    if isMember {
                        Button("Leave group", role: .destructive) {
                            Task {
                                await model.leaveGroup(groupID)
                                dismiss()
                            }
                        }
                    }
                    Spacer()
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 420)
        .onAppear { name = group?.name ?? "" }
    }
}
