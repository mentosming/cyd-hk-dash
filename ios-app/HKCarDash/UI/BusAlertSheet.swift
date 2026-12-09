// Shared native bell trigger button and one-shot KMB bus arrival alert sheet.
// Uses existing YauGak typography and pale ivory / salmon / jade palette.
// Opens notification permissions ONLY after the user taps 「開啟提醒」,
// and shows armed state ONLY on confirmed server response.
import SwiftUI
import UIKit

// MARK: - Native Bell Trigger Control

struct BusAlertBellButton: View {
    let target: BusAlertTarget
    @ObservedObject var manager: BusAlertManager
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        let record = manager.record(for: target)
        let isArmed = record?.state == .armed
        let isSending = record?.state == .sending
        let isUnresolved = manager.pendingArmAttempt(for: target) != nil && !isArmed && !isSending
        let isBusy = manager.isInFlight(for: target)

        Button(action: action) {
            HStack(spacing: compact ? 3 : 4) {
                if isBusy {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(isArmed ? Brand.hkTeal : Brand.kmbRed)
                } else {
                    Image(systemName: iconName(isArmed: isArmed, isSending: isSending, isUnresolved: isUnresolved))
                        .font(.system(size: compact ? 11 : 12, weight: .bold))
                }
                if !compact || isArmed || isSending || isUnresolved {
                    Text(buttonTitle(record: record, isArmed: isArmed, isSending: isSending, isUnresolved: isUnresolved))
                        .font(Brand.textMedium(compact ? 10 : 12, relativeTo: .caption))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(foregroundColor(isArmed: isArmed, isSending: isSending, isUnresolved: isUnresolved))
            .padding(.horizontal, compact ? 7 : 10)
            .padding(.vertical, compact ? 4 : 5)
            .background(backgroundColor(isArmed: isArmed, isSending: isSending, isUnresolved: isUnresolved), in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    borderColor(isArmed: isArmed, isSending: isSending, isUnresolved: isUnresolved),
                    lineWidth: 1)
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(record: record, isArmed: isArmed, isSending: isSending, isUnresolved: isUnresolved))
        .accessibilityHint("開啟單次巴士到站提醒設定")
    }

    private func iconName(isArmed: Bool, isSending: Bool, isUnresolved: Bool) -> String {
        if isArmed { return "bell.fill" }
        if isSending { return "bell.badge.waveform.fill" }
        if isUnresolved { return "bell.badge" }
        return "bell"
    }

    private func buttonTitle(record: BusAlertRecord?, isArmed: Bool, isSending: Bool, isUnresolved: Bool) -> String {
        if isArmed, let mins = record?.leadMinutes {
            return compact ? "\(mins)分" : "\(mins)分提醒"
        }
        if isSending {
            return "發送中"
        }
        if isUnresolved {
            return "待確認"
        }
        return "提醒"
    }

    private func foregroundColor(isArmed: Bool, isSending: Bool, isUnresolved: Bool) -> Color {
        if isArmed { return Brand.hkTeal }
        if isSending || isUnresolved { return Brand.meterAmber }
        return Brand.kmbRed
    }

    private func backgroundColor(isArmed: Bool, isSending: Bool, isUnresolved: Bool) -> Color {
        if isArmed { return Brand.hkTealLight }
        if isSending || isUnresolved { return Brand.sunBottom }
        return Brand.ivoryCard
    }

    private func borderColor(isArmed: Bool, isSending: Bool, isUnresolved: Bool) -> Color {
        if isArmed { return Brand.hkTeal.opacity(0.55) }
        if isSending || isUnresolved { return Brand.meterAmber.opacity(0.6) }
        return Brand.stationPinkBorder.opacity(0.65)
    }

    private func accessibilityLabel(record: BusAlertRecord?, isArmed: Bool, isSending: Bool, isUnresolved: Bool) -> String {
        let stopPart = target.stopName.isEmpty ? target.stopId : target.stopName
        if isArmed, let mins = record?.leadMinutes {
            return "\(target.route)於\(stopPart)已開啟提前\(mins)分鐘到站提醒"
        }
        if isSending {
            return "\(target.route)於\(stopPart)到站提醒正在發送中"
        }
        if isUnresolved {
            return "\(target.route)於\(stopPart)到站提醒待伺服器確認"
        }
        return "設定\(target.route)於\(stopPart)到站提醒"
    }
}

// MARK: - One-Shot Bus Alert Sheet

struct BusAlertSheet: View {
    let target: BusAlertTarget
    @ObservedObject var manager: BusAlertManager

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var selectedLead: BusAlertLeadMinutes = .defaultValue

