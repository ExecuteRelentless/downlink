import SwiftUI
import DownlinkKit

/// The scope buttons and the name filter above the list.
struct FilterBar: View {
    @Environment(\.appModel) private var model
    @Environment(\.windowState) private var ui
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var ui = ui
        let counts = TransferFilter.counts(model.transfers)
        let musicCount = model.transfers.filter(\.isMusic).count
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(TransferFilter.allCases, id: \.self) { filter in
                        let count = counts[filter] ?? 0
                        let summary = "\(filter.title), \(count) \(count == 1 ? "transfer" : "transfers")"
                        Toggle(
                            filter.title,
                            isOn: Binding(
                                get: { ui.filterSelection == .transfer(filter) },
                                set: { if $0 { ui.filterSelection = .transfer(filter) } }
                            )
                        )
                        .toggleStyle(.button)
                        .buttonStyle(.accessoryBar)
                        .fixedSize()
                        .help(summary)
                        .accessibilityLabel(filter.title)
                        .accessibilityValue("\(count) \(count == 1 ? "transfer" : "transfers")")
                    }
                    let musicSummary = "Music, \(musicCount) \(musicCount == 1 ? "track" : "tracks")"
                    Toggle(
                        "Music",
                        isOn: Binding(
                            get: { ui.filterSelection == .music },
                            set: { if $0 { ui.filterSelection = .music } }
                        )
                    )
                    .toggleStyle(.button)
                    .buttonStyle(.accessoryBar)
                    .fixedSize()
                    .help(musicSummary)
                    .accessibilityLabel("Music")
                    .accessibilityValue("\(musicCount) \(musicCount == 1 ? "track" : "tracks")")
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            FilterField(text: $ui.filterText, focused: $fieldFocused)
        }
        .controlSize(.small)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: ui.filterFocusRequest) { fieldFocused = true }
    }
}

private struct FilterField: View {
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter", text: $text)
                .textFieldStyle(.plain)
                .focused(focused)
                .accessibilityLabel("Filter transfers by name")
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.tertiary)
                .help("Clear filter")
                .accessibilityLabel("Clear filter")
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 6)
        .frame(minWidth: 80, idealWidth: 150, maxWidth: 150)
        .frame(height: 20)
        .background(.background, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(focused.wrappedValue ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.15))
        }
    }
}
