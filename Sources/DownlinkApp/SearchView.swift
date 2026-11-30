import SwiftUI
import DownlinkKit

struct SearchView: View {
    @Environment(\.appModel) private var model
    @State private var sortOrder: [KeyPathComparator<SearchResult>] = []
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    SearchField(text: $model.query, focused: $fieldFocused) { model.submitSearch() }
                    Picker("Category", selection: $model.category) {
                        ForEach(SearchCategory.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                SearchStatusLine()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { fieldFocused = true }
        .onChange(of: model.category) {
            if case .idle = model.searchPhase { return }
            model.submitSearch()
        }
    }

    @ViewBuilder private var content: some View {
        switch model.searchPhase {
        case .idle:
            ContentUnavailableView {
                Label("Search movies, TV, anime and games", systemImage: "magnifyingglass")
            } description: {
                Text("Type a title and press Return. Every source is asked at once.")
            }
        case .searching:
            Color.clear
        case .failed(let message):
            ContentUnavailableView {
                Label("Search didn't finish", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message).font(.callout.monospaced()).lineLimit(6)
            } actions: {
                Button("Try Again") { model.submitSearch() }
            }
        case .done(let doc) where doc.results.isEmpty && doc.allSourcesFailed:
            ContentUnavailableView {
                Label("Couldn't reach any source", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your internet connection, then try again.")
            } actions: {
                Button("Retry") { model.submitSearch() }
                    .keyboardShortcut(.defaultAction)
            }
        case .done(let doc) where doc.results.isEmpty:
            ContentUnavailableView.search(text: doc.query)
        case .done(let doc):
            ResultsTable(results: sorted(doc.results), sortOrder: $sortOrder)
        }
    }

    private func sorted(_ results: [SearchResult]) -> [SearchResult] {
        sortOrder.isEmpty ? results : results.sorted(using: sortOrder)
    }
}

private struct SearchField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search, or paste a magnet link", text: $text)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused(focused)
                .onSubmit(onSubmit)
                .accessibilityLabel("Search")
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(focused.wrappedValue ? Color.downlink.opacity(0.6) : Color.primary.opacity(0.08))
        }
    }
}

private struct SearchStatusLine: View {
    @Environment(\.appModel) private var model
    @State private var showSources = false

    var body: some View {
        HStack(spacing: 8) {
            switch model.searchPhase {
            case .searching:
                ProgressView().controlSize(.small)
                Text("Searching every source…").foregroundStyle(.secondary)
                Button("Cancel") { model.cancelSearch() }
                    .buttonStyle(.link)
                    .keyboardShortcut(.cancelAction)
            case .done(let doc):
                let answered = doc.sources.values.filter(\.ok).count
                Button {
                    showSources.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Text("\(doc.results.count) \(doc.results.count == 1 ? "result" : "results") · " + (model.searchStillRunning ? "\(answered) sources answered so far" : "\(answered) of \(doc.sources.count) sources answered"))
                        Image(systemName: "info.circle")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .popover(isPresented: $showSources, arrowEdge: .bottom) { SourcesPopover(doc: doc) }
                .accessibilityHint("Shows which sources answered")
                if model.searchStillRunning {
                    ProgressView().controlSize(.small)
                    Text("Still searching…").foregroundStyle(.secondary)
                    Button("Cancel") { model.cancelSearch() }
                        .buttonStyle(.link)
                        .keyboardShortcut(.cancelAction)
                }
            default:
                Text(" ")
            }
        }
        .font(.callout)
        .frame(height: 18)
    }
}

private struct SourcesPopover: View {
    let doc: SearchDocument

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
            ForEach(doc.sources.keys.sorted(), id: \.self) { key in
                let outcome = doc.sources[key]!
                GridRow {
                    Image(systemName: outcome.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(outcome.ok ? Color.green : Color.red)
                        .accessibilityLabel(outcome.ok ? "Answered" : "Failed")
                    Text(Sources.label(key)).fontWeight(.medium)
                    Text(outcome.ok ? "\(outcome.count) found" : (outcome.error ?? outcome.code ?? "failed"))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: 260, alignment: .leading)
                }
            }
        }
        .font(.callout)
        .padding(14)
    }
}

private struct ResultsTable: View {
    let results: [SearchResult]
    @Binding var sortOrder: [KeyPathComparator<SearchResult>]

    var body: some View {
        Table(results, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { r in
                Text(r.name).lineLimit(1).help(r.name)
            }
            .width(min: 240, ideal: 420)
            // Download sits next to the name (owner 2026-11-29), not off at the far right.
            TableColumn("") { r in
                DownloadButton(result: r)
            }
            .width(112)
            TableColumn("Size", value: \.sizeBytes) { r in
                Text(r.sizeBytes > 0 ? Format.bytes(r.sizeBytes) : "–").monospacedDigit()
            }
            .width(min: 70, ideal: 84)
            TableColumn("Seeds / Leechers", value: \.seeders) { r in
                SwarmCell(result: r)
            }
            .width(min: 100, ideal: 116)
            TableColumn("Source", value: \.source) { r in
                Text(Sources.label(r.source)).foregroundStyle(.secondary)
            }
            .width(min: 70, ideal: 96)
            TableColumn("Age", value: \.addedOrZero) { r in
                Text(Format.relative(r.added)).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 70, ideal: 90)
        }
    }
}

private struct DownloadButton: View {
    @Environment(\.appModel) private var model
    let result: SearchResult

    var body: some View {
        if model.isKnown(result.id) {
            Label("Added", systemImage: "checkmark")
                .foregroundStyle(.secondary)
                .help(model.placeName(result.id).map { "Added to \($0)" } ?? "In your list")
                .accessibilityLabel("\(result.name) is in your list")
        } else {
            // A click downloads to the default folder; the arrow offers the other places.
            Menu("Download") {
                DestinationMenuItems { model.download(result, to: $0) }
                if model.canPickFiles {
                    Divider()
                    Menu("Choose Files and Download To") {
                        DestinationMenuItems { model.download(result, to: $0, chooseFiles: true) }
                    }
                }
            } primaryAction: {
                model.download(result)
            }
            .menuStyle(.button)
            .controlSize(.small)
            .fixedSize()
            .disabled(model.enginePhase != .running)
            .accessibilityLabel("Download \(result.name)")
            .accessibilityHint("Downloads to your downloads folder. Open the menu to choose another place.")
        }
    }
}

private struct SwarmCell: View {
    let result: SearchResult

    var body: some View {
        if !Sources.seedsKnown(result) {
            Text("–").foregroundStyle(.secondary)
                .help("This source doesn't report swarm health")
                .accessibilityLabel("Seeds unknown")
        } else {
            HStack(spacing: 3) {
                Text(Format.count(result.seeders))
                    .foregroundStyle(result.seeders > 0 ? Color.primary : Color.secondary)
                Text("/").foregroundStyle(.tertiary)
                Text(Format.count(result.leechers)).foregroundStyle(.secondary)
            }
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(result.seeders) seeds, \(result.leechers) leechers")
        }
    }
}

extension SearchResult {
    var addedOrZero: Double { added ?? 0 }
}