    private var record: BusAlertRecord? {
        manager.record(for: target)
    }

    private var pendingAttempt: BusAlertManager.PendingArmAttempt? {
        manager.pendingArmAttempt(for: target)
    }

    private var isConfirmedArmed: Bool {
        record?.state == .armed
    }

    private var isSending: Bool {
        record?.state == .sending
    }

    private var hasUnresolvedAttempt: Bool {
        pendingAttempt != nil && !isConfirmedArmed && !isSending
    }

    private var isInFlight: Bool {
        manager.isInFlight(for: target)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    routeSummaryCard
                    leadTimeSection
                    statusAndActionSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .background(Brand.ivory.ignoresSafeArea())
            .navigationTitle("巴士到站提醒")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("關閉") { dismiss() }
                        .font(Brand.textMedium(15, relativeTo: .body))
                        .foregroundStyle(Brand.ink)
                }
            }
            .task {
                syncSelectedLead()
                await manager.refreshPermissionStatus()
                await manager.refreshAlert(for: target)
                syncSelectedLead()
            }
            .onChange(of: manager.pendingArmAttempt(for: target)) { _, newPending in
                if let newPending {
                    selectedLead = newPending.leadMinutes
                }
            }
        }
        .environment(\.colorScheme, .light)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - 1A-like KMB Route & Stop Summary Card (Salmon + Ivory)

    private var routeSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Text(target.route)
                    .font(Brand.displayHeavy(24, relativeTo: .title2))
                    .foregroundStyle(Brand.ivoryCard)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Brand.kmbRed, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Brand.inkBorder.opacity(0.6), lineWidth: 1.2)
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(target.destTc.isEmpty ? "九巴路線 \(target.route)" : "往 \(target.destTc)")
                        .font(Brand.displayExtraBold(17, relativeTo: .headline))
                        .foregroundStyle(Brand.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    HStack(spacing: 6) {
                        metaChip(target.directionLabel)
                        if target.serviceType != 1 {
                            metaChip("特別班 \(target.serviceType)")
                        }
                        if let seq = target.stopSequence {
                            metaChip("第 \(seq) 站")
                        }
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Image(systemName: "mappin.and.ellipse")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Brand.kmbRed)
                Text(target.stopName.isEmpty ? "站碼 \(target.stopId)" : target.stopName)
                    .font(Brand.textMedium(14, relativeTo: .subheadline))
                    .foregroundStyle(Brand.ink)
                    .lineLimit(2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.ivoryCard.opacity(0.9), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text("單次提醒：當此站實時班次預計喺指定時間內到站時，只發送一次推送通知（不觸發原定班次），點按通知可直接返回此車站。")
                .font(Brand.textRegular(12, relativeTo: .caption))
                .foregroundStyle(Brand.inkMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [Brand.stationPink, Brand.stationPinkSoft],
                startPoint: .topLeading,
                endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Brand.inkBorder.opacity(0.8), lineWidth: 1.5)
        )
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(Brand.textMedium(11, relativeTo: .caption2))
            .foregroundStyle(Brand.kmbRed)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Brand.ivoryCard, in: Capsule())
            .overlay(Capsule().strokeBorder(Brand.stationPinkBorder.opacity(0.55), lineWidth: 1))
    }

    // MARK: - Lead Time Selection (3 / 5 / 10 min, default 5)

    private var leadTimeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("到站前幾耐提醒你？")
                .font(Brand.displayExtraBold(15, relativeTo: .subheadline))
                .foregroundStyle(Brand.ink)

            HStack(spacing: 10) {
                ForEach(BusAlertLeadMinutes.allCases) { option in
                    let isSelected = selectedLead == option
                    Button {
                        selectedLead = option
                    } label: {
                        VStack(spacing: 2) {
                            Text("\(option.rawValue)")
                                .font(Brand.displayHeavy(22, relativeTo: .title3))
                                .monospacedDigit()
                            Text("分鐘")
                                .font(Brand.textMedium(12, relativeTo: .caption))
                        }
                        .foregroundStyle(isSelected ? Brand.ivoryCard : Brand.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            isSelected ? Brand.hkTeal : Brand.ivoryCard,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Brand.inkBorder : Brand.inkBorder.opacity(0.35),
                                    lineWidth: isSelected ? 1.6 : 1.1)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isConfirmedArmed || isSending || hasUnresolvedAttempt || isInFlight)
                    .opacity((isConfirmedArmed || isSending || hasUnresolvedAttempt) && !isSelected ? 0.55 : 1)
                    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                    .accessibilityLabel("提前\(option.rawValue)分鐘提醒")
                }
            }
        }
    }

    // MARK: - Status Banners & Actions

    @ViewBuilder
    private var statusAndActionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !manager.isConfigured {
                bannerCard(
                    icon: "exclamationmark.triangle.fill",
                    tint: Brand.meterAmber,
                    background: Brand.sunBottom,
                    title: "尚未設定提醒伺服器",
                    message: "此版本未配置有效嘅 HTTPS BusAlertsBaseURL，暫時未能開啟推送提醒。")
            }

            if manager.permissionStatus == .denied {
                VStack(alignment: .leading, spacing: 8) {
                    bannerCard(
                        icon: "bell.slash.fill",
                        tint: Brand.vermilion,
                        background: Brand.stationPink,
                        title: "系統通知權限已關閉",
                        message: "請到 iOS「設定」開啟「香港有格」嘅通知權限，先可以收到巴士到站提醒。")
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    } label: {
                        Label("打開系統設定", systemImage: "gear")
                            .font(Brand.textMedium(14, relativeTo: .subheadline))
                            .foregroundStyle(Brand.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Brand.inkBorder.opacity(0.45), lineWidth: 1.2)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            if let errorMsg = manager.errorMessage(for: target) {
                bannerCard(
                    icon: "xmark.octagon.fill",
                    tint: Brand.vermilion,
                    background: Brand.stationPink,
                    title: "操作未完成",
                    message: errorMsg)
            }

            if isConfirmedArmed, let rec = record {
                VStack(alignment: .leading, spacing: 10) {
                    bannerCard(
                        icon: "checkmark.seal.fill",
                        tint: Brand.hkTeal,
                        background: Brand.hkTealLight,
                        title: "已開啟單次提醒（提前 \(rec.leadMinutes) 分鐘）",
                        message: "伺服器已確認生效，有效至 \(WidgetFormat.clockTimeText(rec.expiresAt))。")

                    Button {
                        Task { await manager.cancel(target: target) }
                    } label: {
                        HStack(spacing: 8) {
                            if isInFlight {
                                ProgressView().controlSize(.small).tint(Brand.kmbRed)
                            } else {
                                Image(systemName: "bell.slash")
                            }
                            Text(isInFlight ? "取消中…" : "取消提醒")
                                .font(Brand.displayExtraBold(15, relativeTo: .headline))
                        }
                        .foregroundStyle(Brand.kmbRed)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Brand.kmbRed.opacity(0.75), lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isInFlight)
                }
            } else if isSending {
                VStack(alignment: .leading, spacing: 10) {
                    bannerCard(
                        icon: "paperplane.circle.fill",
                        tint: Brand.meterAmber,
                        background: Brand.sunBottom,
                        title: "提醒正在發送中",
                        message: "伺服器正在發送此推送通知，現時無法取消。")

                    Button {
                        Task { await manager.refreshAlert(for: target) }
                    } label: {
                        Label("重新檢查狀態", systemImage: "arrow.clockwise")
                            .font(Brand.textMedium(14, relativeTo: .subheadline))
                            .foregroundStyle(Brand.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Brand.inkBorder.opacity(0.45), lineWidth: 1.2)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isInFlight)
                }
            } else if hasUnresolvedAttempt, let pending = pendingAttempt {
                VStack(alignment: .leading, spacing: 10) {
                    bannerCard(
                        icon: "questionmark.circle.fill",
                        tint: Brand.meterAmber,
                        background: Brand.sunBottom,
                        title: "未能確認提醒狀態（提前 \(pending.leadMinutes.rawValue) 分鐘）",
                        message: "上次開啟請求未收到伺服器最終回應。為免重複提醒，已鎖定提前時間，請先重新檢查狀態、以同一設定重試或取消。")

                    Button {
                        Task { await manager.refreshAlert(for: target) }
                    } label: {
                        Label("重新檢查狀態", systemImage: "arrow.clockwise")
                            .font(Brand.textMedium(14, relativeTo: .subheadline))
                            .foregroundStyle(Brand.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Brand.inkBorder.opacity(0.45), lineWidth: 1.2)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(isInFlight)

                    Button {
                        Task { await manager.arm(target: target, leadMinutes: pending.leadMinutes) }
                    } label: {
                        HStack(spacing: 8) {
                            if isInFlight {
                                ProgressView().controlSize(.small).tint(Brand.ivoryCard)
                            } else {
                                Image(systemName: "bell.badge.fill")
                            }
                            Text(isInFlight ? "正在重試開啟提醒…" : "重試開啟提醒（\(pending.leadMinutes.rawValue) 分鐘）")
                                .font(Brand.displayExtraBold(15, relativeTo: .headline))
                        }
                        .foregroundStyle(Brand.ivoryCard)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            manager.isConfigured ? Brand.hkTeal : Brand.inkMuted.opacity(0.45),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Brand.inkBorder.opacity(manager.isConfigured ? 0.85 : 0.25), lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!manager.isConfigured || isInFlight)

                    Button {
                        Task { await manager.cancel(target: target) }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "bell.slash")
                            Text(isInFlight ? "處理中…" : "取消未確認提醒")
                                .font(Brand.displayExtraBold(15, relativeTo: .headline))
                        }
                        .foregroundStyle(Brand.kmbRed)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Brand.ivoryCard, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(Brand.kmbRed.opacity(0.75), lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isInFlight)
                }
            } else {
                if let rec = record, rec.state.isTerminal {
                    Text(terminalStatusCaption(rec))
                        .font(Brand.textRegular(12, relativeTo: .caption))
                        .foregroundStyle(Brand.inkMuted)
                }

                Button {
                    Task { await manager.arm(target: target, leadMinutes: selectedLead) }
                } label: {
                    HStack(spacing: 8) {
                        if isInFlight {
                            ProgressView().controlSize(.small).tint(Brand.ivoryCard)
                        } else {
                            Image(systemName: "bell.badge.fill")
                        }
                        Text(isInFlight ? "正在向伺服器開啟提醒…" : "開啟提醒")
                            .font(Brand.displayExtraBold(16, relativeTo: .headline))
                    }
                    .foregroundStyle(Brand.ivoryCard)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        manager.isConfigured ? Brand.hkTeal : Brand.inkMuted.opacity(0.45),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Brand.inkBorder.opacity(manager.isConfigured ? 0.85 : 0.25), lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!manager.isConfigured || isInFlight)
            }
        }
    }

    private func bannerCard(
        icon: String,
        tint: Color,
        background: Color,
        title: String,
        message: String
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(tint)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Brand.displayExtraBold(14, relativeTo: .subheadline))
                    .foregroundStyle(Brand.ink)
                Text(message)
                    .font(Brand.textRegular(12, relativeTo: .caption))
                    .foregroundStyle(Brand.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(tint.opacity(0.45), lineWidth: 1.2)
        )
    }

    private func syncSelectedLead() {
        if let pending = manager.pendingArmAttempt(for: target) {
            selectedLead = pending.leadMinutes
        } else if let rec = manager.record(for: target),
                  let lead = BusAlertLeadMinutes(rawValue: rec.leadMinutes) {
            selectedLead = lead
        }
    }

    private func terminalStatusCaption(_ rec: BusAlertRecord) -> String {
        switch rec.state {
        case .sent: return "上次提醒已發送，你可以重新開啟一次新嘅到站提醒。"
        case .cancelled: return "上次提醒已取消。"
        case .expired: return "上次提醒已過期（\(WidgetFormat.clockTimeText(rec.expiresAt))），可以重新開啟。"
        case .failed: return "上次提醒未能送達，可以重新開啟。"
        case .armed, .sending: return ""
        }
    }
}
