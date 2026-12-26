import AppKit
import Observation
import ProjectControlCore
import SwiftUI

/// One sign-in to a tool, from the window that asks for it to its end. The
/// tool itself signs in, through the owner's browser; this only starts it and
/// tells how it goes.
@MainActor @Observable
final class SignIn: Identifiable {
    enum Step: Equatable {
        /// The window came up by itself. The browser opens with a click.
        case asking
        case opening
        case waiting(SignInPage)
        /// The tool has the sign-in, and is asked once more who it is.
        case checking
        case done
        case failed(String)
    }

    let provider: AgentProvider
    private(set) var step = Step.asking
    /// What the page showed, for the tool.
    var code = ""
    private(set) var isCodeSent = false
    /// Why the code was not passed on.
    private(set) var codeProblem: String?
    /// What happens once the owner has signed in.
    var after: [() -> Void] = []
    /// The owner asked for it, so it comes up even if nothing is missing.
    @ObservationIgnored var isWanted = false
    @ObservationIgnored private unowned let center: CommandCenter
    @ObservationIgnored private var tool: (any ToolSignIn)?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var isOver = false

    init(_ provider: AgentProvider, center: CommandCenter) { self.provider = provider; self.center = center }

    /// Opens the page, now or once more after it did not work.
    func start() {
        guard work == nil, !isOver else { return }
        step = .opening; code = ""; isCodeSent = false; codeProblem = nil
        work = Task {
            do { try await run() } catch {
                if !isOver { step = .failed(error is CancellationError ? "The sign-in ended before it was done." : error.localizedDescription) }
            }
            tool = nil; work = nil
        }
    }

    private func run() async throws {
        let tool = try await center.toolSignIn(provider)
        guard !isOver else { throw CancellationError() }
        self.tool = tool
        let page = try await tool.begin()
        guard !isOver else { await tool.cancel(); throw CancellationError() }
        step = .waiting(page)
        if !page.isOpen { openPage() }
        try await tool.finish()
        step = .checking
        try await center.finishSignIn(provider)
        step = .done
        goOn()
        center.comeBack()
        try? await Task.sleep(for: center.farewell)
        center.close(self)
    }

    private func goOn() {
        let work = after
        after = []
        for step in work { step() }
    }

    /// Closes the window when it is done, sooner than by itself.
    func dismiss() { center.close(self) }

    /// The owner signed in somewhere else.
    func isNoLongerNeeded() {
        isOver = true
        center.close(self)
        goOn()
    }

    /// The owner is done on the page.
    var isAnswered: Bool { step == .checking || step == .done }
    var address: URL? { if case let .waiting(page) = step { page.address } else { nil } }
    var takesCode: Bool { if case let .waiting(page) = step { page.takesCode } else { false } }

    func openPage() { if let address { center.openPage(address) } }

    func useCode() {
        guard let tool, takesCode, !isCodeSent, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        isCodeSent = true; codeProblem = nil
        Task { do { try await tool.enter(code) } catch { codeProblem = error.localizedDescription; isCodeSent = false } }
    }

    /// Closes the window. A sign-in that is on its way ends, and an earlier one
    /// stays as it was.
    func cancel() {
        isOver = true
        center.close(self)
        Task { await tool?.cancel() }
    }

    func end() async { isOver = true; await tool?.cancel() }

    /// Goes to the front once the page is done, if the owner is still at it.
    static func comeBack() {
        guard let app = NSApp, !app.isActive else { return }
        let browser = URL(string: "https://claude.ai").flatMap(NSWorkspace.shared.urlForApplication(toOpen:))
        guard let browser, NSWorkspace.shared.frontmostApplication?.bundleURL?.standardizedFileURL == browser.standardizedFileURL else {
            app.requestUserAttention(.informationalRequest); return
        }
        // The same as a click in the Dock: macOS may refuse `activate` to an
        // app that is behind another one.
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Words

    /// The account a tool wants, as its owner knows it.
    static func account(_ provider: AgentProvider) -> String { provider == .codex ? "ChatGPT" : "Claude" }

    /// What the owner types to sign in or to change the account, as in the
    /// tools' own consoles.
    static let command = SessionCommand(name: "login", detail: "Sign in, or change the account")
    static func isCommand(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines) == command.id }
}

/// The window in which the owner signs in to a tool.
struct SignInSheet: View {
    @Bindable var signIn: SignIn
    /// Whether something the owner wrote waits for it.
    let isAwaited: Bool
    @FocusState private var isCodeFocused: Bool

