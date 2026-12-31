import SwiftUI

struct OpenSourceDetailView: View {
  let model: OpenSourceModel

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 10) {
          Text(verbatim: model.name).font(.title2.bold())
          LabeledContent("Version", value: model.version.replaceEmpty())
          LabeledContent("Type", value: model.type)
        }.proCard()
        Text(verbatim: model.text).font(.body).lineSpacing(4)
          .fixedSize(horizontal: false, vertical: true)
      }
      .textSelection(.enabled)
      .padding(16).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .navigationTitle("Open Source")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }
}
