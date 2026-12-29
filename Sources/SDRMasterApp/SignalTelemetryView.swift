import SDRMasterCore
import SwiftUI

struct SignalTelemetryView: View {
    let telemetry: DemodTelemetry

    private var snrFraction: Double {
        min(max((Double(telemetry.snrDb) - 0.0) / 30.0, 0.0), 1.0)
    }

    private var snrColor: Color {
        if !telemetry.ofdmLocked { return .gray }
        if telemetry.snrDb >= 15 { return .green }
        if telemetry.snrDb >= 8 { return .yellow }
        return .orange
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                lockBadge("OFDM", locked: telemetry.ofdmLocked)
                lockBadge("TMCC", locked: telemetry.tmccLocked)
                lockBadge("TS", locked: telemetry.tsLocked)

                if telemetry.ewsFlag {
                    Label("緊急警報", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.red, in: Capsule())
                }

                ProgressView(value: snrFraction)
                    .tint(snrColor)
                    .frame(width: 80)

                Text(String(format: "SNR %4.1f dB · MER %4.1f dB", telemetry.snrDb, telemetry.merDb))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: 158, alignment: .leading)

                Spacer(minLength: 4)

                Text("\(telemetry.modulationLabel) · \(telemetry.codeRateLabel) · GI \(telemetry.guardIntervalLabel) · \(telemetry.tmccLocked ? "I=\(telemetry.timeInterleaving)" : "I=-")")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(spacing: 12) {
                inlineMetric("CFO", String(format: "%+.0fHz", telemetry.cfoHz))
                inlineMetric("SCO", String(format: "%+.1fppm", telemetry.scoPpm))
                inlineMetric("RF", String(format: "%+.1fdBFS", telemetry.signalLevelDbfs))
                inlineMetric("BR", telemetry.tsLocked ? String(format: "%.1fkbps", telemetry.tsBitrateKbps) : "-")
                inlineMetric("TS", "\(telemetry.tsPackets)")
                inlineMetric("RS訂正", "\(telemetry.rsCorrectedBytes)B")
                inlineMetric("RS誤り", "\(telemetry.rsUncorrectable)", alert: telemetry.rsUncorrectable > 0)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func lockBadge(_ title: String, locked: Bool) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(locked ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 6, height: 6)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(locked ? .primary : .secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private func inlineMetric(_ label: String, _ value: String, alert: Bool = false) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(alert ? Color.orange : Color.primary)
        }
        .lineLimit(1)
    }
}
