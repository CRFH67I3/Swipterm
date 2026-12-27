import Foundation

nonisolated struct OSRelease: Sendable {
    let id: String
    let versionID: String?
    let versionCodename: String?

    init(_ text: String) {
        var fields: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let separator = line.firstIndex(of: "=") else { continue }
            var value = String(line[line.index(after: separator)...])
            if value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote {
                value = String(value.dropFirst().dropLast())
            }
            fields[String(line[..<separator])] = value
        }
        id = fields["ID"]?.lowercased() ?? ""
        versionID = fields["VERSION_ID"].flatMap { $0.isEmpty ? nil : $0 }
        versionCodename = fields["VERSION_CODENAME"].flatMap { $0.isEmpty ? nil : $0 }
    }

    var distribution: LinuxDistribution? {
        switch id {
        case "almalinux": .alma
        case "alpine": .alpine
        case "altlinux": .alt
        case "amzn": .amazon
        case "aosc": .aosc
        case "arch", "archarm": .arch
        case "artix": .artix
        case "azurelinux", "mariner": .azure
        case "centos": .centos
        case "chimera": .chimera
        case "debian": .debian
        case "devuan": .devuan
        case "fedora": .fedora
        case "gentoo": .gentoo
        case "kali": .kali
        case "mageia": .mageia
        case "nixos": .nixos
        case "openmandriva": .openMandriva
        case "opensuse-leap", "opensuse-tumbleweed": .openSUSE
        case "openwrt": .openWrt
        case "ol": .oracle
        case "parrot": .parrot
        case "rhel": .rhel
        case "rocky": .rocky
        case "slackware": .slackware
        case "sles": .sles
        case "ubuntu": .ubuntu
        case "void": .void
        default: nil
        }
    }

    var isTumbleweed: Bool {
        id == "opensuse-tumbleweed"
    }

    var majorVersion: String? {
        versionID?.split(separator: ".").first.map(String.init)
    }
}
