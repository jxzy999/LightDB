import SwiftUI

struct SoftwareUpdateSection: View {
    @ObservedObject var updates: UpdateCenter

    var body: some View {
        Section("Software Update") {
            LabeledContent {
                Button {
                    updates.performPrimaryAction()
                } label: {
                    if updates.status.indicator == .relaunchToUpdate {
                        Text("Relaunch to Update")
                    } else {
                        Text("View Releases on GitHub")
                    }
                }
                .disabled(!updates.isPrimaryActionEnabled)
                .accessibilityIdentifier("software-update-action")
            } label: {
                Text(verbatim: "LightDB \(Bundle.main.appVersion)")
                    .accessibilityIdentifier("software-update-headline")
            }
            .accessibilityElement(children: .contain)
        }
    }
}
