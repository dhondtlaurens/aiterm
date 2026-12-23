import SwiftUI
import AiTermUI

/// The one checkbox of every form: its words, an optional explanation under them, and an optional tooltip.
struct CheckRow: View {
    let label: String
    @Binding var isOn: Bool
    var help: String?
    var tooltip: String?

    init(_ label: String, isOn: Binding<Bool>, help: String? = nil, tooltip: String? = nil) {
        self.label = label; self._isOn = isOn; self.help = help; self.tooltip = tooltip
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(isOn: $isOn) { Text(label).padding(.leading, Space.hairline) }.toggleStyle(.checkbox).font(Typography.body)
                .frame(minHeight: Size.control)
                .help(tooltip ?? "")
            // Close under its words: the row's own height already leaves room there.
            if let help { HelpText(help).padding(.leading, Space.section + Space.hairline).padding(.top, -Space.snug).padding(.bottom, Space.snug).environment(\.helpStyle, Typography.caption) }
        }
    }
}
