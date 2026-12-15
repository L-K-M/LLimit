import SwiftUI
import WebKit
import QuotaCore

struct BalanceLoginView: View {
  @ObservedObject var session: BalanceLoginSession
  let onClose: () -> Void

  private var instructions: String {
    switch session.service {
    case .lumo:
      return "Sign in to Lumo with an account that can view the API balance, then choose Connect Account. LLimit saves only your Lumo session cookie and its expiry. Reconnect when the session expires."
    case .longcat:
      return "Sign in to the Longcat API Platform, then choose Connect Account. Tracks your remaining token allowance and pack expiry. When no allowance is reported, each token increase sets a new estimated 100% baseline. Sign in again if Longcat expires the session."
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Connect \(session.service.provider.displayName)").font(.title2.weight(.semibold))
        Spacer()
        Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
      }
      Text(instructions)
        .font(.caption).foregroundStyle(.secondary)
      BalanceBrowserView(webView: session.webView)
        .frame(minWidth: 720, minHeight: 500)
      HStack {
        Text(session.message).font(.caption).fixedSize(horizontal: false, vertical: true)
        Spacer()
        if session.isConnecting { ProgressView().controlSize(.small) }
        Button("Connect Account") { session.connect() }
          .buttonStyle(.borderedProminent)
          .disabled(session.isConnecting)
      }
    }
    .padding(20)
    .frame(width: 860, height: 680)
  }
}

private struct BalanceBrowserView: NSViewRepresentable {
  let webView: WKWebView
  func makeNSView(context: Context) -> WKWebView { webView }
  func updateNSView(_ nsView: WKWebView, context: Context) {}
}
