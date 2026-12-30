import SwiftUI

extension View {
    fileprivate func modelBadge(_ color: Color) -> some View {
        font(.callout.monospacedDigit().weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.17), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct LatencyBadge: View {
    let latency: ModelLatency
    private var tint: Color {
        switch latency.tier {
        case .fast: .teal
        case .medium: .orange
        case .slow: .pink
        }
    }

    var body: some View {
        Text(latency.label).modelBadge(tint).fixedSize()
            .accessibilityLabel("Latency".localized + " " + latency.label)
            .help(latency.detail)
    }
}

extension ModelHourlyEstimate {
    var pickerPrice: String {
        if let usd { return ModelPricing.usd(usd) }
        return basis == .insufficientData ? "Not enough data".localized : "Unpriced".localized
    }

    var pickerBasis: String {
        switch basis {
        case .baseline: "Baseline".localized
        case .observed: "Observed".localized
        case .minuteRate: "Per minute".localized
        default: ""
        }
    }
}

struct ModelPicker: View {
    let models: [String]
    let selected: String
    let summary: (String) -> ModelStats.Summary
    let select: (String) -> Void
    @State private var showing = false

    var body: some View {
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 5) {
                Text("Models")
                Image(systemName: "chevron.down").font(.caption)
            }
        }
        .fixedSize()
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            ModelChoices(models: models, selected: selected, summary: summary) { name in
                showing = false
                select(name)
            }
        }
    }
}

struct ModelChoices: View {
    let models: [String]
    let selected: String
    let summary: (String) -> ModelStats.Summary
    let select: (String) -> Void
    @State private var highlighted: String?
    @Environment(\.dismiss) private var dismiss
    private let priceWidth: CGFloat = 172
    private let timeWidth: CGFloat = 112

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 8) {
                Text("Model").padding(.leading, 22).frame(maxWidth: .infinity, alignment: .leading)
                Text("Est. USD / active hr").frame(width: priceWidth, alignment: .trailing)
                Text("Response time").frame(width: timeWidth, alignment: .trailing)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.vertical, 6)
            Divider()
            ForEach(models, id: \.self) { name in
                row(name, summary(name))
            }
        }
        .padding(8).frame(width: 608).fixedSize(horizontal: false, vertical: true)
        .focusable().focusEffectDisabled()
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) {
            guard let name = highlighted ?? models.first(where: { $0 == selected }) else { return .ignored }
            select(name)
            return .handled
        }
        .onExitCommand { dismiss() }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        guard !models.isEmpty else { return .ignored }
        let index = models.firstIndex(of: highlighted ?? selected) ?? (step > 0 ? -1 : models.count)
        highlighted = models[min(max(index + step, 0), models.count - 1)]
        return .handled
    }

    private func row(_ name: String, _ stats: ModelStats.Summary) -> some View {
        let estimate = stats.estimate
        return Button {
            select(name)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                    .frame(width: 14).opacity(name == selected ? 1 : 0)
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    Text(estimate.pickerBasis).font(.caption).foregroundStyle(.secondary)
                    Text(estimate.pickerPrice).modelBadge(.indigo)
                }.frame(width: priceWidth, alignment: .trailing)
                LatencyBadge(latency: stats.latency).frame(width: timeWidth, alignment: .trailing)
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(Color.primary.opacity(highlighted == name ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { highlighted = name } else if highlighted == name { highlighted = nil }
        }
        .help([name, estimate.summary, stats.latency.detail].joined(separator: "\n"))
        .accessibilityLabel(
            [name, estimate.summary, "Latency".localized + " " + stats.latency.label].joined(separator: ", ")
        )
        .accessibilityAddTraits(name == selected ? .isSelected : [])
    }
}

struct ModelRateView: View {
    let summary: ModelStats.Summary
    private var estimate: ModelHourlyEstimate { summary.estimate }
    private var latency: ModelLatency { summary.latency }
    var extraDetail: String?
    @State private var showDetails = false

    var body: some View {
        HStack(spacing: 8) {
            Text(estimate.summary).fixedSize(horizontal: false, vertical: true)
                .modelBadge(.indigo)
                .help(estimate.details)
            LatencyBadge(latency: latency)
            Spacer(minLength: 0)
            Button("Details") { showDetails.toggle() }
                .buttonStyle(.borderless)
                .popover(isPresented: $showDetails, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(estimate.summary).font(.headline)
                        Text(estimate.details)
                        if let extraDetail { Text(extraDetail) }
                        Divider()
                        Text("\(Text(latency.label).fontWeight(.semibold)) \(latency.detail)")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16).frame(width: 336)
                    .foregroundStyle(.primary)
                }
        }
    }
}
