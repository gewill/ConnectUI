import SwiftUI

struct OpenSourceScene: View {
  var body: some View {
    ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(allOpenSourceModels, id: \.name) { model in
          NavigationLink(value: PathManager.Target.openSource(model)) {
            HStack(spacing: 12) {
              Image(systemName: "shippingbox").foregroundStyle(.tint).accessibilityHidden(true)
              VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: model.name).font(.headline)
                Text(verbatim: [model.type, model.version].filter { !$0.isEmpty }.joined(separator: " · "))
                  .font(.subheadline).foregroundStyle(.secondary)
              }
              Spacer(minLength: 0)
              Image(systemName: "chevron.forward").font(.caption.bold())
                .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
          }.buttonStyle(WorkspacePress())
          if model.name != allOpenSourceModels.last?.name { Divider() }
        }
      }.proCard().padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .navigationTitle("Open Source")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
}
