import SwiftUI
import Combine
import AppKit

/// First-run permission flow: one sentence per permission, a deep link to the exact
/// Privacy & Security pane, and automatic continuation once granted (spec §11).
struct OnboardingView: View {
    @ObservedObject var app: AppController
    @State private var input = Permissions.inputMonitoring
    @State private var access = Permissions.accessibility
    @State private var deviceOpenFailed = false
    @State private var inputAsked = false
    var done: () -> Void
    private let poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "hand.point.up.left.fill").font(.system(size: 40)).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Welcome to \(AppIdentity.name)").font(.title.bold())
                    Text("Your touch monitor becomes a real Mac touch surface.").foregroundStyle(.secondary)
                }
            }
            Text("macOS needs your OK for two things. Each one opens the right page in System Settings — switch \(AppIdentity.name) on there and come back.")
                .fixedSize(horizontal: false, vertical: true)

            permissionRow(granted: input, title: "Input Monitoring",
                          detail: "Lets \(AppIdentity.name) read finger positions from the touch panel.") {
                Permissions.requestInputMonitoring()
                // Give macOS a moment to add the entry before the list is drawn.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { Permissions.openInputMonitoringSettings() }
                inputAsked = true
            }
            if inputAsked && !input {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text("Not in the list? Click + under the list and pick \(AppIdentity.name), or drag it in from Finder.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Show in Finder") { Permissions.revealAppInFinder() }.controlSize(.small)
                }
                .padding(.leading, 36)
            }
            permissionRow(granted: access, title: "Accessibility",
                          detail: "Lets \(AppIdentity.name) move the pointer, click, scroll and zoom for you.") {
                Permissions.requestAccessibility()
                Permissions.openAccessibilitySettings()
            }

            if deviceOpenFailed {
                HStack {
                    Image(systemName: "arrow.clockwise.circle")
                    Text("macOS sometimes applies Input Monitoring only after a restart of the app.")
                    Spacer()
                    Button("Relaunch \(AppIdentity.name)") { app.relaunch() }
                }
                .padding(10)
                .background(.yellow.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                Text(input && access ? "All set — touch away." : "Waiting for permissions…")
                    .foregroundStyle(input && access ? .green : .secondary)
                Spacer()
                Button(input && access ? "Done" : "Later") { done() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
        .onReceive(poll) { _ in
            input = Permissions.inputMonitoring
            access = Permissions.accessibility
            app.permissionsChanged()
            deviceOpenFailed = input && app.statuses.contains { !$0.opened }
            if input && access && !deviceOpenFailed && !app.statuses.isEmpty {
                // Continue automatically once everything works.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { if Permissions.allGranted { done() } }
            }
        }
    }

    private func permissionRow(granted: Bool, title: String, detail: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .foregroundStyle(granted ? .green : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !granted { Button("Open Settings", action: action) }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }
}
