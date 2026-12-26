import SwiftUI

struct ToolbarCoverTestView: View {
    private enum Tab: Hashable {
        case rows
        case settings
    }

    @State private var selectedTab: Tab = .rows
    @State private var lastAction = "None"
    @State private var note = ""
    @State private var showsSheet = false
    @State private var showsAlert = false
    @State private var showsBlankPage = false

    var body: some View {
        TabView(selection: $selectedTab) {
            List {
                Section {
                    Text("Last: \(lastAction)")
                        .accessibilityIdentifier("toolbar-cover-last-action")
                    TextField("Note", text: $note)
                        .accessibilityIdentifier("toolbar-cover-note")
                        .accessibilityValue(note.isEmpty ? "empty" : note)
                    HStack {
                        Button("Sheet") { showsSheet = true }
                            .accessibilityIdentifier("toolbar-cover-show-sheet")
                        Spacer()
                        Button("Alert") { showsAlert = true }
                            .accessibilityIdentifier("toolbar-cover-show-alert")
                        Spacer()
                        Button("Blank Page") { showsBlankPage = true }
                            .accessibilityIdentifier("toolbar-cover-show-blank")
                    }
                    .buttonStyle(.borderless)
                }
                Section("Rows") {
                    ForEach(1...30, id: \.self) { number in
                        NavigationLink(value: number) {
                            Text("Row \(number)")
                        }
                        .accessibilityIdentifier("toolbar-cover-row-\(number)")
                    }
                }
            }
            .tabItem {
                Label("Rows", systemImage: "list.bullet")
                    .accessibilityIdentifier("toolbar-cover-tab-rows")
            }
            .tag(Tab.rows)

            VStack(spacing: 16) {
                Text("Settings tab active")
                    .font(.headline)
                    .accessibilityIdentifier("toolbar-cover-settings-panel")
                Spacer()
            }
            .padding()
            .tabItem {
                Label("Settings", systemImage: "gearshape")
                    .accessibilityIdentifier("toolbar-cover-tab-settings")
            }
            .tag(Tab.settings)
        }
        .navigationTitle("Toolbar Cover")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(for: Int.self) { number in
            VStack(spacing: 16) {
                Text("Detail \(number)")
                    .font(.title2)
                    .accessibilityIdentifier("toolbar-cover-detail-title")
                Button("Mark Read") {
                    lastAction = "Read \(number)"
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("toolbar-cover-detail-mark")
                Spacer()
            }
            .padding()
            .navigationTitle("Detail \(number)")
            .navigationBarTitleDisplayMode(.inline)
        }
        .sheet(isPresented: $showsSheet) {
            VStack(spacing: 16) {
                Text("Sheet open")
                    .accessibilityIdentifier("toolbar-cover-sheet-title")
                Button("Close Sheet") { showsSheet = false }
                    .accessibilityIdentifier("toolbar-cover-sheet-close")
                Spacer()
            }
            .padding()
        }
        .alert("Discard note?", isPresented: $showsAlert) {
            Button("Keep", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showsBlankPage) {
            NavigationStack {
                Color(.systemBackground)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Close Page") { showsBlankPage = false }
                                .accessibilityIdentifier("toolbar-cover-blank-close")
                        }
                    }
            }
        }
        .overlay {
            BarOverlay(lastAction: $lastAction)
                .ignoresSafeArea()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add") {
                    lastAction = "Add"
                }
                .accessibilityIdentifier("toolbar-cover-add")
            }
        }
    }

}

private struct BarOverlay: UIViewRepresentable {
    @Binding var lastAction: String

    func makeUIView(context: Context) -> PassThroughBarView {
        let view = PassThroughBarView()
        view.accessibilityLabel = "Toolbar"
        view.accessibilityIdentifier = "Toolbar"

        let status = UILabel()
        status.text = "Synced"
        status.font = .preferredFont(forTextStyle: .caption1)
        status.accessibilityIdentifier = "toolbar-cover-sync"

        var configuration = UIButton.Configuration.borderedProminent()
        configuration.title = "Compose"
        let compose = UIButton(configuration: configuration, primaryAction: UIAction { _ in
            context.coordinator.lastAction.wrappedValue = "Compose"
        })
        compose.accessibilityIdentifier = "toolbar-cover-compose"

        for item in [status, compose] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            status.topAnchor.constraint(equalTo: view.topAnchor, constant: 120),
            status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            compose.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -100),
            compose.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
        return view
    }

    func updateUIView(_ uiView: PassThroughBarView, context: Context) {
        context.coordinator.lastAction = $lastAction
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(lastAction: $lastAction)
    }

    final class Coordinator {
        var lastAction: Binding<String>

        init(lastAction: Binding<String>) {
            self.lastAction = lastAction
        }
    }
}

private final class PassThroughBarView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

#Preview {
    NavigationStack {
        ToolbarCoverTestView()
    }
}
