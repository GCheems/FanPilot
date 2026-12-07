import AppKit
import SwiftUI

struct ApplicationCPUPopover: View {
    private struct Row: Identifiable {
        let id: String
        let name: String
        let icon: NSImage?
        let usage: Double
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rows: [Row]?
    @ScaledMetric(relativeTo: .body) private var rowHeight = 32.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("应用 CPU 占用")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Label("关闭应用 CPU 占用", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(ClearGlassButtonStyle(isCircular: true))
                .help("关闭")
                .keyboardShortcut(.cancelAction)
            }

            Divider()

            if let rows, !rows.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            HStack(spacing: 8) {
                                Group {
                                    if let icon = row.icon {
                                        Image(nsImage: icon).resizable().scaledToFit()
                                    } else {
                                        Image(systemName: "app")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(width: 18, height: 18)
                                .accessibilityHidden(true)

                                Text(row.name)
                                    .lineLimit(1)
                                    .help(row.name)
                                Spacer(minLength: 8)
                                Text(row.usage, format: .percent.precision(.fractionLength(1)))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                            .padding(.trailing, 8)
                            .frame(height: rowHeight)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .frame(height: CGFloat(min(rows.count, 7)) * rowHeight)
            } else if rows == nil {
                samplingIndicator
            } else {
                Text("暂时无法读取应用 CPU 占用")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 2 * rowHeight)
            }
        }
        .padding(14)
        .frame(width: 300)
        .task { await sampleApplications() }
    }

    private var samplingIndicator: some View {
        FanRotorIcon(tier: reduceMotion ? nil : .high, emphasized: true)
            .frame(width: 20, height: 20)
            .scaleEffect(1.5)
            .frame(width: 42, height: 42)
            .background(Color.accentColor.opacity(0.12), in: .circle)
            .overlay {
                Circle().strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
            }
            .frame(maxWidth: .infinity, minHeight: 2 * rowHeight)
            .accessibilityRepresentation {
                ProgressView("正在采样应用 CPU 占用")
            }
    }

    private func sampleApplications() async {
        let reader = ApplicationCPUReader()
        rows = nil

        while !Task.isCancelled {
            var pathsByPID: [pid_t: String] = [:]
            var applications: [String: NSRunningApplication] = [:]
            for app in NSWorkspace.shared.runningApplications where app.activationPolicy != .prohibited {
                guard let url = app.bundleURL, app.processIdentifier > 0 else { continue }
                let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
                pathsByPID[app.processIdentifier] = path
                applications[path] = app
            }

            let usage = await reader.read(applications: pathsByPID)
            guard !Task.isCancelled else { return }
            if let usage {
                rows = usage.compactMap { path, ratio in
                    guard let app = applications[path] else { return nil }
                    let name = app.localizedName ?? URL(filePath: path).deletingPathExtension().lastPathComponent
                    return Row(id: path, name: name, icon: app.icon, usage: ratio)
                }.sorted { lhs, rhs in
                    if lhs.usage != rhs.usage { return lhs.usage > rhs.usage }
                    let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
                    return nameOrder == .orderedSame ? lhs.id < rhs.id : nameOrder == .orderedAscending
                }
            }

            do {
                try await Task.sleep(for: .seconds(2), tolerance: .milliseconds(100))
            } catch {
                return
            }
        }
    }
}