    private var tool: String { signIn.provider.displayName }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: ToolTag.symbol(signIn.provider)).font(.system(size: 19, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).background(Color.primary.opacity(0.07), in: Circle()).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sign in to \(tool)").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text("With your \(SignIn.account(signIn.provider)) account, in your browser. It is the same page that \(tool) opens from a terminal.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            state.frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            HStack(spacing: 10) { Spacer(); buttons }
        }
        .padding(22).frame(width: 480).fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled()
        .onChange(of: signIn.step) { announce() }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.sign-in")
    }

    @ViewBuilder private var state: some View {
        switch signIn.step {
        case .asking: explanation
        case .opening: line("Opening your browser…") { ring }
        case let .waiting(page): waiting(page)
        case .checking: line("Signed in. One last look…") { ring }
        case .done: line("You are signed in to \(tool).") { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Palette.done) }
        case let .failed(reason):
            Notice(ReadableText.shown(reason)).accessibilityIdentifier("project-control.sign-in.failure")
        }
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isAwaited { Text("What you wrote goes out as soon as you are signed in.").fontWeight(.medium) }
            Text("Your password stays between you and that page. Afterwards \(tool) is signed in everywhere on this Mac, in your terminal too.").foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func waiting(_ page: SignInPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            line("Finish in your browser. This window closes by itself.") { ring }
            if page.address != nil {
                HStack(spacing: 14) {
                    Text("Nothing opened?").foregroundStyle(.secondary)
                    Button("Open the page again") { signIn.openPage() }.accessibilityIdentifier("project-control.sign-in.open-again")
                    if let address = page.address { Button("Copy its address") { CopyButton.copy(address.absoluteString) } }
                }.buttonStyle(.link).font(.callout)
            }
            if page.takesCode {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("If the page shows a code, paste it here", text: $signIn.code).textFieldStyle(.roundedBorder)
                            .focused($isCodeFocused).onSubmit { signIn.useCode() }.disabled(signIn.isCodeSent)
                            .accessibilityLabel("Code from the page").accessibilityIdentifier("project-control.sign-in.code")
                        if signIn.isCodeSent { ProgressView().controlSize(.small).accessibilityLabel("Checking the code") }
                        else { Button("Use it") { signIn.useCode() }.disabled(signIn.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                    }
                    if let problem = signIn.codeProblem { Text(problem).font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private var ring: some View { LiveRing(width: 2.5).frame(width: 16, height: 16) }

    private func line(_ text: String, @ViewBuilder _ sign: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 10) {
            sign().accessibilityHidden(true)
            Text(text).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        switch signIn.step {
        case .asking:
            Button("Not now") { signIn.cancel() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("project-control.sign-in.not-now")
            go("Sign in")
        case .failed:
            Button("Close") { signIn.cancel() }.keyboardShortcut(.cancelAction)
            go("Try again")
        case .opening, .waiting: Button("Cancel") { signIn.cancel() }.keyboardShortcut(.cancelAction)
        // Too late to take it back, and over in a moment.
        case .checking: Button("Cancel") {}.disabled(true)
        case .done: Button("Done") { signIn.dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private func go(_ title: String) -> some View {
        Button(title) { signIn.start() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            .accessibilityIdentifier("project-control.sign-in.start")
    }

    /// The window changes while the owner looks at the browser.
    private func announce() {
        switch signIn.step {
        case .done: AccessibilityNotification.Announcement("You are signed in to \(tool).").post()
        case let .failed(reason): AccessibilityNotification.Announcement(ReadableText.shown(reason)).post()
        default: break
        }
    }
}

/// Shows the window over whatever page is open.
struct SignInWindow: ViewModifier {
    let center: CommandCenter
    func body(content: Content) -> some View {
        let signIn = center.signIn
        // It closes with its buttons, or when it is done.
        content.sheet(item: Binding { signIn } set: { _ in }) { SignInSheet(signIn: $0, isAwaited: center.isAwaited($0)) }
    }
}

/// A session that cannot go on before the owner has signed in to its tool.
struct SignInCard: View {
    let session: LiveSession
    let center: CommandCenter
    var body: some View {
        let isWaiting = !session.waiting.isEmpty
        AskFrame(title: "Sign in to \(session.provider.displayName) to go on", detail: Self.detail(session), symbol: "person.badge.key.fill") {} actions: {
            Button(isWaiting ? "Take it back" : "Not now") { session.postponeSignIn() }
                .help(isWaiting ? "Puts what you wrote back into the place to write" : "Leaves the session as it is")
            Gap()
            Button("Sign in…") { center.openSignIn(session.provider) }.buttonStyle(.borderedProminent).accessibilityIdentifier("project-control.sign-in-card.start")
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("project-control.sign-in-card")
    }

    /// What became of the prompt, and what to do after signing in.
    static func detail(_ session: LiveSession) -> String {
        let tool = session.provider.displayName
        return if !session.waiting.isEmpty { "What you wrote goes out as soon as you are signed in." }
            else if session.hasPromptBack { "\(tool) did not take your sign-in. Sign in again, then send what you wrote: it is back where you typed it." }
            else { "\(tool) did not take your sign-in, so it stopped. Sign in again, then tell it to go on." }
    }
}

/// Says that nobody is signed in to a tool, with the way to change that.
struct SignInNotice: View {
    @ObservedObject var workspace: WorkspaceModel
    let center: CommandCenter
    let provider: AgentProvider
    /// Set where it counts as well that the cloud does not take the sign-in.
    var cloud: CloudCenter?
    /// Set where the owner may do without this tool.
    var dismiss: (() -> Void)?
    var body: some View {
        let refused = cloud?.refusedSignIns.contains(provider) == true ? "The cloud of \(provider.maker) does not take your sign-in to \(provider.displayName). Sign in once more." : nil
        if center.isOn, let problem = workspace.signInProblem(provider) ?? refused {
            Notice(text: problem) {
                if let dismiss { Button("Not now", action: dismiss) }
                Button("Sign in…") { center.openSignIn(provider) }
            }.accessibilityIdentifier("project-control.sign-in-notice")
        }
    }
}
