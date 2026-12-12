import Foundation
import Testing

struct ProxyPresetsTests {
    @Test func everyPresetIsAUsablePortAndNamedOnce() {
        #expect(ProxyPresets.all.allSatisfy { (1024...65535).contains($0.port) })
        #if !SYSTEM_SERVICES
        #expect(ProxyPresets.all.allSatisfy { CaddyfileRenderer.normalizedTarget("\($0.port)") != nil })
        #endif
        #expect(Set(ProxyPresets.all.map(\.name)).count == ProxyPresets.all.count)
    }

    @Test func theMenuLineMarksARunningServer() {
        let vite = ProxyPresets.all.first { $0.name == "Vite" }!
        #expect(ProxyPresets.title(vite, running: true).hasSuffix("running"))
        #expect(!ProxyPresets.title(vite, running: false).contains("running"))
    }

    @Test func aPortNobodyIsOnIsNotListening() {
        #expect(!ProxyPresets.isListening(1))
    }
}
