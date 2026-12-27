import Foundation
import SwiptermKit

nonisolated extension LinuxRootImageBuilder {
    func prepareContainerTemplate() throws {
        let machineID = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") + "\n"
        try write(Data(machineID.utf8), to: "/etc/machine-id", permissions: 0o444)
        if try contentsOfDirectory(at: "/var/lib/dbus")?.contains("machine-id") == true {
            try createSymbolicLink(at: "/var/lib/dbus/machine-id", withDestination: "/etc/machine-id")
        }

        for directory in ["/etc", "/usr/local/lib", "/usr/lib", "/lib"] {
            if try contentsOfDirectory(at: "\(directory)/systemd/system-generators")?.contains("lxc") == true {
                try createSymbolicLink(at: "/etc/systemd/system/network-device-down.service", withDestination: "/dev/null")
                break
            }
        }
    }
}

nonisolated extension LinuxDistribution {
    func prepareRoot(_ builder: LinuxRootImageBuilder, metadata: ContainerMetadata) throws {
        switch self {
        case .openWrt:
            try prepareOpenWrt(builder, hostname: metadata.name)
        default:
            break
        }
    }

    private func prepareOpenWrt(_ builder: LinuxRootImageBuilder, hostname: String) throws {
        let network = """
        config interface 'loopback'
        \toption device 'lo'
        \toption proto 'static'
        \tlist ipaddr '127.0.0.1/8'

        """
        let dhcp = """
        config dnsmasq
        \toption port '0'

        """
        let system = """
        config system
        \toption hostname '\(hostname.replacingOccurrences(of: "'", with: #"'\''"#))'
        \toption timezone 'GMT0'
        \toption zonename 'UTC'
        \toption ttylogin '0'
        \toption log_size '128'
        \toption urandom_seed '0'

        config timeserver 'ntp'
        \toption enabled '0'
        \toption enable_server '0'

        """
        let hostnameService = """
        #!/bin/sh /etc/rc.common

        START=09

        start() {
        \t[ -f /etc/hostname ] || return 0
        \thostname=$(cat /etc/hostname) || return $?
        \t[ -n "$hostname" ] || return 0
        \t[ "$(uci -q get system.@system[0].hostname)" != "$hostname" ] || return 0
        \tuci set system.@system[0].hostname="$hostname" || return $?
        \tuci commit system
        }

        """
        try builder.write(Data("pi_preinit_no_failsafe=\"y\"\n".utf8), to: "/lib/preinit/00_swipterm")
        try builder.write(Data(network.utf8), to: "/etc/config/network")
        try builder.write(Data(dhcp.utf8), to: "/etc/config/dhcp", permissions: 0o600)
        try builder.write(Data(system.utf8), to: "/etc/config/system")
        try builder.write(Data(hostnameService.utf8), to: "/etc/init.d/swipterm-hostname", permissions: 0o755)
        try builder.createSymbolicLink(at: "/etc/rc.d/S09swipterm-hostname", withDestination: "../init.d/swipterm-hostname")
        for name in try builder.contentsOfDirectory(at: "/etc/rc.d") ?? [] where name.dropFirst(3) == "odhcpd" {
            try builder.remove("/etc/rc.d/\(name)")
        }
    }
}
