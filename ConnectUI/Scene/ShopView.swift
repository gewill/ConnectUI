import SwiftUI
import StoreKit

struct ShopView: View {
  let isTip: Bool
  @ObservedObject private var shop = Purchases.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.workspaceAccent) private var accent
  @Environment(\.colorScheme) private var scheme
  @State private var purchasing: ShopItem?
  private var tint: Color { accent.tint(in: scheme) }

  private var offers: [ShopItem] {
    isTip ? [.small, .medium, .large] : (shop.pro ? [] : [.pro])
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: isTip ? "heart.fill" : "person.2.fill")
          .foregroundStyle(.white).frame(width: 32, height: 32)
          .background(accent.gradient, in: RoundedRectangle(cornerRadius: WorkspaceRadius.control))
          .accessibilityHidden(true)
        Text(isTip ? LocalizedStringKey("Tips") : "ConnectUI Pro").font(.headline)
        Spacer()
        if !isTip { ManualButton(chapter: .pro) }
        Button { dismiss() } label: {
          Image(systemName: "xmark").font(.body.bold())
            .frame(width: 32, height: 32).background(.primary.opacity(0.07), in: Circle())
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(WorkspacePress(.control)).accessibilityLabel("Done").keyboardShortcut(.cancelAction)
      }.padding(.leading, 22).padding(.trailing, 16).padding(.vertical, 10)

      GeometryReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            if Store.shared.demoTeam != nil {
              Label("Demo purchase", systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if isTip { tipSummary } else { proSummary }
            Spacer(minLength: 0)
            checkout
          }
          .padding(.horizontal, 22).padding(.top, 8).padding(.bottom, 16)
          .frame(maxWidth: 524, minHeight: proxy.size.height, alignment: .topLeading)
          .frame(maxWidth: .infinity)
          .disabled(shop.busy)
        }
      }
    }
    .environment(\.workspaceTint, tint)
    .tint(tint)
    .workspaceScale()
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    #if os(macOS)
    .frame(minWidth: 450, idealWidth: 520, minHeight: 480, idealHeight: 740)
    #endif
    .task {
      shop.clearMessage()
      async let catalog: Void = shop.load()
      if isTip { await shop.refreshTips() }
      await catalog
    }
  }

  private var proSummary: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Switch accounts with ease").font(.title.bold())
      Text("Save and switch between multiple App Store Connect accounts.")
        .foregroundStyle(.secondary)
      AccountDemo()
      Label("Switch without importing your key again.", systemImage: "key.fill")
      Label("Reports and reviews are cached separately for each account.", systemImage: "lock.fill")
      Text("All other features are free with one account.").font(.subheadline).foregroundStyle(.secondary)
    }
  }

  private var tipSummary: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Support ConnectUI").font(.title.bold())
      Text("Tips are optional and unlock no features. You can tip more than once.")
        .foregroundStyle(.secondary)
      if shop.waitingForTips {
        ProgressView("Checking tip history…")
      } else if let ledger = shop.ledger {
        VStack(spacing: 8) {
          LabeledContent("Total tips", value: ledger.count.formatted()).font(.headline)
          Divider()
          LabeledContent("Small tip", value: ledger.count(for: .small).formatted())
          LabeledContent("Medium tip", value: ledger.count(for: .medium).formatted())
          LabeledContent("Large tip", value: ledger.count(for: .large).formatted())
          if ledger.unclassified > 0 {
            LabeledContent("Unclassified", value: ledger.unclassified.formatted())
          }
        }.monospacedDigit().padding(16)
          .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: WorkspaceRadius.card))
      } else { Text("Tip count unavailable.") }
      Text("Includes saved tips and verified App Store history. Refunds are excluded.")
        .font(.footnote).foregroundStyle(.secondary)
    }
  }

  private var checkout: some View {
    VStack(spacing: 10) {
      if !isTip && shop.pro {
        Label("Pro unlocked", systemImage: "checkmark.seal.fill")
          .font(.headline).foregroundStyle(tint).padding(14).frame(maxWidth: .infinity)
          .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: WorkspaceRadius.notice))
      }
      ForEach(offers) { item in
        if let product = shop.products[item] { offer(item, price: product.displayPrice) }
      }
      if (shop.loading && shop.products.isEmpty) || (shop.busy && purchasing == nil) { ProgressView() }
      if !shop.loading && offers.contains(where: { shop.products[$0] == nil }) {
        Text("Store unavailable.").foregroundStyle(.secondary)
        Button("Retry") { Task { await shop.load() } }.frame(minHeight: 44)
      }
      Text(isTip ? LocalizedStringKey("Each tip is a one-time payment. No automatic renewal.")
                 : "One-time purchase. No automatic renewal.")
        .font(.subheadline).foregroundStyle(.secondary)
      if let message = shop.message { Text(message).font(.callout) }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) { restore; LegalLinks(horizontal: true) }.fixedSize()
        VStack(spacing: 0) { restore; LegalLinks(horizontal: true).fixedSize() }.fixedSize()
        VStack(spacing: 0) { restore; LegalLinks(centered: true) }
      }.font(.footnote)
    }.frame(maxWidth: .infinity).multilineTextAlignment(.center)
  }

  private var restore: some View {
    Button {
      Task { await shop.restore(tipHistory: isTip) }
    } label: {
      Text(isTip ? LocalizedStringKey("Restore tip history") : "Restore purchases")
        .bold().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }.buttonStyle(WorkspacePress()).foregroundStyle(tint)
  }

  private func offer(_ item: ShopItem, price: String) -> some View {
    Button {
      guard purchasing == nil else { return }
      purchasing = item
      Task {
        await shop.buy(item)
        purchasing = nil
      }
    } label: {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          Text(item.offerTitle).fixedSize()
          if isTip { Spacer() }
          priceLabel(price, for: item).fixedSize()
        }
        VStack { Text(item.offerTitle); priceLabel(price, for: item) }
      }
      .font(.headline).padding(.horizontal, 16).padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: isTip ? 48 : 54)
      .foregroundStyle(isTip ? tint : .white)
      .background {
        let shape = RoundedRectangle(cornerRadius: WorkspaceRadius.control)
        if isTip { shape.fill(tint.opacity(0.1)) } else { shape.fill(accent.gradient) }
      }.contentShape(Rectangle())
    }.buttonStyle(WorkspacePress())
  }

  // Keep the price in the layout so the button does not change size.
  private func priceLabel(_ price: String, for item: ShopItem) -> some View {
    let waiting = purchasing == item
    return ZStack {
      Text(verbatim: price).opacity(waiting ? 0 : 1)
      if waiting { ProgressView().controlSize(.small).tint(isTip ? tint : .white) }
    }
  }
}

