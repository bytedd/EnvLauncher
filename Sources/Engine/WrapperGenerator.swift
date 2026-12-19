import AppKit
import CoreText
import Foundation

enum WrapperGeneratorError: LocalizedError {
    case targetAppMissing(String)
    case shimBinaryMissing
    case invalidVariableNames([String])
    case generationFailed(String)

    var errorDescription: String? {
        switch self {
        case .targetAppMissing(let path):
            return "目标应用不存在：\(path)"
        case .shimBinaryMissing:
            return "未找到内置启动器内核 EnvLauncherShim，请重新运行 build.sh 编译。"
        case .invalidVariableNames(let keys):
            return "存在不合法的环境变量名：\(keys.joined(separator: ", "))"
        case .generationFailed(let detail):
            return "生成独立启动器失败：\(detail)"
        }
    }
}

/// Generates a lightweight, native, ad-hoc signed standalone `.app` wrapper for a single profile.
/// The wrapper lives outside the target `.app` (default: ~/Applications/EnvLaunchers/<Name> (Env).app),
/// copies only the visual icon, and never touches the target `.app`'s contents or code signature.
enum WrapperGenerator {
    static func locateShimBinary() -> URL? {
        if let resourceURL = Bundle.main.resourceURL {
            let bundled = resourceURL.appendingPathComponent("EnvLauncherShim")
            if FileManager.default.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        // Fallback for CLI / development runs next to the executable
        let execDir = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let candidates = [
            execDir.appendingPathComponent("EnvLauncherShim"),
            execDir.appendingPathComponent("../Resources/EnvLauncherShim").standardizedFileURL
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    static func sanitizedWrapperFileName(for profileName: String) -> String {
        let illegal = CharacterSet(charactersIn: "/:\\?%*|\"<>")
            .union(.controlCharacters)
            .union(.newlines)
        var collapsed = ""
        collapsed.reserveCapacity(profileName.count)
        var lastWasSpace = true

        for scalar in profileName.unicodeScalars {
            if illegal.contains(scalar) || CharacterSet.whitespaces.contains(scalar) {
                if !lastWasSpace {
                    collapsed.append(" ")
                    lastWasSpace = true
                }
            } else {
                collapsed.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        if collapsed.hasSuffix(" ") {
            collapsed.removeLast()
        }
        while collapsed.hasPrefix(".") {
            collapsed.removeFirst()
            collapsed = collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Respect macOS APFS/HFS+ 255-byte filename ceiling (leave room for " (Env).app")
        if collapsed.utf8.count > 180 {
            var truncated = ""
            for ch in collapsed {
                let candidate = truncated + String(ch)
                if candidate.utf8.count > 180 { break }
                truncated = candidate
            }
            collapsed = truncated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let base = collapsed.isEmpty ? "App" : collapsed
        return "\(base) (Env).app"
    }

    static func generateWrapper(
        for profile: AppEnvProfile,
        globalVariables: [GlobalEnvVariableItem] = [],
        destinationDirectory: URL,
        centralConfigPath: String = EnvLauncherPaths.configFileURL.path,
        shimBinaryURL: URL? = nil
    ) throws -> URL {
        let invalidKeys = profile.invalidEnabledKeys(globalVariables: globalVariables)
        if !invalidKeys.isEmpty {
            throw WrapperGeneratorError.invalidVariableNames(invalidKeys)
        }

        let targetURL = URL(fileURLWithPath: profile.appPath).standardizedFileURL
        guard FileManager.default.fileExists(atPath: targetURL.path) else {
            throw WrapperGeneratorError.targetAppMissing(targetURL.path)
        }

        guard let shimURL = shimBinaryURL ?? locateShimBinary() else {
            throw WrapperGeneratorError.shimBinaryMissing
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)

        let wrapperName = sanitizedWrapperFileName(for: profile.name)
        let wrapperURL = destinationDirectory.appendingPathComponent(wrapperName, isDirectory: true)
        let tempWrapperURL = destinationDirectory.appendingPathComponent(".\(UUID().uuidString).tmp.app", isDirectory: true)

        defer {
            if fm.fileExists(atPath: tempWrapperURL.path) {
                try? fm.removeItem(at: tempWrapperURL)
            }
        }

        let contentsURL = tempWrapperURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        let resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)

        try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: resourcesURL, withIntermediateDirectories: true)

        // 1. Copy compiled native shim executable
        let executableName = "EnvLauncherShim"
        let destExecutableURL = macOSURL.appendingPathComponent(executableName)
        try fm.copyItem(at: shimURL, to: destExecutableURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destExecutableURL.path)

        // 2. Render target app's icon with a crisp flat "ENV" corner badge (read-only from target app)
        let iconFileName = buildBadgedTargetAppIcon(from: targetURL, into: resourcesURL)

        // 3. Write launcher-config.json (0600 permissions so secrets stay private)
        let payload = WrapperLauncherPayload(
            profileId: profile.id,
            profileName: profile.name,
            targetAppPath: targetURL.path,
            targetBundleIdentifier: profile.bundleIdentifier,
            fallbackVariables: profile.effectiveEnvironmentMap(globalVariables: globalVariables),
            runningBehavior: profile.runningBehavior,
            centralConfigPath: centralConfigPath
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let payloadData = try encoder.encode(payload)
        let configDest = resourcesURL.appendingPathComponent("launcher-config.json")
        fm.createFile(atPath: configDest.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try payloadData.write(to: configDest, options: [])
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configDest.path)

        // 4. Write Info.plist (LSUIElement=true so wrapper flashes no Dock icon before exiting)
        let bundleIdSuffix = profile.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        var plistDict: [String: Any] = [
            "CFBundleName": "\(profile.name) (Env)",
            "CFBundleDisplayName": "\(profile.name) (Env)",
            "CFBundleIdentifier": "com.local.envlauncher.wrapper.\(bundleIdSuffix)",
            "CFBundleVersion": "1",
            "CFBundleShortVersionString": "1.0",
            "CFBundlePackageType": "APPL",
            "CFBundleExecutable": executableName,
            "LSMinimumSystemVersion": "14.0",
            "LSUIElement": true,
            "NSHighResolutionCapable": true
        ]
        if let iconFileName {
            plistDict["CFBundleIconFile"] = iconFileName
        }

        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        // 5. Ad-hoc sign the wrapper bundle itself (never touches the target app!)
        adHocSign(bundleURL: tempWrapperURL)

        // 6. Atomically swap into destination
        if fm.fileExists(atPath: wrapperURL.path) {
            try fm.removeItem(at: wrapperURL)
        }
        try fm.moveItem(at: tempWrapperURL, to: wrapperURL)

        // Touch bundle root to refresh Finder icon cache
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: wrapperURL.path)

        return wrapperURL
    }

    private static func loadBaseIconImage(from targetAppURL: URL) -> NSImage {
        let fm = FileManager.default
        let infoPlistURL = targetAppURL.appendingPathComponent("Contents/Info.plist")
        let targetResources = targetAppURL.appendingPathComponent("Contents/Resources", isDirectory: true)

        if let info = NSDictionary(contentsOf: infoPlistURL) as? [String: Any],
           var rawIconName = info["CFBundleIconFile"] as? String,
           !rawIconName.isEmpty {
            if !rawIconName.lowercased().hasSuffix(".icns") {
                rawIconName += ".icns"
            }
            let sourceIcon = targetResources.appendingPathComponent(rawIconName)
            if fm.fileExists(atPath: sourceIcon.path), let image = NSImage(contentsOf: sourceIcon) {
                return image
            }
        }

        if let items = try? fm.contentsOfDirectory(at: targetResources, includingPropertiesForKeys: nil),
           let firstIcns = items.first(where: { $0.pathExtension.lowercased() == "icns" }),
           let image = NSImage(contentsOf: firstIcns) {
            return image
        }

        // Covers modern Assets.car-only apps (e.g., system apps and Electron/SwiftUI bundles)
        return NSWorkspace.shared.icon(forFile: targetAppURL.path)
    }

    private static func buildBadgedTargetAppIcon(from targetAppURL: URL, into resourcesURL: URL) -> String? {
        let baseIcon = loadBaseIconImage(from: targetAppURL)
        let destIcon = resourcesURL.appendingPathComponent("AppIcon.icns")
        if writeBadgedICNS(from: baseIcon, to: destIcon) {
            return "AppIcon"
        }
        return nil
    }

    /// Renders a multi-resolution ICNS combining the target app icon with a flat, high-contrast
    /// "ENV" corner badge in the bottom-right so users can distinguish launch copies in the Dock.
    private static func writeBadgedICNS(from image: NSImage, to destination: URL) -> Bool {
        let sizes: [(String, Int)] = [
            ("ic12", 64),
            ("ic07", 128),
            ("ic08", 256),
            ("ic09", 512),
            ("ic10", 1024)
        ]
        var chunks = Data()
        for (fourCC, dim) in sizes {
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: dim,
                pixelsHigh: dim,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { continue }
            rep.size = NSSize(width: dim, height: dim)

            NSGraphicsContext.saveGraphicsState()
            if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                NSGraphicsContext.current = ctx
                ctx.imageInterpolation = .high
                ctx.shouldAntialias = true

                let canvasRect = NSRect(x: 0, y: 0, width: dim, height: dim)
                NSColor.clear.setFill()
                canvasRect.fill()

                image.draw(
                    in: canvasRect,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0
                )

                drawEnvCornerBadge(in: ctx.cgContext, canvasSize: CGFloat(dim))
            }
            NSGraphicsContext.restoreGraphicsState()

            guard let pngData = rep.representation(using: .png, properties: [:]) else { continue }
            var chunkLength = UInt32(8 + pngData.count).bigEndian
            chunks.append(contentsOf: fourCC.utf8)
            chunks.append(Data(bytes: &chunkLength, count: 4))
            chunks.append(pngData)
        }
        guard !chunks.isEmpty else { return false }
        var icns = Data("icns".utf8)
        var totalLength = UInt32(8 + chunks.count).bigEndian
        icns.append(Data(bytes: &totalLength, count: 4))
        icns.append(chunks)
        do {
            try icns.write(to: destination)
            return true
        } catch {
            return false
        }
    }

    private static func drawEnvCornerBadge(in cgContext: CGContext, canvasSize s: CGFloat) {
        // Keep the badge and its shadow strictly inside the standard macOS 824x824 squircle
        // (100/1024 inset, 22.5% corner radius) so macOS 26+ IconServices recognizes the icon
        // as a native full-size squircle instead of shrinking it into a legacy gray frame.
        let standardInset = s * (100.0 / 1024.0)
        let innerSize = s - standardInset * 2.0
        let innerRect = CGRect(x: standardInset, y: standardInset, width: innerSize, height: innerSize)
        let innerCornerRadius = innerSize * 0.225
        let squircleClipPath = CGPath(
            roundedRect: innerRect,
            cornerWidth: innerCornerRadius,
            cornerHeight: innerCornerRadius,
            transform: nil
        )

        let badgeW = s * 0.42
        let badgeH = s * 0.205
        let marginRight = s * 0.135
        let marginBottom = s * 0.135
        let badgeRect = CGRect(
            x: s - badgeW - marginRight,
            y: marginBottom,
            width: badgeW,
            height: badgeH
        )
        let cornerRadius = badgeH * 0.42
        let borderWidth = max(1.5, s * 0.022)
        let badgePath = CGPath(
            roundedRect: badgeRect,
            cornerWidth: cornerRadius,
            cornerHeight: cornerRadius,
            transform: nil
        )

        cgContext.saveGState()
        cgContext.addPath(squircleClipPath)
        cgContext.clip()

        // Subtle contact shadow so the white border reads cleanly on light/white app icons
        cgContext.saveGState()
        cgContext.setShadow(
            offset: CGSize(width: 0, height: -s * 0.010),
            blur: s * 0.024,
            color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.22)
        )
        cgContext.addPath(badgePath)
        cgContext.setFillColor(CGColor(red: 0.0, green: 0.478, blue: 1.0, alpha: 1.0)) // Flat Apple Blue #007AFF
        cgContext.fillPath()
        cgContext.restoreGState()

        // Crisp flat white outer border for clean separation against both dark and colorful icons
        cgContext.saveGState()
        cgContext.addPath(badgePath)
        cgContext.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        cgContext.setLineWidth(borderWidth)
        cgContext.strokePath()
        cgContext.restoreGState()

        // Centered bold "ENV" label using exact glyph bounds via CoreText
        let fontSize = badgeH * 0.62
        let font = NSFont.systemFont(ofSize: fontSize, weight: .heavy)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
            .kern: fontSize * 0.04
        ]
        let attrString = NSAttributedString(string: "ENV", attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)

        let textX = badgeRect.midX - glyphBounds.width / 2.0 - glyphBounds.origin.x
        let textY = badgeRect.midY - glyphBounds.height / 2.0 - glyphBounds.origin.y

        cgContext.saveGState()
        cgContext.textMatrix = .identity
        cgContext.textPosition = CGPoint(x: textX, y: textY)
        CTLineDraw(line, cgContext)
        cgContext.restoreGState()

        cgContext.restoreGState()
    }

    private static func adHocSign(bundleURL: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--deep", "--sign", "-", bundleURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
