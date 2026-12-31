import SwiftUI
import StoreKit

struct ShopView: View {
  let isTip: Bool
  @ObservedObject private var shop = Purchases.shared
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          Image(systemName: isTip ? "heart.fill" : "person.2.fill")
            .font(.largeTitle).foregroundStyle(.tint).accessibilityHidden(true)
          if isTip {
            Text("Tips are optional and unlock no features. You can tip more than once.")
            if let count = shop.tips {
              LabeledContent("Tips on this device", value: count.formatted()).font(.headline)
            } else { Text("Tip count unavailable.") }
            Text("This count stays on this device and may reset if you delete the app.")
              .font(.footnote).foregroundStyle(.secondary)
            ForEach(ShopItem.allCases.filter { $0 != .pro }) { item in
              offer(item)
            }
          } else {
            Text("Save and switch between multiple App Store Connect accounts.")
              .font(.title3.bold())
            Text("All other features are free with one account.")
            if shop.pro {
              Label("Pro unlocked", systemImage: "checkmark.seal.fill").foregroundStyle(.tint)
            } else {
              Text("One-time purchase").font(.subheadline).foregroundStyle(.secondary)
              offer(.pro)
            }
            Button("Restore purchases") { Task { await shop.restore() } }.frame(minHeight: 44)
          }
          if (shop.loading && shop.products.isEmpty) || shop.busy { ProgressView() }
          if !shop.loading && (isTip ? ShopItem.allCases.contains { $0 != .pro && shop.products[$0] == nil }
                                     : !shop.pro && shop.products[.pro] == nil) {
            Text("Store unavailable.").foregroundStyle(.secondary)
            Button("Retry") { Task { await shop.load() } }.frame(minHeight: 44)
          }
          if let message = shop.message { Text(message).font(.callout) }
        }
        .frame(maxWidth: 480, alignment: .leading).padding(24)
        .disabled(shop.busy)
      }
      .navigationTitle(Text(isTip ? LocalizedStringKey("Tips") : LocalizedStringKey("ConnectUI Pro")))
      .toolbar {
        ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
      }
    }
    .workspaceScale()
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    #if os(macOS)
    .frame(minWidth: 450, minHeight: 480)
    #endif
    .task {
      shop.clearMessage()
      await shop.load()
    }
  }

  @ViewBuilder private func offer(_ item: ShopItem) -> some View {
    if let product = shop.products[item] {
      Button { Task { await shop.buy(item) } } label: {
        ViewThatFits(in: .horizontal) {
          HStack {
            Text(verbatim: product.displayName).fixedSize()
            Spacer()
            Text(verbatim: product.displayPrice).fixedSize()
          }
          VStack {
            Text(verbatim: product.displayName)
            Text(verbatim: product.displayPrice)
          }.frame(maxWidth: .infinity)
        }.frame(minHeight: 38)
      }.buttonStyle(.borderedProminent)
    }
  }
}