private extension ShopItem {
  var offerTitle: LocalizedStringKey {
    switch self {
    case .pro: "Unlock multiple accounts"
    case .small: "Small tip"
    case .medium: "Medium tip"
    case .large: "Large tip"
    }
  }
}

private struct AccountDemo: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.workspaceTint) private var tint
  @Namespace private var selection
  @State private var team = false
  @State private var interacted = false

  var body: some View {
    VStack(spacing: 8) {
      Text("Account switch preview").font(.caption.bold()).foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true)
      row(false, "Personal", "person.fill")
      row(true, "Studio", "building.2.fill")
    }
    .padding(14)
    .background(tint.opacity(0.11).gradient, in: RoundedRectangle(cornerRadius: WorkspaceRadius.hero))
    .accessibilityElement(children: .contain).accessibilityLabel("Account switch preview")
    .task(id: reduceMotion) {
      guard !reduceMotion, !interacted else { return }
      do { try await Task.sleep(for: .milliseconds(1100)) } catch { return }
      if !interacted { team = true }
    }
    .animation(reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.85), value: team)
  }

  private func row(_ isTeam: Bool, _ title: LocalizedStringKey, _ icon: String) -> some View {
    Button {
      interacted = true
      team = isTeam
    } label: {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(isTeam ? Color.teal : tint)
          .frame(width: 34, height: 34)
          .background((isTeam ? Color.teal : tint).opacity(0.12), in: RoundedRectangle(cornerRadius: WorkspaceRadius.control))
        Text(title).font(.headline)
        Spacer()
        if isTeam == team {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(tint)
            .matchedGeometryEffect(id: "check", in: selection)
        }
      }.padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: WorkspaceRadius.notice))
        .overlay {
          if isTeam == team {
            RoundedRectangle(cornerRadius: WorkspaceRadius.notice).strokeBorder(tint, lineWidth: 2)
              .matchedGeometryEffect(id: "outline", in: selection)
          }
        }
        .contentShape(Rectangle())
    }.buttonStyle(.plain).accessibilityLabel(Text(title))
      .accessibilityAddTraits(isTeam == team ? .isSelected : [])
  }
}

// Compact links for the purchase footer, or full rows for Settings.
struct LegalLinks: View {
  var horizontal = false
  var centered = false
  private var compact: Bool { horizontal || centered }
  @Environment(\.locale) private var locale

  var body: some View {
    let language = LocaleConstants.match(locale.identifier)?.identifier ?? "en"
    let root = URL(string: "https://connectui.gewill.org/")!.appendingPathComponent(language)
    let layout = horizontal ? AnyLayout(HStackLayout(spacing: 16))
                            : AnyLayout(VStackLayout(alignment: .center, spacing: centered ? 0 : 4))
    layout {
      Link(destination: root.appendingPathComponent("privacy")) { linkLabel("Privacy Policy", "hand.raised") }
      if !compact { Divider() }
      Link(destination: root.appendingPathComponent("terms")) { linkLabel("Terms of Use", "doc.text") }
    }
  }

  @ViewBuilder private func linkLabel(_ title: LocalizedStringKey, _ symbol: String) -> some View {
    if compact {
      Text(title).font(.footnote)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    } else {
      SettingsRow(title, symbol, accessory: "arrow.up.right")
    }
  }
}
