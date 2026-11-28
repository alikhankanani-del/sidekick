import SidekickCore
import SwiftUI

struct HistoryView: View {
    @EnvironmentObject var model: AssistantModel
    let onOpen: () -> Void
    @StateObject private var pendingDelete = Local<Conversation?>(nil)

    var body: some View {
        Group {
            if model.history.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock").font(.title2).foregroundStyle(.tertiary)
                    Text("No conversations yet").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.history) { c in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(c.title).lineLimit(1)
                                Text(c.updated.formatted(.relative(presentation: .named)) + " · \(c.items.filter { $0.kind == .user }.count) messages")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if c.id == model.conversation.id {
                                Text("Current").font(.caption2).foregroundStyle(.secondary)
                            }
                            Button { pendingDelete.value = c } label: { Image(systemName: "trash") }
                                .buttonStyle(.plain).foregroundStyle(.secondary).help("Delete conversation")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.open(c)
                            onOpen()
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .onAppear { model.loadHistory() }
        .confirmationDialog("Delete “\(pendingDelete.value?.title ?? "")”?", isPresented: Binding(get: { pendingDelete.value != nil }, set: { if !$0 { pendingDelete.value = nil } })) {
            Button("Delete", role: .destructive) { if let c = pendingDelete.value { model.delete(c) } }
        } message: {
            Text("This permanently removes the conversation from this Mac.")
        }
    }
}
