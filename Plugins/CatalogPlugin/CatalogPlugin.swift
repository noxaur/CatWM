import Foundation
import PackagePlugin

@main
struct CatalogPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }
        let script = context.package.directoryURL.appendingPathComponent("Tools/generate-catalogs.py")
        let output = context.pluginWorkDirectoryURL.appendingPathComponent("GalleryRegistry.swift")
        return [.buildCommand(displayName: "Collect control-owned gallery examples",
                              executable: URL(fileURLWithPath: "/usr/bin/python3"),
                              arguments: [script.path, output.path],
                              inputFiles: [script] + target.sourceFiles(withSuffix: "swift").map(\.url),
                              outputFiles: [output])]
    }
}
