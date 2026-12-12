#if !SYSTEM_SERVICES
import SwiftUI

/// A website's "not found" page and its redirects.
struct SiteExtrasView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var site: WebSite
    @State private var options: SiteOptions
    @State private var problem: String?
    let onSave: (WebSite, SiteOptions) -> Void

    init(site: WebSite, options: SiteOptions, onSave: @escaping (WebSite, SiteOptions) -> Void) {
        _site = State(initialValue: site)
        _options = State(initialValue: options)
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if !site.isProxy {
                    Section {
                        TextField("Page", text: $site.notFoundPage, prompt: Text("404.html"))
                    } header: {
                        Text("Page for Missing Files")
                    } footer: {
                        Text("A file in the website's folder, shown (with the “not found” status) when someone asks for something that isn't there. Leave empty for the plain default.")
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    ForEach($site.redirects) { $redirect in
                        HStack {
                            TextField("From", text: $redirect.urlPath, prompt: Text("/old-page"))
                            Image(systemName: "arrow.right").foregroundStyle(.secondary)
                            TextField("To", text: $redirect.target, prompt: Text("/new-page or https://…"))
                            Toggle("Permanent", isOn: $redirect.permanent).toggleStyle(.checkbox)
                            Button(role: .destructive) { site.redirects.removeAll { $0.id == redirect.id } } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    Button("Add Redirect") {
                        var redirect = WebSite.Redirect()
                        redirect.target = ""
                        site.redirects.append(redirect)
                    }
                } header: {
                    Text("Redirects")
                } footer: {
                    Text("Visitors asking for the first address are sent to the second. “From” can end in * to match everything below it (/blog/*). Permanent tells browsers and search engines to remember it.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Toggle("Compress responses", isOn: $options.compress)
                    Toggle("Allow web pages from other addresses (CORS)", isOn: $options.cors)
                    Picker("Browser caching", selection: $options.cache) {
                        ForEach(SiteOptions.Cache.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Keep an access log", isOn: $options.accessLog)
                } header: {
                    Text("Headers & Speed")
                } footer: {
                    Text("CORS lets pages on other addresses read this website, which a development API usually needs. The access log appears under this service's Logs once saved. A website that asks for a password also asks before answering CORS checks.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let problem { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(minWidth: 620, minHeight: 380)
    }

    private func save() {
        site.notFoundPage = site.notFoundPage.trimmingCharacters(in: .whitespaces)
        if !site.notFoundPage.isEmpty, !CaddyfileRenderer.isPagePath(site.notFoundPage) {
            problem = "The page name can use letters, numbers, dots, dashes and slashes, and stays inside the folder."
            return
        }
        for redirect in site.redirects {
            guard CaddyfileRenderer.isRedirectPath(redirect.urlPath) else {
                problem = "“\(redirect.urlPath)” isn't an address on this website. It starts with / and has no spaces."
                return
            }
            guard CaddyfileRenderer.isRedirectTarget(redirect.target) else {
                problem = "“\(redirect.target)” isn't somewhere to send visitors. Use /a-page or a web address (https://…)."
                return
            }
        }
        problem = nil
        onSave(site, options)
        dismiss()
    }
}
#endif
