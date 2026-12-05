import SwiftUI
import WebKit

struct MiniMaxLoginView: View {
  @ObservedObject var session: MiniMaxLoginSession
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Connect MiniMax usage").font(.title2.weight(.semibold))
        Spacer()
        Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
      }
      MiniMaxConsoleWebView(webView: session.webView).frame(minWidth: 680, minHeight: 430)
      Text(session.message).font(.callout).foregroundStyle(.secondary)
      HStack {
        Button("Load Groups") { session.loadGroups() }
        if !session.groups.isEmpty {
          Picker("Console group", selection: $session.selectedGroupID) {
            Text("Select a group").tag("")
            ForEach(session.groups, id: \.id) { group in
              Text(group.displayName == group.id ? group.id : "\(group.displayName) (\(group.id))").tag(group.id)
            }
          }
          .frame(maxWidth: 340)
        }
        Spacer()
        if session.isBusy { ProgressView().controlSize(.small) }
        Button("Connect Group") { session.connect() }
          .buttonStyle(.borderedProminent)
          .disabled(session.selectedGroupID.isEmpty)
      }.disabled(session.isBusy)
    }
    .padding(20)
    .frame(width: 840, height: 640)
  }
}

private struct MiniMaxConsoleWebView: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ view: WKWebView, context: Context) {}
}
