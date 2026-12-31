import Foundation

enum GoodBarCodexQuotaSource {
    static func live(processDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath,
                                                 isDirectory: true),
                     bundleDirectory: URL = Bundle.main.bundleURL) -> AIToolsSources {
        let codex = CodexToolsClient { request in
            let exclusionDirectory = resolverExclusionDirectory(
                processDirectory: processDirectory,
                bundleDirectory: bundleDirectory
            )
            guard let executable = CodexCLIResolver.resolve(currentDirectory: exclusionDirectory) else {
                throw AIToolReadError.unavailable
            }

            let proxyConfigured = CodexSystemProxyConfiguration.isConfigured()
            let featureSupported = proxyConfigured
                ? await CodexSystemProxyFeatureProbe.shared.supportsSystemProxy(executableURL: executable)
                : false
            let enableSystemProxy = CodexAppServerTransport.shouldEnableSystemProxy(
                systemProxyConfigured: proxyConfigured,
                featureSupported: featureSupported
            )
            return try await Task.detached(priority: .utility) {
                try CodexAppServerTransport.run(
                    executableURL: executable,
                    request: request,
                    enableSystemProxy: enableSystemProxy
                )
            }.value
        }

        let otherSources = AIToolsSources.live()
        return AIToolsSources(
            codexQuota: { try await codex.readRateLimits() },
            openCodeQuota: otherSources.openCodeQuota
        )
    }

    static func resolverExclusionDirectory(processDirectory: URL, bundleDirectory: URL) -> URL {
        let process = processDirectory.standardizedFileURL.resolvingSymlinksInPath()
        guard process.path == "/" else { return process }
        return bundleDirectory.standardizedFileURL.resolvingSymlinksInPath()
    }
}
