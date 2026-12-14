import Charts
import SwiftUI

/// A service's resource graphs: one measure per chart (never two scales on one chart), filled
/// in every 5 seconds while \(Edition.productName) is open.
struct MetricsView: View {
    @Environment(AppModel.self) private var model
    let controller: ServiceController
    @State private var range: TimeInterval = 900

    private var samples: [MetricSample] {
        let cutoff = Date().addingTimeInterval(-range)
        return (model.monitor.samples[controller.id] ?? []).filter { $0.time >= cutoff }
    }

    var body: some View {
        let samples = samples
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Picker("Time range", selection: $range) {
                        Text("15 minutes").tag(TimeInterval(900))
                        Text("1 hour").tag(TimeInterval(3600))
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Text("Updated every 5 seconds while \(Edition.productName) is open")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if samples.isEmpty {
                    ContentUnavailableView("No readings yet", systemImage: "chart.xyaxis.line",
                                           description: Text("Graphs appear while \(controller.module.displayName) is running."))
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    MetricChart(title: "CPU", unit: "% of one core", range: range, format: "%.1f%%",
                                points: samples.map { .init(time: $0.time, value: $0.cpu) }, minimumTop: 10)
                    MetricChart(title: "Memory", unit: "MB", range: range, format: "%.0f MB",
                                points: samples.map { .init(time: $0.time, value: $0.memoryMB) }, minimumTop: 50)
                    let requests = samples.compactMap { s in s.requestsPerSecond.map { MetricChart.Point(time: s.time, value: $0) } }
                    if !requests.isEmpty {
                        MetricChart(title: "Requests", unit: "per second", range: range, format: "%.1f/s",
                                    points: requests, minimumTop: 1)
                    }
                    let busy = samples.compactMap { s in s.busyWorkers.map { MetricChart.Point(time: s.time, value: Double($0)) } }
                    if !busy.isEmpty {
                        MetricChart(title: "Busy workers", unit: "handling requests", range: range, format: "%.0f",
                                    points: busy, minimumTop: 5)
                    }
                    let queries = samples.compactMap { s in s.queriesPerSecond.map { MetricChart.Point(time: s.time, value: $0) } }
                    if !queries.isEmpty {
                        MetricChart(title: "Queries", unit: "per second", range: range, format: "%.1f/s",
                                    points: queries, minimumTop: 1)
                    }
                    let connections = samples.compactMap { s in s.connections.map { MetricChart.Point(time: s.time, value: Double($0)) } }
                    if !connections.isEmpty {
                        MetricChart(title: "Connections", unit: "open", range: range, format: "%.0f",
                                    points: connections, minimumTop: 5)
                    }
                    let traffic = samples.compactMap { s in s.kilobytesPerSecond.map { MetricChart.Point(time: s.time, value: $0) } }
                    if !traffic.isEmpty {
                        MetricChart(title: "Traffic sent", unit: "KB per second", range: range, format: "%.1f KB/s",
                                    points: traffic, minimumTop: 10)
                    }
                }
            }
            .padding(20)
        }
    }
}

/// One line chart: title and latest value above, a hover read-out on the line.
struct MetricChart: View {
    struct Point: Identifiable {
        let time: Date
        let value: Double
        var id: Date { time }
    }

    let title: String
    let unit: String
    let range: TimeInterval
    let format: String
    let points: [Point]
    /// Keeps a quiet service's chart from magnifying tiny wobbles.
    let minimumTop: Double

    @State private var hovered: Date?

    private var highlighted: Point? {
        guard let hovered else { return nil }
        return points.min { abs($0.time.timeIntervalSince(hovered)) < abs($1.time.timeIntervalSince(hovered)) }
    }

    var body: some View {
        let top = max((points.map(\.value).max() ?? 0) * 1.15, minimumTop)
        let now = Date()
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                Text(unit).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if let latest = points.last {
                    Text(String(format: format, latest.value))
                        .font(.title3.monospacedDigit())
                        .help("Latest reading")
                }
            }
            Chart {
                ForEach(points) { point in
                    LineMark(x: .value("Time", point.time), y: .value(title, point.value))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                if let point = highlighted {
                    RuleMark(x: .value("Time", point.time))
                        .foregroundStyle(.secondary.opacity(0.4))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Time", point.time), y: .value(title, point.value))
                        .symbolSize(64)
                        .annotation(position: .top, spacing: 6, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            VStack(spacing: 2) {
                                Text(String(format: format, point.value)).font(.callout.monospacedDigit().bold())
                                Text(point.time.formatted(date: .omitted, time: .standard)).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                        }
                }
            }
            .chartXScale(domain: now.addingTimeInterval(-range)...now)
            .chartYScale(domain: 0...top)
            .chartXSelection(value: $hovered)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) {
                    AxisGridLine().foregroundStyle(.quaternary)
                    AxisValueLabel()
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) {
                    AxisGridLine().foregroundStyle(.clear)
                    AxisTick().foregroundStyle(.quaternary)
                    AxisValueLabel(format: .dateTime.hour().minute())
                }
            }
            .frame(height: 130)
            .accessibilityLabel("\(title), \(unit)")
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}
