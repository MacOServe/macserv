#if SYSTEM_SERVICES
import SwiftUI
import UniformTypeIdentifiers

/// Server Admin's certificate manager: every certificate MacServ looks after, how to get new ones,
/// and what each is used for.
struct CertificatesView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    @State private var sheet: Sheet?
    @State private var error: String?
    @State private var isWorking = false
    @State private var confirmingDelete: ManagedCertificate?

    enum Sheet: String, Identifiable {
        case selfSigned, letsEncrypt, request, importFiles, addSigned, showRequest, dnsCredentials
        var id: String { rawValue }
    }

    private var store: CertificateStore { model.certificates }
    private var selected: ManagedCertificate? { selection.flatMap(store.certificate) }

    var body: some View {
        // One column: the hint, then the certificates, then the chosen one's details.
        Form {
            Section {
                Label(store.certificates.isEmpty
                      ? "Websites need a certificate for HTTPS. Add one below, or with + in the toolbar."
                      : "Select a certificate to see its details and actions. Websites choose theirs in Web › Settings › Sites › HTTPS.",
                      systemImage: "checkmark.seal")
                    .foregroundStyle(.secondary)
            }
            list
            detail
        }
        .formStyle(.grouped)
        .navigationTitle("Certificates")
        .toolbar {
            ToolbarItem {
                Menu {
                    Button("Get a Certificate from Let's Encrypt…") { sheet = .letsEncrypt }
                    Button("Create a Self-Signed Certificate…") { sheet = .selfSigned }
                    Divider()
                    Button("Create a Certificate Request…") { sheet = .request }
                    Button("Import a Certificate…") { sheet = .importFiles }
                } label: {
                    Label("Add Certificate", systemImage: "plus")
                }
                .help("Add a certificate")
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .selfSigned: SelfSignedSheet()
            case .letsEncrypt: LetsEncryptSheet()
            case .request: RequestSheet()
            case .importFiles: ImportSheet()
            case .addSigned: if let selected { AddSignedSheet(certificate: selected) }
            case .showRequest: if let selected { ShowRequestSheet(certificate: selected) }
            case .dnsCredentials: if let selected { DNSCredentialsSheet(certificate: selected) }
            }
        }
        .confirmationDialog("Delete \(confirmingDelete?.displayName ?? "")?", isPresented: Binding(
            get: { confirmingDelete != nil }, set: { if !$0 { confirmingDelete = nil } }
        ), presenting: confirmingDelete) { certificate in
            Button("Delete", role: .destructive) { run { try await store.delete(certificate.id) } }
        } message: { _ in
            Text("Its private key is deleted too, so this can't be undone.")
        }
        .task { await store.refreshInfo() }
    }

    @ViewBuilder private var list: some View {
        if store.certificates.isEmpty {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No certificates").font(.headline)
                    Text("Get a free one from Let's Encrypt for a public website, or create a self-signed one for testing.")
                        .foregroundStyle(.secondary)
                    // One above the other.
                    Button("Get a Certificate from Let's Encrypt…") { sheet = .letsEncrypt }
                    Button("Create a Self-Signed Certificate…") { sheet = .selfSigned }
                }
                .padding(.vertical, 4)
            }
        } else {
            Section("Certificates") {
                ForEach(store.certificates) { certificate in
                    CertificateRow(certificate: certificate, info: store.info[certificate.id],
                                   isWorking: store.inProgress.contains(certificate.id))
                        .contentShape(Rectangle())
                        .onTapGesture { selection = certificate.id }
                        .listRowBackground(selection == certificate.id ? Color.accentColor.opacity(0.15) : Color.clear)
                }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        if let certificate = selected {
            let info = store.info[certificate.id]
            let usedBy = store.usage()[certificate.id] ?? []
            Section(certificate.displayName) {
                LabeledContent("Type", value: certificate.kind.title + (certificate.useStagingServer ? " (staging: for testing, not trusted)" : ""))
                LabeledContent("Domain names", value: (info?.names.isEmpty == false ? info!.names : certificate.domains).joined(separator: "\n"))
                if let info {
                    LabeledContent("Issued by", value: info.isSelfSigned ? "Itself (self-signed)" : info.issuer)
                    if let notAfter = info.notAfter {
                        LabeledContent("Expires") {
                            ExpiryText(notAfter: notAfter, daysLeft: info.daysLeft() ?? 0, renewsItself: certificate.kind == .letsEncrypt)
                        }
                    }
                }
                if certificate.kind == .letsEncrypt {
                    LabeledContent("Checked through", value: DNSProvider.named(certificate.dnsProvider).map { "DNS, with \($0.name)" } ?? "The website (HTTP)")
                }
                LabeledContent("Used by", value: usedBy.isEmpty ? "No websites" : usedBy.joined(separator: ", "))
            }
            Section {
                actions(for: certificate, info: info, usedBy: usedBy)
            } footer: {
                footer(for: certificate)
            }
            .onChange(of: selection) { error = nil }
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder private func actions(for certificate: ManagedCertificate, info: CertificateInfo?, usedBy: [String]) -> some View {
        HStack {
            switch certificate.kind {
            case .request:
                Button("Show Request…") { sheet = .showRequest }
                Button("Add Signed Certificate…") { sheet = .addSigned }
            case .letsEncrypt:
                Button("Renew Now") { run { try await store.renewNow(certificate.id) } }
                    .disabled(store.inProgress.contains(certificate.id))
                if DNSProvider.named(certificate.dnsProvider) != nil {
                    Button("Change DNS Credentials…") { sheet = .dnsCredentials }
                }
            case .selfSigned:
                Button("Trust on This Mac…") { run { try await store.trustOnThisMac(certificate.id) } }
                    .help("Add it to your login keychain as trusted, so this Mac's browsers accept it without a warning")
            case .signed, .imported:
                EmptyView()
            }
            Spacer()
            if isWorking || store.inProgress.contains(certificate.id) { ProgressView().controlSize(.small) }
            Button("Delete…", role: .destructive) { confirmingDelete = certificate }
                .disabled(!usedBy.isEmpty)
                .help(usedBy.isEmpty ? "Delete this certificate and its private key" : "Websites use this certificate")
        }
        .disabled(isWorking)
    }

    private func footer(for certificate: ManagedCertificate) -> some View {
        let text: String = switch certificate.kind {
        case .selfSigned: "Browsers warn visitors about self-signed certificates. They're fine for testing, or for a Mac only you use once you trust it."
        case .request: "Send the request to a certificate authority. When they send back the signed certificate, add it here."
        case .letsEncrypt: "MacServ checks every day and renews it about a month before it expires, then reloads Web."
        case .signed, .imported: "Renew it with whoever issued it before it expires, then import the new one."
        }
        return Text(text).foregroundStyle(.secondary)
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            error = nil
            isWorking = true
            defer { isWorking = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}

private struct CertificateRow: View {
    let certificate: ManagedCertificate
    let info: CertificateInfo?
    let isWorking: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: certificate.kind == .request ? "doc.badge.clock" : "checkmark.seal")
                .foregroundStyle(color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(certificate.displayName).font(.headline)
                Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if isWorking { ProgressView().controlSize(.small) }
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        if certificate.kind == .request { return "Waiting for the signed certificate" }
        guard let days = info?.daysLeft() else { return certificate.kind.title }
        if days < 0 { return "Expired" }
        return "\(certificate.kind.title) · \(days) day\(days == 1 ? "" : "s") left"
    }

    private var color: Color {
        guard let days = info?.daysLeft() else { return .secondary }
        if days < 0 { return .red }
        if days < 14 && certificate.kind != .letsEncrypt { return .orange }
        return .green
    }
}

private struct ExpiryText: View {
    let notAfter: Date
    let daysLeft: Int
    let renewsItself: Bool

    var body: some View {
        let date = notAfter.formatted(date: .abbreviated, time: .omitted)
        if daysLeft < 0 {
            Text("Expired on \(date)").foregroundStyle(.red)
        } else if daysLeft < 14, !renewsItself {
            Text("\(date) (\(daysLeft) days left)").foregroundStyle(.orange)
        } else {
            Text("\(date) (\(daysLeft) days left)")
        }
    }
}

// MARK: - Sheets

/// Shared layout for the add-certificate sheets.
private struct CertificateSheet<Content: View>: View {
    let title: String
    let actionTitle: String
    let canSubmit: Bool
    let action: () async throws -> Void
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Form { content }.formStyle(.grouped)
            if let error {
                Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled)
            }
            HStack {
                Spacer()
                if isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWorking)
                Button(actionTitle) {
                    Task {
                        error = nil
                        isWorking = true
                        defer { isWorking = false }
                        do {
                            try await action()
                            dismiss()
                        } catch {
                            self.error = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit || isWorking)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

/// "a.example.com, b.example.com" or one per line → names.
private func domainList(_ text: String) -> [String] {
    text.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map { $0.lowercased() }
}

private struct SelfSignedSheet: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var domains = ""

    var body: some View {
        CertificateSheet(title: "Create a Self-Signed Certificate", actionTitle: "Create", canSubmit: !domainList(domains).isEmpty) {
            try await model.certificates.createSelfSigned(name: name, domains: domainList(domains))
        } content: {
            Section {
                TextField("Domain names", text: $domains, prompt: Text("www.example.com example.com"))
                TextField("Name (optional)", text: $name, prompt: Text("Shown in MacServ only"))
            } footer: {
                Text("Valid for 825 days. Browsers warn about self-signed certificates until you trust them (select it, then Trust on This Mac).")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct LetsEncryptSheet: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var domains = ""
    @State private var email = ""
    @State private var staging = false
    /// Empty: checked through the website (HTTP).
    @State private var providerID = ""
    @State private var settings: [String: String] = [:]
    @State private var secrets: [String: String] = [:]

    private var provider: DNSProvider? { DNSProvider.named(providerID) }

    var body: some View {
        CertificateSheet(title: "Get a Certificate from Let's Encrypt", actionTitle: "Request",
                         canSubmit: !domainList(domains).isEmpty && !email.isEmpty) {
            let dns = provider.map { CertificateStore.DNSCheck(provider: $0, settings: settings, secrets: secrets) }
            try await model.certificates.requestLetsEncrypt(name: name, domains: domainList(domains), email: email, staging: staging, dns: dns)
        } content: {
            Section {
                TextField("Domain names", text: $domains, prompt: Text(provider == nil ? "www.example.com example.com" : "example.com *.example.com"))
                TextField("Email", text: $email, prompt: Text("you@example.com"))
                TextField("Name (optional)", text: $name, prompt: Text("Shown in MacServ only"))
                Toggle("Use Let's Encrypt's staging server (for testing)", isOn: $staging)
            }
            Section {
                Picker("Check", selection: $providerID) {
                    Text("Through the website (HTTP)").tag("")
                    Divider()
                    ForEach(DNSProvider.all) { Text("Through DNS: \($0.name)").tag($0.id) }
                }
                if let provider { DNSCredentialFields(provider: provider, settings: $settings, secrets: $secrets) }
            } footer: {
                Text(provider == nil ? """
                    Free, trusted by every browser, and renewed automatically. Let's Encrypt checks each name by \
                    visiting it over plain HTTP, so before you request: each name must point to this Mac in public \
                    DNS, port 80 must reach this Mac from the internet (forward it on your router), and Web must be \
                    running. For wildcard names (*.example.com), check through DNS instead. The staging server \
                    checks the same things without counting against Let's Encrypt's limits, but its certificates \
                    aren't trusted. By requesting, you accept Let's Encrypt's subscriber agreement.
                    """ : """
                    Let's Encrypt checks through your DNS provider: lego adds a temporary record for each name, so \
                    wildcard names (*.example.com) work and nothing has to reach this Mac from the internet. The \
                    names' DNS must be at \(provider!.name). \(provider!.help) The credentials are kept where only \
                    the account lego runs as can read them. By requesting, you accept Let's Encrypt's subscriber agreement.
                    """)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: providerID) { settings = [:]; secrets = [:] }
    }
}

/// A DNS provider's settings and secrets.
private struct DNSCredentialFields: View {
    let provider: DNSProvider
    @Binding var settings: [String: String]
    @Binding var secrets: [String: String]

    var body: some View {
        ForEach(provider.fields, id: \.variable) { field in
            if field.secret {
                SecureField(field.label, text: Self.binding($secrets, field.variable))
            } else {
                TextField(field.label, text: Self.binding($settings, field.variable), prompt: Text(field.placeholder))
            }
        }
    }

    private static func binding(_ values: Binding<[String: String]>, _ key: String) -> Binding<String> {
        Binding(get: { values.wrappedValue[key] ?? "" }, set: { values.wrappedValue[key] = $0.trimmingCharacters(in: .whitespacesAndNewlines) })
    }
}

/// New credentials for a certificate checked through DNS.
private struct DNSCredentialsSheet: View {
    let certificate: ManagedCertificate
    @Environment(AppModel.self) private var model
    @State private var settings: [String: String] = [:]
    @State private var secrets: [String: String] = [:]

    var body: some View {
        if let provider = DNSProvider.named(certificate.dnsProvider) {
            CertificateSheet(title: "Change \(provider.name) Credentials", actionTitle: "Save", canSubmit: true) {
                try await model.certificates.updateDNSCheck(certificate.id, settings: settings, secrets: secrets)
            } content: {
                Section {
                    DNSCredentialFields(provider: provider, settings: $settings, secrets: $secrets)
                } footer: {
                    Text("Enter them all again: MacServ can't show the ones saved. \(provider.help)").foregroundStyle(.secondary)
                }
            }
            .onAppear { settings = certificate.dnsSettings ?? [:] }
        }
    }
}

private struct RequestSheet: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var domains = ""
    @State private var organization = ""
    @State private var country = ""

    var body: some View {
        CertificateSheet(title: "Create a Certificate Request", actionTitle: "Create", canSubmit: !domainList(domains).isEmpty) {
            try await model.certificates.createRequest(name: name, domains: domainList(domains),
                                                       organization: organization, country: country.uppercased())
        } content: {
            Section {
                TextField("Domain names", text: $domains, prompt: Text("www.example.com example.com"))
                TextField("Organisation (optional)", text: $organization)
                TextField("Country code (optional)", text: $country, prompt: Text("GB"))
                TextField("Name (optional)", text: $name, prompt: Text("Shown in MacServ only"))
            } footer: {
                Text("MacServ makes a private key, which never leaves this Mac, and a request (CSR) to send to a certificate authority. When they send back the signed certificate, add it to the request.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct ImportSheet: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var certificateURL: URL?
    @State private var keyURL: URL?
    @State private var chainURL: URL?
    @State private var choosing: Field?

    private enum Field { case certificate, key, chain }

    var body: some View {
        CertificateSheet(title: "Import a Certificate", actionTitle: "Import", canSubmit: certificateURL != nil && keyURL != nil) {
            guard let certificateURL, let keyURL else { return }
            var certificate = try Data(contentsOf: certificateURL)
            if let chainURL {
                certificate.append(Data("\n".utf8))
                certificate.append(try Data(contentsOf: chainURL))
            }
            try await model.certificates.importCertificate(name: name, certificatePEM: certificate, keyPEM: try Data(contentsOf: keyURL))
        } content: {
            Section {
                fileRow("Certificate", url: certificateURL, field: .certificate)
                fileRow("Private key", url: keyURL, field: .key)
                fileRow("Intermediate certificates (optional)", url: chainURL, field: .chain)
                TextField("Name (optional)", text: $name, prompt: Text("Shown in MacServ only"))
            } footer: {
                Text("PEM files (text starting with -----BEGIN). The private key must not be password-protected. MacServ checks the key belongs to the certificate.")
                    .foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: Binding(get: { choosing != nil }, set: { if !$0 { choosing = nil } }),
                      allowedContentTypes: [.data, .text, .x509Certificate]) { result in
            guard case .success(let url) = result else { return }
            switch choosing {
            case .certificate: certificateURL = url
            case .key: keyURL = url
            case .chain: chainURL = url
            case nil: break
            }
        }
    }

    private func fileRow(_ title: String, url: URL?, field: Field) -> some View {
        LabeledContent(title) {
            HStack {
                Text(url?.lastPathComponent ?? "None").foregroundStyle(.secondary).lineLimit(1)
                Button("Choose…") { choosing = field }
            }
        }
    }
}

private struct AddSignedSheet: View {
    @Environment(AppModel.self) private var model
    let certificate: ManagedCertificate
    @State private var pem = ""
    @State private var choosingFile = false

    var body: some View {
        CertificateSheet(title: "Add the Signed Certificate for \(certificate.displayName)", actionTitle: "Add",
                         canSubmit: pem.contains("BEGIN CERTIFICATE")) {
            try await model.certificates.installSigned(certificate.id, pem: pem)
        } content: {
            Section {
                TextEditor(text: $pem)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 220)
                Button("Choose File…") { choosingFile = true }
            } footer: {
                Text("Paste the certificate the authority sent (text starting with -----BEGIN CERTIFICATE-----), followed by any intermediate certificates.")
                    .foregroundStyle(.secondary)
            }
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data, .text, .x509Certificate]) { result in
            if case .success(let url) = result, let text = try? String(contentsOf: url, encoding: .utf8) { pem = text }
        }
    }
}

private struct ShowRequestSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let certificate: ManagedCertificate

    var body: some View {
        let text = model.certificates.requestText(certificate.id) ?? "The request file couldn't be read."
        VStack(alignment: .leading, spacing: 12) {
            Text("Certificate Request for \(certificate.displayName)").font(.headline)
            Text("Send this to your certificate authority.").foregroundStyle(.secondary)
            ScrollView {
                Text(text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            HStack {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                ShareLink(item: text)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
#endif
