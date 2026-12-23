import SwiftUI

struct RepositoryActivity: Identifiable {
    let id = UUID()
    let name: String
    let started = Date()
    var background = false
    var finished: Date?
    var output = ""
    var failed = false
    var cancelled = false

    var state: String {
        guard finished != nil else { return "In progress" }
        return cancelled ? "Cancelled" : failed ? "Failed" : "Completed"
    }
}

struct RepositoryActivityView: View {
    @ObservedObject var repo: RepositoryModel
    let availableSize: CGSize
    @State private var scope = Scope.user
    @State private var selection: UUID?

    private enum Scope: String, CaseIterable { case all = "All", user = "User", background = "Background" }

    private var rows: [RepositoryActivity] {
        repo.activities.filter { scope == .all || $0.background == (scope == .background) }
    }

    var body: some View {
        let activities = rows
        HSplitView {
            VStack(spacing: 0) {
                Picker("Activities", selection: $scope) {
                    ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().frame(height: 28)
                Divider()
                List(activities, selection: $selection) { row in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(row.name).fontWeight(.semibold).lineLimit(1)
                            Spacer(minLength: 4)
                            if row.failed {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .symbolRenderingMode(.multicolor)
                            }
                            Text(row.started, style: .time)
                        }
                        Text(row.state)
                            .font(.system(size: 11))
                    }
                    .font(.system(size: 12))
                    .tag(row.id)
                    .contextMenu {
                        if row.finished == nil, !row.background {
                            Button("Cancel") { repo.cancelActivity() }.disabled(!repo.canCancelActivity)
                        }
                    }
                }
                .listStyle(.inset)
                .overlay { if activities.isEmpty { Text("No Activities").foregroundStyle(.secondary) } }
            }
            .frame(minWidth: 155, idealWidth: 320, maxWidth: min(400, availableSize.width * 0.43))
            if let selected = activities.first(where: { $0.id == selection }) {
                VStack(spacing: 0) {
                    HStack {
                        Text(selected.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(selected.started.formatted(date: .numeric, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8).frame(height: 28)
                    Divider()
                    HorizontalOverflowScrollView([.horizontal, .vertical]) {
                        Text(verbatim: selected.output)
                            .font(.system(size: 12, design: .monospaced))
                            .textSelection(.enabled).padding(6)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .frame(minWidth: 200, maxWidth: .infinity)
            } else {
                Text("No Selected Activity").foregroundStyle(.secondary)
                    .frame(minWidth: 200, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: min(1000, availableSize.width), height: min(428, availableSize.height))
        .onChange(of: activities.map(\.id), initial: true) { _, ids in
            if selection == nil || !ids.contains(where: { $0 == selection }) { selection = ids.first }
        }
    }
}
