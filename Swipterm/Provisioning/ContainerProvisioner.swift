import CryptoKit
import Foundation
import SwiptermKit

nonisolated enum ContainerProvisioner {
    struct Request: Sendable {
        let id: String
        let hostname: String
        let user: String
        let password: String?
        let software: ContainerSoftware
        let kernel: ContainerKernel
    }

    struct SetupOverride {
        let environment: [String: String]
        let prelude: String
    }

    nonisolated(unsafe) static var setupOverride: SetupOverride?

    static let path = "/run/wrappers/bin:/run/current-system/sw/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/run/host-bin"

    static func interpreter(for release: OSRelease?, read: (String) throws -> Data?) throws -> String {
        guard release?.distribution == .nixos, let initScript = try read("/sbin/init") else {
            return "/bin/sh"
        }
        let shebang = String(decoding: initScript.prefix { $0 != UInt8(ascii: "\n") }, as: UTF8.self)
        return shebang.dropFirst(2).split(separator: " ").first.map(String.init) ?? "/bin/sh"
    }

    static func configuration(terminal: LinuxTerminal, request: Request, release: OSRelease?, interpreter: String) -> LinuxProcess.Configuration {
        let distribution = release?.distribution
        let software = request.software
        var environment = [
            "PATH": path,
            "HOME": "/root",
            "TERM": "xterm-256color",
            "COLORTERM": "truecolor",
            "LANG": "C.UTF-8",
            "DEBIAN_FRONTEND": "noninteractive",
            "SWIPTERM_DISTRIBUTION": distribution?.rawValue ?? "",
            "SWIPTERM_VERSION_ID": release?.versionID ?? "",
            "SWIPTERM_USER": request.user,
            "SWIPTERM_KERNEL_STAGING": KernelBootstrap.stagingDirectory,
            HostFetchCommand.creationVariable: request.id,
            "SWIPTERM_TOOLS": DeveloperTool.allCases.filter(software.developerTools.contains).map(\.rawValue).joined(separator: " "),
            "SWIPTERM_AGENTS": CodingAgent.allCases.filter(software.agents.contains).map(\.rawValue).joined(separator: " "),
        ]
        for (id, title) in stepTitles {
            environment["SWIPTERM_STEP_\(id)"] = title
        }
        for (id, text) in messages {
            environment["SWIPTERM_TEXT_\(id)"] = text
        }
        if request.kernel != .swipterm, let source = distribution?.kernelSource, source != .none {
            environment["SWIPTERM_KERNEL"] = source.rawValue
        }
        if let password = request.password, !password.isEmpty {
            environment["SWIPTERM_PASSWORD_HASH"] = passwordHash(password)
        }
        if let shell = software.shell {
            environment["SWIPTERM_SHELL"] = shell.rawValue
        }
        if let ssh = software.ssh {
            environment["SWIPTERM_SSH_PORT"] = String(ssh.port)
            environment["SWIPTERM_SSH_PASSWORD_AUTHENTICATION"] = ssh.authentication.allowsPassword ? "yes" : "no"
            environment["SWIPTERM_SSH_PUBKEY_AUTHENTICATION"] = ssh.authentication.allowsPublicKey ? "yes" : "no"
            if !ssh.authorizedKeys.isEmpty {
                environment["SWIPTERM_SSH_AUTHORIZED_KEYS"] = ssh.authorizedKeys
            }
        }
        if distribution == .nixos {
            environment["SWIPTERM_NIXOS_CONFIGURATION"] = nixOSConfiguration(stateVersion: release?.versionID ?? "")
            environment["SWIPTERM_NIXOS_MODULE"] = nixOSModule(request)
        }
        if let setupOverride {
            environment.merge(setupOverride.environment) { $1 }
        }

        return LinuxProcess.Configuration(
            executablePath: interpreter,
            arguments: ["-c", (setupOverride?.prelude ?? "") + setupScript, "swipterm-setup"],
            environment: environment,
            workingDirectory: "/",
            standardInput: .null,
            standardOutput: .terminal(terminal),
            standardError: .terminal(terminal)
        )
    }

    private static var stepTitles: KeyValuePairs<String, String> {
        [
            "kernel": String(localized: "Registering Kernel"),
            "locale": String(localized: "Generating Locales"),
            "keyring": String(localized: "Initializing Keyring"),
            "packages": String(localized: "Installing Packages"),
            "nixos": String(localized: "Building System"),
            "go": String(localized: "Installing \("Go")"),
            "node": String(localized: "Installing \("Node.js")"),
            "pnpm": String(localized: "Installing \("pnpm")"),
            "bun": String(localized: "Installing \("Bun")"),
            "account": String(localized: "Configuring Account"),
            "shell": String(localized: "Configuring Shell"),
            "ssh": String(localized: "Configuring \("SSH")"),
            "docker": String(localized: "Configuring \("Docker")"),
            "rust": String(localized: "Installing \("Rust")"),
            "claude_code": String(localized: "Installing \("Claude Code")"),
            "codex": String(localized: "Installing \("Codex")"),
            "antigravity": String(localized: "Installing \("Antigravity")"),
            "cleanup": String(localized: "Cleaning Up"),
        ]
    }

    private static var messages: KeyValuePairs<String, String> {
        [
            "error": String(localized: "error:"),
            "warning": String(localized: "warning:"),
            "not_installed": String(localized: "\("%s") is not installed."),
            "system_account": String(localized: "\("%s") is a system account. Choose another username."),
            "invalid_username": String(localized: "Invalid username: \("%s")"),
            "unrecognized_distribution": String(localized: "The distribution is not recognized; skipping the selected software."),
        ]
    }

    private static let cryptAlphabet = Array("./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)

    private static func passwordHash(_ password: String) -> String {
        sha512Crypt(password, salt: (0 ..< 16).map { _ in cryptAlphabet.randomElement()! })
    }

    private static func sha512Crypt(_ password: String, salt: [UInt8]) -> String {
        let key = Array(password.utf8)
        func digest(_ update: (inout SHA512) -> Void) -> [UInt8] {
            var hasher = SHA512()
            update(&hasher)
            return Array(hasher.finalize())
        }
        func cycle(_ bytes: [UInt8], to count: Int) -> [UInt8] {
            (0 ..< count).map { bytes[$0 % bytes.count] }
        }
        let alternate = digest {
            $0.update(data: key)
            $0.update(data: salt)
            $0.update(data: key)
        }
        var result = digest {
            $0.update(data: key)
            $0.update(data: salt)
            $0.update(data: cycle(alternate, to: key.count))
            var length = key.count
            while length > 0 {
                $0.update(data: length & 1 == 1 ? alternate : key)
                length >>= 1
            }
        }
        let keySequence = cycle(digest { hasher in
            for _ in key {
                hasher.update(data: key)
            }
        }, to: key.count)
        let saltSequence = cycle(digest { hasher in
            for _ in 0 ..< 16 + Int(result[0]) {
                hasher.update(data: salt)
            }
        }, to: salt.count)
        for round in 0 ..< 5000 {
            let previous = result
            result = digest {
                $0.update(data: round & 1 == 1 ? keySequence : previous)
                if round % 3 != 0 {
                    $0.update(data: saltSequence)
                }
                if round % 7 != 0 {
                    $0.update(data: keySequence)
                }
                $0.update(data: round & 1 == 1 ? previous : keySequence)
            }
        }

        var encoded = Array("$6$".utf8) + salt + Array("$".utf8)
        func append(_ bytes: UInt8..., count: Int) {
            var word = bytes.reduce(0) { $0 << 8 | UInt32($1) }
            for _ in 0 ..< count {
                encoded.append(cryptAlphabet[Int(word & 0x3F)])
                word >>= 6
            }
        }
        for index in 0 ..< 21 {
            let group = [result[index], result[index + 21], result[index + 42]]
            let rotation = index % 3
            append(group[rotation], group[(rotation + 1) % 3], group[(rotation + 2) % 3], count: 4)
        }
        append(result[63], count: 2)
        return String(decoding: encoded, as: UTF8.self)
    }

    private static func nixOSConfiguration(stateVersion: String) -> String {
        """
        { modulesPath, ... }:

        {
          imports = [
            "${modulesPath}/virtualisation/lxc-container.nix"
            ./swipterm.nix
          ];

          system.stateVersion = \(nixString(stateVersion));
        }

        """
    }

    private static func nixOSModule(_ request: Request) -> String {
        func list(_ values: [String]) -> String {
            "[ \(values.map(nixString).joined(separator: " ")) ]"
        }
        let software = request.software
        var lines = [
            "{ lib, pkgs, ... }:",
            "",
            "{",
            "  networking.hostName = \"\";",
            "  networking.useDHCP = false;",
            "  networking.dhcpcd.enable = false;",
            "  networking.resolvconf.enable = false;",
            "  networking.firewall.enable = false;",
            "",
            "  environment.etc.\"sysctl.d/55-nixos-aslr-entropy.conf\".enable = false;",
            "  environment.extraInit = ''",
            "    for swipterm_profile in /etc/profile.d/*.sh; do",
            "      if [ -r \"$swipterm_profile\" ]; then . \"$swipterm_profile\"; fi",
            "    done",
            "    unset swipterm_profile",
            "  '';",
            "",
            "  nix.settings.experimental-features = \(list(["nix-command", "flakes"]));",
            "  nix.settings.trusted-users = \(list(["root", "@wheel"]));",
            "  nixpkgs.flake.source = builtins.path { name = \"source\"; path = pkgs.path; };",
            "  nixpkgs.flake.setNixPath = false;",
            "  system.installer.channel.enable = false;",
        ]
        if request.kernel != .swipterm {
            lines += ["", "  boot.kernel.enable = lib.mkForce true;"]
        }

        var userAttributes: [String] = []
        switch software.shell {
        case .zsh:
            lines += ["", "  programs.zsh.enable = true;"]
            userAttributes.append("shell = pkgs.zsh;")
        case .fish:
            lines += ["", "  programs.fish.enable = true;"]
            userAttributes.append("shell = pkgs.fish;")
        case .nushell:
            lines += ["", "  environment.shells = [ pkgs.nushell ];"]
            userAttributes.append("shell = pkgs.nushell;")
        case .ash, .bash, nil:
            break
        }

        if let ssh = software.ssh {
            lines += [
                "",
                "  services.openssh = {",
                "    enable = true;",
                "    ports = [ \(ssh.port) ];",
                "    settings = {",
                "      PasswordAuthentication = \(ssh.authentication.allowsPassword);",
                "      KbdInteractiveAuthentication = \(ssh.authentication.allowsPassword);",
                "      PubkeyAuthentication = \(ssh.authentication.allowsPublicKey);",
            ]
            if request.user == "root" {
                lines.append("      PermitRootLogin = \(nixString(ssh.authentication.allowsPassword ? "yes" : "prohibit-password"));")
            }
            lines += ["    };", "  };"]
            let keys = ssh.authorizedKeys
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            if ssh.authentication.allowsPublicKey, !keys.isEmpty {
                userAttributes.append("openssh.authorizedKeys.keys = \(list(keys));")
            }
        } else {
            lines += ["", "  services.openssh.enable = false;"]
        }

        let tools = software.developerTools
        var packages = request.kernel == .swipterm ? [] : ["kmod"]
        if software.shell == .nushell {
            packages.append("nushell")
        }
        packages += DeveloperTool.allCases.filter(tools.contains).flatMap { tool -> [String] in
            switch tool {
            case .buildEssentials: ["gcc", "gnumake"]
            case .docker, .npm: []
            case .git: ["git"]
            case .gnupg: ["gnupg"]
            case .node: [tools.contains(.npm) ? "nodejs_24" : "nodejs-slim_24"]
            case .pnpm: ["pnpm"]
            case .bun: ["bun"]
            case .go: ["go"]
            case .python: ["(python3.withPackages (ps: [ ps.pip ]))"]
            case .rust: ["rustc", "cargo"]
            }
        }
        if !packages.isEmpty {
            lines += ["", "  environment.systemPackages = with pkgs; [ \(packages.joined(separator: " ")) ];"]
        }
        if tools.contains(.docker) {
            lines += ["", "  virtualisation.docker.enable = true;"]
        }
        if !software.agents.isEmpty {
            lines += ["", "  programs.nix-ld.enable = true;"]
        }

        if request.user != "root" {
            lines += [
                "",
                "  users.users.\(nixString(request.user)) = {",
                "    isNormalUser = true;",
                "    extraGroups = \(list(tools.contains(.docker) ? ["wheel", "docker"] : ["wheel"]));",
                "    linger = true;",
            ]
            lines += userAttributes.map { "    \($0)" }
            lines += [
                "  };",
                "",
                "  security.sudo.extraRules = [",
                "    {",
                "      users = \(list([request.user]));",
                "      commands = [ { command = \"ALL\"; options = \(list(["NOPASSWD"])); } ];",
                "    }",
                "  ];",
            ]
        } else if !userAttributes.isEmpty {
            lines += ["", "  users.users.root = {"]
            lines += userAttributes.map { "    \($0)" }
            lines.append("  };")
        }
        lines += ["}", ""]
        return lines.joined(separator: "\n")
    }

    private static func nixString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "${", with: "\\${")
        return "\"\(escaped)\""
    }

    private static let setupScript = #"""
    set -eu
    umask 022

    nixos_unit() {
        executable=$(sed -n 's/^ExecStart=\([^ ]*\).*/\1/p' "/etc/systemd/system/$1.service")
        "$executable"
    }

    nixos_activate() {
        "$1/sw/bin/unshare" --mount --propagation private "$1/sw/bin/sh" -c \
            '"$0/sw/bin/mount" -t devpts devpts /dev/pts && "$0/activate" && "$0/sw/bin/systemd-tmpfiles" --create -E' "$1"
        mkdir -p /run/wrappers
        nixos_unit suid-sgid-wrappers
    }

    if [ "$SWIPTERM_DISTRIBUTION" = nixos ]; then
        while IFS= read -r line; do
            case $line in
            systemConfig=*)
                nixos_activate "${line#systemConfig=}"
                break
                ;;
            esac
        done < /sbin/init
    fi

    user=$SWIPTERM_USER
    progress=/var/lib/swipterm/setup-progress
    [ -d /tmp ] || mkdir -m 1777 /tmp
    if [ "$SWIPTERM_DISTRIBUTION" = openWrt ]; then
        mkdir -p /var/run /var/lock
        chmod 1777 /var/lock
    fi
    rm -rf /tmp/swipterm.* /tmp/swipterm-rustup.*
    work=$(mktemp -d /tmp/swipterm.XXXXXX)
    policy_rc_d=
    if grep -qsx '# swipterm' /usr/sbin/policy-rc.d; then
        policy_rc_d=/usr/sbin/policy-rc.d
    fi
    cleanup() {
        if [ -n "$policy_rc_d" ]; then
            rm -f "$policy_rc_d"
        fi
        rm -rf "$work"
    }
    trap cleanup EXIT

    step() {
        eval "title=\$SWIPTERM_STEP_$1"
        printf '\n\033[1m==> %s\033[0m\n' "$title"
    }

    stage() {
        if [ -e "$progress" ]; then
            grep -qx "$1" "$progress" && return 0
            status=$?
            [ "$status" -eq 1 ] || exit "$status"
        fi
        "$1"
        sync
        mkdir -p "${progress%/*}"
        printf '%s\n' "$1" >> "$progress"
    }

    fail() {
        eval "format=\$SWIPTERM_TEXT_$1"
        shift
        printf "\033[1;31m%s\033[0m $format\n" "$SWIPTERM_TEXT_error" "$@" >&2
        exit 1
    }

    diagnostic() {
        printf '\033[1;31m%s\033[0m %s\n' "$SWIPTERM_TEXT_error" "$1" >&2
        exit 1
    }

    warn() {
        eval "format=\$SWIPTERM_TEXT_$1"
        shift
        printf "\033[1;33m%s\033[0m $format\n" "$SWIPTERM_TEXT_warning" "$@" >&2
    }

    have() {
        command -v "$1" >/dev/null 2>&1
    }

    exists() {
        for candidate in "$@"; do
            [ -e "$candidate" ] && return 0
        done
        return 1
    }

    set_option() {
        mkdir -p "${1%/*}"
        if [ -f "$1" ] && grep -q "^$2=" "$1"; then
            sed -i "s|^$2=.*|$2=$3|" "$1"
        else
            printf '%s=%s\n' "$2" "$3" >> "$1"
        fi
    }

    mask() {
        for path in "$@"; do
            mkdir -p "${path%/*}"
            ln -sf /dev/null "$path"
        done
    }

    in_group() {
        id -nG "$1" | tr ' ' '\n' | grep -qx "$2"
    }

    ensure_group() {
        grep -q "^$1:" /etc/group && return 0
        if have groupadd; then
            groupadd --system "$1"
        else
            addgroup -S "$1"
        fi
    }

    join_group() {
        in_group "$user" "$1" && return 0
        if have usermod; then
            usermod -a -G "$1" "$user"
        else
            addgroup "$user" "$1"
        fi
    }

    want_tool() {
        case "$tools" in
        *" $1 "*) return 0 ;;
        esac
        return 1
    }

    want_agent() {
        case "$agents" in
        *" $1 "*) return 0 ;;
        esac
        return 1
    }

    version_at_least() {
        version=${SWIPTERM_VERSION_ID%%_*}
        version_major=${version%%.*}
        version_minor=${version#"$version_major"}
        version_minor=${version_minor#.}
        version_minor=${version_minor%%.*}
        [ "${version_major:-0}" -gt "$1" ] ||
            { [ "${version_major:-0}" -eq "$1" ] && [ "${version_minor:-0}" -ge "${2:-0}" ]; }
    }

    openmandriva_rock() {
        (. /etc/os-release && [ "${VERSION##* }" = Rock ])
    }

    has_recent_packages() {
        case "$SWIPTERM_DISTRIBUTION" in
        alma | oracle | rhel | rocky) version_at_least 9 ;;
        debian) [ -z "$SWIPTERM_VERSION_ID" ] || version_at_least 14 ;;
        mageia) version_at_least 11 ;;
        openMandriva) ! openmandriva_rock ;;
        ubuntu) version_at_least 26 ;;
        alt | devuan | parrot) return 1 ;;
        *) return 0 ;;
        esac
    }

    go_from_packages() {
        case "$SWIPTERM_DISTRIBUTION" in
        alpine) version_at_least 3 24 ;;
        alt) return 0 ;;
        openWrt) [ -n "$golang_package" ] ;;
        slackware) return 1 ;;
        *) has_recent_packages ;;
        esac
    }

    commit_s6() {
        s6 set commit
        if [ -d /run/s6-rc ]; then
            s6 live install
        else
            s6 live install --init
        fi
    }

    enable_service() {
        case "$init" in
        systemd) systemctl enable "$1.service" ;;
        openrc) rc-update add "$1" default ;;
        runit)
            mkdir -p /etc/runit/runsvdir/default
            if [ -d /etc/runit/sv ]; then
                ln -sfn "/etc/runit/sv/$1" "/etc/runit/runsvdir/default/$1"
            else
                ln -sfn "/etc/sv/$1" "/etc/runit/runsvdir/default/$1"
            fi
            ;;
        dinit) ln -sfn "/usr/lib/dinit.d/$1" "/etc/dinit.d/boot.d/$1" ;;
        s6)
            s6 set enable --pull-dependencies "$1-srv"
            commit_s6
            ;;
        procd) "/etc/init.d/$1" enable ;;
        slackware) chmod +x "/etc/rc.d/rc.$1" ;;
        sysvinit) update-rc.d "$1" defaults ;;
        esac
    }

    disable_service() {
        case "$init" in
        systemd) systemctl disable "$1.service" ;;
        openrc) rm -f "/etc/runlevels/default/$1" ;;
        runit) rm -f "/etc/runit/runsvdir/default/$1" ;;
        dinit) rm -f "/etc/dinit.d/boot.d/$1" ;;
        s6)
            s6 set disable "$1-srv"
            commit_s6
            ;;
        procd) "/etc/init.d/$1" disable ;;
        slackware) chmod -x "/etc/rc.d/rc.$1" ;;
        esac
    }

    pacman_hook() {
        mkdir -p /etc/pacman.d/hooks
        cat > "/etc/pacman.d/hooks/$1.hook" <<EOF
    [Trigger]
    Operation = Install
    Operation = Upgrade
    Type = Path
    Target = $2

    [Action]
    Description = Patching /$2 for Swipterm...
    When = PostTransaction
    Exec = $3
    EOF
    }

    slackpkg_batch() {
        slackpkg_status=0
        slackpkg -batch=on -default_answer=y "$@" || slackpkg_status=$?
        case "$slackpkg_status" in
        0 | 20 | 50) ;;
        *) exit "$slackpkg_status" ;;
        esac
    }

    download() {
        url=$1
        output=$2
        shift 2
        swipterm-fetch --progress "$@" "$url" > "$output.part"
        mv -f "$output.part" "$output"
    }

    json_value() {
        value=$(grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')
        [ -n "$value" ] || diagnostic "$2: expected a nonempty JSON string for '$1'"
        printf '%s' "$value"
    }

    require_sha256() {
        [ -n "$1" ] || diagnostic "$2: missing SHA-256 checksum"
        case "$1" in
        *[!0-9A-Fa-f]*) diagnostic "$2: non-hexadecimal SHA-256 checksum" ;;
        esac
        [ "${#1}" -eq 64 ] || diagnostic "$2: expected 64 SHA-256 digits, found ${#1}"
    }

    npm_tarball() {
        swipterm-fetch "$npm_registry/$1/$2" > "$work/package.json"
        tarball=$(json_value tarball "npm registry metadata for $1" < "$work/package.json")
        integrity=$(json_value integrity "npm registry metadata for $1" < "$work/package.json")
        case "$tarball" in
        /*) tarball=$npm_registry$tarball ;;
        esac
        download "$tarball" "$3" --decompress --integrity "$integrity"
    }

    as_user() {
        su -l -s /bin/sh "$user" -c "[ -r /etc/profile.d/swipterm.sh ] && . /etc/profile.d/swipterm.sh; $1"
    }

    generate_locale() {
        step locale
        if ! grep -q '^en_US\.UTF-8 UTF-8' /etc/locale.gen; then
            if grep -q '^#[[:space:]]*en_US\.UTF-8 UTF-8' /etc/locale.gen; then
                sed -i 's/^#[[:space:]]*\(en_US\.UTF-8 UTF-8\)/\1/' /etc/locale.gen
            else
                printf 'en_US.UTF-8 UTF-8\n' >> /etc/locale.gen
            fi
        fi
        locale-gen
    }

    init_keyring() {
        step keyring
        pacman-key --init
        if [ -f /usr/share/pacman/keyrings/archlinuxarm.gpg ]; then
            pacman-key --populate archlinuxarm
        else
            pacman-key --populate
        fi
    }

    prepare_dnf() {
        grep -qs '^\[main\]' /etc/dnf/dnf.conf || printf '[main]\n' >> /etc/dnf/dnf.conf
        set_option /etc/dnf/dnf.conf max_parallel_downloads 5
        case "$SWIPTERM_DISTRIBUTION" in
        alma)
            for repo in /etc/yum.repos.d/almalinux*.repo; do
                [ -f "$repo" ] || continue
                sed -i '/^mirrorlist=https:\/\/mirrors\.almalinux\.org\/mirrorlist\/[^?]*$/s/$/?protocol=https/' "$repo"
            done
            ;;
        openMandriva)
            for repo in /etc/yum.repos.d/openmandriva-*.repo; do
                [ -f "$repo" ] || continue
                sed -i 's|^baseurl=http://abf-downloads\.openmandriva\.org/|baseurl=https://abf-downloads.openmandriva.org/|' "$repo"
            done
            ;;
        mageia)
            sed -i -e 's|^#baseurl=https://mirrors\.kernel\.org/|baseurl=https://mirrors.kernel.org/|' -e 's|^mirrorlist=|#mirrorlist=|' /etc/yum.repos.d/*.repo
            ;;
        esac
    }

    prepare_artix() {
        case "$init" in
        dinit)
            for service in root-ro udev-trigger udevd-early udev-settle udevd; do
                printf 'type = internal\n' > "/etc/dinit.d/$service"
            done
            printf 'type = internal\noptions = starts-rwfs\n' > /etc/dinit.d/early-root-rw.target
            ;;
        s6)
            expression='/s6-linux-init -N/!s/s6-linux-init /&-N /'
            sed -i "$expression" /usr/bin/s6-init
            pacman_hook 90-swipterm-s6-init usr/bin/s6-init "/usr/bin/sed -i '$expression' /usr/bin/s6-init"
            ;;
        esac
        disable_service dhcpcd
    }

    prepare_mageia() {
        [ ! -e /usr/share/locale/C.UTF-8/LC_CTYPE ] || return 0
        step locale
        dnf -y upgrade glibc
        [ -e /usr/share/locale/C.UTF-8/LC_CTYPE ] || dnf -y reinstall glibc
    }

    prepare_slackware() {
        sed -i -E -e 's/^(c5|c6|s0):/#&/' \
            -e 's|/sbin/genpowerfail start$|/sbin/shutdown -h now|' \
            -e 's|/sbin/genpowerfail stop$|/sbin/shutdown -c|' /etc/inittab
        ln -sf hostname /etc/HOSTNAME
        for service in rpc font keymap platform; do
            [ ! -x "/etc/rc.d/rc.$service" ] || disable_service "$service"
        done
        printf '%s\n' "$slackware_mirror" > /etc/slackpkg/mirrors
        swipterm-fetch "${slackware_mirror}GPG-KEY" > "$work/GPG-KEY"
        gpg1 --import "$work/GPG-KEY"
        if ! have diff; then
            swipterm-fetch "${slackware_mirror}CHECKSUMS.md5" > "$work/CHECKSUMS.md5"
            package=$(awk '$2 ~ /^\.\/slackware\/ap\/diffutils-[^/]+\.txz$/ { print substr($2, 3); exit }' "$work/CHECKSUMS.md5")
            [ -n "$package" ] || diagnostic "${slackware_mirror}CHECKSUMS.md5: no slackware/ap/diffutils-*.txz entry"
            archive="$work/${package##*/}"
            download "$slackware_mirror$package" "$archive"
            download "$slackware_mirror$package.asc" "$archive.asc"
            gpg1 --verify "$archive.asc" "$archive"
            installpkg "$archive"
        fi
    }

    regenerate_ssh_host_keys() {
        rm -f /etc/ssh/ssh_host_*
        ssh-keygen -A
    }

    reconcile_kernel() {
        [ -d "$SWIPTERM_KERNEL_STAGING" ] || return 0
        step kernel
        case "$SWIPTERM_DISTRIBUTION" in
        debian | devuan | kali | parrot | ubuntu)
            set_option /etc/initramfs-tools/update-initramfs.conf update_initramfs no
            export INITRD=No
            install_packages -f
            ;;
        alpine)
            set_option /etc/mkinitfs/mkinitfs.conf disable_trigger yes
            ;;
        arch)
            mask /etc/pacman.d/hooks/90-mkinitcpio-install.hook
            ;;
        alma | azure | centos | fedora | openSUSE | oracle | rocky)
            mask /etc/kernel/install.d/50-dracut.install /etc/kernel/install.d/20-grub.install
            rpm -i --justdb --nodeps --noscripts --notriggers --nodigest --nosignature --replacepkgs "$SWIPTERM_KERNEL_STAGING"/*.rpm
            ;;
        esac
        rm -rf "$SWIPTERM_KERNEL_STAGING"
    }

    has_kernel() {
        for kernel_modules in /nix/var/nix/profiles/system/kernel-modules/lib/modules/*; do
            if [ -f /nix/var/nix/profiles/system/kernel ] && [ -f "$kernel_modules/modules.dep" ]; then
                return 0
            fi
        done
        kernel_directories=
        kernel_releases=' '
        for kernel_modules in /lib/modules/* /usr/lib/modules/*; do
            kernel_release=${kernel_modules##*/}
            case $kernel_releases in
            *" $kernel_release "*) continue ;;
            esac
            if [ -f "$kernel_modules/modules.dep" ]; then
                kernel_directories="$kernel_directories $kernel_modules"
                kernel_releases="$kernel_releases$kernel_release "
            fi
        done
        set -- $kernel_directories
        for kernel_modules; do
            kernel_release=${kernel_modules##*/}
            kernel_suffix=${kernel_release##*-}
            kernel_images="$kernel_modules/vmlinuz $kernel_modules/Image /boot/vmlinuz-$kernel_release /boot/vmlinux-$kernel_release /boot/Image-$kernel_release /boot/kernel-$kernel_release"
            if [ "$kernel_suffix" != "$kernel_release" ] && [ -n "$kernel_suffix" ]; then
                kernel_images="$kernel_images /boot/vmlinuz-$kernel_suffix /boot/Image-$kernel_suffix-${kernel_release%-*}"
                [ $# -ne 1 ] || kernel_images="$kernel_images /boot/Image-$kernel_suffix"
            fi
            [ $# -ne 1 ] || kernel_images="$kernel_images /boot/Image.gz /boot/Image"
            for kernel_image in $kernel_images; do
                if [ -f "$kernel_image" ]; then
                    return 0
                fi
            done
        done
        return 1
    }

    has_init() {
        [ -e /sbin/init ] || return 1
        [ "$SWIPTERM_DISTRIBUTION" != alpine ] || have openrc
    }

    detect_init() {
        if have systemctl; then
            init=systemd
        elif have rc-update; then
            init=openrc
        elif have dinitctl; then
            init=dinit
        elif have s6-rc; then
            init=s6
        elif [ -d /etc/runit/runsvdir ]; then
            init=runit
        elif [ -x /sbin/procd ]; then
            init=procd
        elif [ -f /etc/rc.d/rc.M ]; then
            init=slackware
        else
            init=sysvinit
        fi
    }

    add_init() {
        case "$SWIPTERM_DISTRIBUTION" in
        alpine) add openrc ;;
        arch | openSUSE) add systemd-sysvcompat ;;
        debian | kali | parrot | ubuntu) add systemd-sysv ;;
        devuan) add sysvinit-core ;;
        alma | amazon | centos | fedora | mageia | openMandriva | oracle | rocky) add systemd ;;
        azure | rhel) add systemd shadow-utils ;;
        sles) add systemd shadow ;;
        esac
    }

    add_kernel() {
        case "$SWIPTERM_DISTRIBUTION" in
        alt)
            set_option /etc/sysconfig/installkernel MAKE_INITRD /bin/true
            add kernel-image-for-vm
            ;;
        amazon)
            mask /etc/kernel/install.d/50-dracut.install /etc/kernel/install.d/20-grub.install
            add kernel
            ;;
        aosc)
            add linux+kernel
            ;;
        mageia)
            set_option /etc/sysconfig/installkernel NOENTRY yes
            set_option /etc/sysconfig/installkernel NOINITRD yes
            add kernel-server-latest
            ;;
        openMandriva)
            mask /etc/kernel/install.d/50-dracut.install
            add kernel-server
            ;;
        openWrt)
            add kmod-vsock-virtio
            ;;
        slackware)
            : > /.norun-os-initrd-mgr
            add kernel_armv8
            ;;
        chimera)
            add linux-lts '!base-full-firmware' '!base-full-kernel'
            ;;
        gentoo)
            mkdir -p /etc/portage/package.use
            printf 'sys-kernel/gentoo-kernel-bin -initramfs\n' > /etc/portage/package.use/swipterm
            add sys-kernel/gentoo-kernel-bin
            ;;
        esac
    }

    add() {
        packages="$packages $*"
    }

    downloads_upstream() {
        if want_agent claude-code || want_agent codex || want_agent antigravity || want_tool rust; then
            return 0
        fi
        if want_tool go && ! go_from_packages; then
            return 0
        fi
        if want_tool node && ! has_recent_packages; then
            return 0
        fi
        [ "$SWIPTERM_DISTRIBUTION" != arch ] && { want_tool pnpm || want_tool bun; }
    }

    collect_packages() {
        packages=
        if ! has_init; then
            add_init
        fi
        if [ "${SWIPTERM_KERNEL:-}" = container ] && ! has_kernel; then
            add_kernel
        fi
        if [ "$SWIPTERM_DISTRIBUTION" = mageia ]; then
            have depmod || add kmod
            [ -e /usr/lib64/libkmod.so.2 ] || add lib64kmod2
        fi
        if [ "$user" != root ] && [ "$SWIPTERM_DISTRIBUTION" != chimera ] && ! have sudo; then
            add sudo
        fi
        if [ "$SWIPTERM_DISTRIBUTION" = openWrt ]; then
            if [ "$user" != root ]; then
                add shadow-useradd shadow-groupadd
            elif want_tool docker; then
                add shadow-groupadd
            fi
            have usermod || add shadow-usermod
            have su || add shadow-su
            [ -e /usr/share/terminfo/x/xterm-256color ] || add terminfo
        fi
        case "${SWIPTERM_SHELL:-}:$SWIPTERM_DISTRIBUTION" in
        bash:*) have bash || add bash ;;
        zsh:gentoo) have zsh || add app-shells/zsh ;;
        zsh:*) have zsh || add zsh ;;
        fish:chimera | fish:void) have fish || add fish-shell ;;
        fish:gentoo) have fish || add app-shells/fish ;;
        fish:*) have fish || add fish ;;
        nushell:*) have nu || add nushell ;;
        esac
        if [ -n "${SWIPTERM_SSH_PORT:-}" ] && ! have sshd; then
            case "$SWIPTERM_DISTRIBUTION" in
            aosc | arch | chimera | slackware | void) add openssh ;;
            artix) add openssh "openssh-$init" ;;
            gentoo) add net-misc/openssh ;;
            openWrt) have dropbear || add dropbear ;;
            *) add openssh-server ;;
            esac
        fi
        if want_tool build-essentials; then
            case "$SWIPTERM_DISTRIBUTION" in
            alpine) add build-base ;;
            aosc) add devel-base ;;
            arch | artix | void) add base-devel ;;
            chimera) add clang gmake pkgconf ;;
            debian | devuan | kali | parrot | ubuntu) add build-essential ;;
            gentoo) ;;
            openMandriva) add clang make ;;
            slackware) add gcc gcc-g++ make guile gc kernel-headers ;;
            sles)
                if version_at_least 16; then
                    add gcc gcc-c++ make
                else
                    add gcc14 gcc14-c++ make
                fi
                ;;
            *) add gcc gcc-c++ make ;;
            esac
        fi
        if want_tool git && ! have git; then
            case "$SWIPTERM_DISTRIBUTION" in
            alt) add git-core ;;
            gentoo) add dev-vcs/git ;;
            openWrt) add git git-http ;;
            slackware) add git curl brotli nghttp2 nghttp3 ngtcp2 cyrus-sasl ;;
            *) add git ;;
            esac
        fi
        if want_tool docker; then
            case "$SWIPTERM_DISTRIBUTION" in
            alma | centos | oracle | rhel | rocky)
                add docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin iptables-nft ca-certificates
                ;;
            alpine)
                add docker docker-openrc docker-cli-compose docker-cli-buildx
                ;;
            alt)
                add docker-engine docker-cli docker-compose docker-buildx
                ;;
            amazon)
                add docker containerd
                ;;
            aosc | arch | mageia | openSUSE | void)
                add docker docker-compose docker-buildx
                ;;
            artix)
                add docker docker-compose docker-buildx "docker-$init"
                ;;
            azure)
                add moby-engine docker-cli docker-compose docker-buildx
                ;;
            chimera)
                add moby docker-cli docker-compose docker-cli-buildx
                ;;
            gentoo)
                add app-containers/docker app-containers/docker-cli app-containers/docker-compose app-containers/docker-buildx
                ;;
            debian)
                add docker.io ca-certificates
                if [ -z "$SWIPTERM_VERSION_ID" ] || version_at_least 13; then
                    add docker-cli docker-compose docker-buildx
                fi
                ;;
            devuan)
                add docker.io ca-certificates
                if version_at_least 6; then
                    add docker-cli docker-compose docker-buildx
                fi
                ;;
            fedora)
                add moby-engine docker-cli docker-compose docker-buildx ca-certificates
                ;;
            kali | parrot)
                add docker.io docker-cli docker-compose docker-buildx ca-certificates
                ;;
            openMandriva)
                add docker docker-compose
                if ! openmandriva_rock; then
                    add docker-buildx
                fi
                ;;
            openWrt)
                add docker dockerd docker-compose
                ;;
            sles)
                add docker docker-buildx
                if version_at_least 16; then
                    add docker-compose
                fi
                ;;
            ubuntu)
                add docker.io ca-certificates
                if version_at_least 24; then
                    add docker-compose-v2 docker-buildx
                fi
                ;;
            esac
        fi
        if want_tool gnupg; then
            case "$SWIPTERM_DISTRIBUTION" in
            alma | amazon | azure | centos | fedora | mageia | openWrt | oracle | rhel | rocky) have gpg || add gnupg2 ;;
            alt) have gpg2 || add gnupg2 ;;
            gentoo) have gpg || add app-crypt/gnupg ;;
            openSUSE | sles) have gpg || add gpg2 ;;
            slackware) have gpg || add gnupg2 gnutls libassuan libgcrypt libksba libtasn1 nettle npth p11-kit cyrus-sasl sqlite icu4c ;;
            *) have gpg || add gnupg ;;
            esac
        fi
        if want_tool python; then
            case "$SWIPTERM_DISTRIBUTION" in
            alpine) add python3 py3-pip ;;
            alt) add python3 python3-module-pip ;;
            aosc) add python-3 pip ;;
            arch | artix | chimera) add python python-pip ;;
            debian | devuan | kali | parrot | ubuntu) add python3 python3-pip python3-venv ;;
            gentoo) add dev-python/pip ;;
            openMandriva) add python python-pip ;;
            slackware) add python3 python-pip sqlite icu4c gdbm ;;
            sles)
                if version_at_least 16; then
                    add python313 python313-pip
                else
                    add python311 python311-pip
                fi
                ;;
            *) add python3 python3-pip ;;
            esac
        fi
        if want_tool go && go_from_packages; then
            case "$SWIPTERM_DISTRIBUTION" in
            alma | alt | amazon | azure | centos | fedora | mageia | openMandriva | oracle | rhel | rocky) add golang ;;
            debian | kali | ubuntu) add golang-go ;;
            gentoo) add dev-lang/go ;;
            openWrt) add "$golang_package" ;;
            *) add go ;;
            esac
        fi
        if want_tool node; then
            if has_recent_packages; then
                case "$SWIPTERM_DISTRIBUTION" in
                amazon) add nodejs24 ;;
                gentoo) add net-libs/nodejs ;;
                openSUSE | sles) ;;
                slackware) add nodejs brotli nghttp2 nghttp3 ;;
                *) add nodejs ;;
                esac
                if want_tool npm; then
                    case "$SWIPTERM_DISTRIBUTION" in
                    amazon) add nodejs24-npm ;;
                    aosc | chimera | gentoo | openSUSE | slackware | sles | void) ;;
                    *) add npm ;;
                    esac
                fi
            else
                case "$SWIPTERM_DISTRIBUTION" in
                alma | centos | fedora | oracle | rhel | rocky) add libatomic ;;
                alt | debian | devuan | kali | mageia | parrot | ubuntu) add libatomic1 ;;
                azure) add libgcc-atomic ;;
                openMandriva) add lib64atomic1 ;;
                esac
            fi
        fi
        if [ "$SWIPTERM_DISTRIBUTION" = arch ]; then
            if want_tool pnpm; then
                add pnpm
            fi
            if want_tool bun; then
                add bun
            fi
        fi
        if [ -n "$musl" ] && { want_tool pnpm || want_tool bun || want_agent claude-code; }; then
            case "$SWIPTERM_DISTRIBUTION" in
            alpine | void) add libgcc libstdc++ ;;
            openWrt) add libstdcpp libgcc1 ;;
            esac
        fi
        if [ "$SWIPTERM_DISTRIBUTION" = chimera ] && want_tool rust; then
            add libgcc-chimera
        fi
        if [ -n "$musl" ] && want_agent codex; then
            add ripgrep
        fi
        if downloads_upstream; then
            have tar || add tar
            if [ "$SWIPTERM_DISTRIBUTION" != aosc ]; then
                add ca-certificates
            fi
        fi
    }

    sync_packages() {
        [ -z "$packages_synced" ] || return 0
        packages_synced=1
        case "$SWIPTERM_DISTRIBUTION" in
        debian | devuan | kali | parrot | ubuntu)
            if [ ! -e /usr/sbin/policy-rc.d ]; then
                mkdir -p /usr/sbin
                printf '#!/bin/sh\n# swipterm\nexit 101\n' > /usr/sbin/policy-rc.d
                chmod 0755 /usr/sbin/policy-rc.d
                policy_rc_d=/usr/sbin/policy-rc.d
            fi
            apt-get update
            ;;
        alt | aosc)
            apt-get update
            ;;
        alpine | openWrt)
            apk update
            ;;
        chimera)
            apk update
            apk add chimera-repo-user
            apk update
            apk upgrade
            ;;
        gentoo)
            [ -d /var/db/repos/gentoo/profiles ] || emerge-webrsync
            ;;
        arch | artix)
            if [ -e /var/lib/pacman/db.lck ] && ! pgrep -x pacman >/dev/null 2>&1; then
                rm -f /var/lib/pacman/db.lck
            fi
            pacman -Sy --disable-download-timeout
            ;;
        alma | amazon | centos | fedora | mageia | openMandriva | oracle | rhel | rocky)
            if [ "$SWIPTERM_DISTRIBUTION" = oracle ]; then
                dnf -y install "oraclelinux-release-el${SWIPTERM_VERSION_ID%%.*}"
                rm -f /etc/yum.repos.d/base.repo /etc/yum.repos.d/base_latest.repo
            fi
            if [ "$SWIPTERM_DISTRIBUTION" = openMandriva ] && ! openmandriva_rock; then
                dnf -y --setopt=install_weak_deps=False distro-sync
            fi
            if want_tool docker; then
                case "$SWIPTERM_DISTRIBUTION" in
                alma | centos | oracle | rhel | rocky)
                    docker_repo_os=rhel
                    if [ "$SWIPTERM_DISTRIBUTION" = centos ]; then
                        docker_repo_os=centos
                    fi
                    docker_repo_ver=${SWIPTERM_VERSION_ID%%.*}
                    mkdir -p /etc/yum.repos.d
                    cat > /etc/yum.repos.d/docker-ce.repo <<EOF
    [docker-ce-stable]
    name=Docker CE Stable - \$basearch
    baseurl=https://download.docker.com/linux/$docker_repo_os/$docker_repo_ver/\$basearch/stable
    enabled=1
    gpgcheck=1
    gpgkey=https://download.docker.com/linux/$docker_repo_os/gpg
    EOF
                    ;;
                esac
            fi
            if want_tool node; then
                case "$SWIPTERM_DISTRIBUTION:${SWIPTERM_VERSION_ID%%.*}" in
                alma:9 | centos:9 | oracle:9 | rhel:9 | rocky:9) dnf -y module enable nodejs:24 ;;
                esac
            fi
            ;;
        azure)
            tdnf makecache
            ;;
        openSUSE | sles)
            zypper --non-interactive refresh
            ;;
        slackware)
            slackpkg_batch update
            slackpkg_batch upgrade-all
            ;;
        void)
            xbps-install -Suy xbps
            ;;
        esac
    }

    install_packages() {
        sync_packages
        case "$SWIPTERM_DISTRIBUTION" in
        aosc | debian | devuan | kali | parrot | ubuntu)
            apt-get install -y --no-install-recommends -o Dpkg::Options::=--force-confold "$@"
            ;;
        alt)
            apt-get install -y "$@"
            ;;
        alpine | chimera | openWrt)
            apk add "$@"
            ;;
        arch | artix)
            pacman -Su --noconfirm --needed --disable-download-timeout "$@"
            ;;
        gentoo)
            emerge --ask=n --getbinpkg --usepkg --noreplace "$@"
            ;;
        alma | amazon | centos | fedora | mageia | openMandriva | oracle | rhel | rocky)
            if [ "$SWIPTERM_DISTRIBUTION" = openMandriva ] && [ "${SWIPTERM_SHELL:-}" = fish ]; then
                set -- '--enablerepo=*-aarch64-extra' "$@"
            fi
            dnf -y --setopt=install_weak_deps=False install "$@"
            ;;
        azure)
            tdnf -y --setopt=install_weak_deps=False install "$@"
            ;;
        openSUSE | sles)
            zypper --non-interactive --no-refresh install --no-recommends --allow-downgrade "$@"
            ;;
        slackware)
            slackware_packages=
            for name in "$@"; do
                slackware_packages="$slackware_packages $(awk -v name="$name" '$2 == name { print $6; exit }' /var/lib/slackpkg/pkglist)"
            done
            slackpkg_batch install $slackware_packages
            ;;
        void)
            xbps-install -y "$@"
            ;;
        esac
    }

    install_opensuse_node() {
        case "$SWIPTERM_DISTRIBUTION" in
        openSUSE | sles) want_tool node || return 0 ;;
        *) return 0 ;;
        esac
        step node
        if want_tool npm; then
            install_packages nodejs24 npm24
        else
            install_packages nodejs24
        fi
        for tool in node npm npx; do
            if ! have "$tool" && [ -x "/usr/bin/${tool}24" ]; then
                ln -s "${tool}24" "/usr/bin/$tool"
            fi
        done
    }

    remove_bundled_kernels() {
        mask /etc/pacman.d/hooks/90-mkinitcpio-install.hook /etc/pacman.d/hooks/60-mkinitcpio-remove.hook
        pacman -Qq > "$work/installed"
        if [ -n "${SWIPTERM_KERNEL:-}" ]; then
            bundled=$(sed -nE '/^linux-(aarch64-(lts|headers)|firmware)/p' "$work/installed")
        else
            bundled=$(sed -nE '/^linux-(aarch64|firmware)/p' "$work/installed")
        fi
        if [ -n "$bundled" ]; then
            pacman -Rnsu --noconfirm $bundled
        fi
        rm -f /boot/initramfs-linux*.img
    }

    install_go() {
        if ! want_tool go || go_from_packages; then
            return 0
        fi
        step go
        swipterm-fetch "https://go.dev/dl/?mode=json" > "$work/go.json"
        archive=$(sed -n 's/.*"filename"[[:space:]]*:[[:space:]]*"\(go[^"]*\.linux-arm64\.tar\.gz\)".*/\1/p' "$work/go.json" | head -n 1)
        [ -n "$archive" ] || diagnostic "go.dev/dl release JSON: no filename matching go*.linux-arm64.tar.gz"
        checksum=$(sed -n "/\"filename\"[[:space:]]*:[[:space:]]*\"$archive\"/,/\"sha256\"/s/.*\"sha256\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" "$work/go.json")
        require_sha256 "$checksum" "go.dev/dl release JSON for linux-arm64"
        download "https://go.dev/dl/$archive" "$work/go.tar" --decompress --sha256 "$checksum"
        rm -rf /usr/local/go
        tar -xf "$work/go.tar" -C /usr/local
    }

    install_node() {
        if ! want_tool node || has_recent_packages; then
            return 0
        fi
        step node
        base=https://nodejs.org/dist/latest-v24.x
        swipterm-fetch "$base/SHASUMS256.txt" > "$work/SHASUMS256.txt"
        archive=$(grep -o 'node-v[0-9.]*-linux-arm64\.tar\.gz$' "$work/SHASUMS256.txt" | head -n 1)
        [ -n "$archive" ] || diagnostic "$base/SHASUMS256.txt: no node-v*-linux-arm64.tar.gz entry"
        checksum=$(grep " $archive\$" "$work/SHASUMS256.txt" | cut -d ' ' -f 1)
        require_sha256 "$checksum" "$base/SHASUMS256.txt for $archive"
        download "$base/$archive" "$work/node.tar" --decompress --sha256 "$checksum"
        tar -xf "$work/node.tar" -C "$work"
        node=$work/${archive%.tar.gz}
        if ! want_tool npm; then
            rm -rf "$node/bin/npm" "$node/bin/npx" "$node/bin/corepack" "$node/lib/node_modules"
        fi
        cp -R "$node/bin" "$node/include" "$node/lib" "$node/share" /usr/local/
    }

    install_pnpm() {
        if ! want_tool pnpm || [ "$SWIPTERM_DISTRIBUTION" = arch ]; then
            return 0
        fi
        step pnpm
        swipterm-fetch "$npm_registry/@pnpm/exe/latest" > "$work/pnpm.json"
        version=$(json_value version "$npm_registry/@pnpm/exe/latest" < "$work/pnpm.json")
        npm_tarball "@pnpm/exe.linux-arm64$musl" "$version" "$work/pnpm.tar"
        mkdir "$work/pnpm"
        tar -xf "$work/pnpm.tar" -C "$work/pnpm"
        cp "$work/pnpm/package/pnpm" /usr/local/bin/pnpm
        chmod 0755 /usr/local/bin/pnpm
        for name in pn pnpx pnx; do
            ln -sf pnpm "/usr/local/bin/$name"
        done
    }

    install_bun() {
        if ! want_tool bun || [ "$SWIPTERM_DISTRIBUTION" = arch ]; then
            return 0
        fi
        step bun
        swipterm-fetch "$npm_registry/bun/latest" > "$work/bun.json"
        version=$(json_value version "$npm_registry/bun/latest" < "$work/bun.json")
        npm_tarball "@oven/bun-linux-aarch64$musl" "$version" "$work/bun.tar"
        mkdir "$work/bun"
        tar -xf "$work/bun.tar" -C "$work/bun"
        cp "$work/bun/package/bin/bun" /usr/local/bin/bun
        chmod 0755 /usr/local/bin/bun
        ln -sf bun /usr/local/bin/bunx
    }

    install_system_packages() {
        collect_packages
        if [ -n "$packages" ]; then
            step packages
            install_packages $packages
        fi
        case "$SWIPTERM_DISTRIBUTION" in
        openWrt)
            if [ "${SWIPTERM_KERNEL:-}" = container ]; then
                install_openwrt_kernel
            fi
            ;;
        slackware)
            rm -f /.norun-os-initrd-mgr
            ;;
        sles)
            for link in gcc:gcc-14 g++:g++-14 cc:gcc-14 c++:g++-14 python3:python3.11 pip3:pip3.11; do
                if [ ! -e "/usr/bin/${link%%:*}" ] && [ -x "/usr/bin/${link#*:}" ]; then
                    ln -s "${link#*:}" "/usr/bin/${link%%:*}"
                fi
            done
            ;;
        esac
        detect_init
        disable_firewall
    }

    disable_firewall() {
        [ "$init" = systemd ] || return 0
        for service in firewalld iptables ip6tables nftables ufw; do
            if systemctl --root=/ --quiet is-enabled "$service.service" 2>/dev/null; then
                disable_service "$service"
            fi
        done
    }

    openwrt_build_id() {
        case "$1" in
        *[!r0-9a-f-]*) printf '<invalid>' ;;
        r[0-9]*-[0-9a-f]*) printf '%.48s' "$1" ;;
        *) printf '<invalid>' ;;
        esac
    }

    install_openwrt_kernel() {
        case "$SWIPTERM_VERSION_ID" in
        snapshot) directory=https://downloads.openwrt.org/snapshots/targets/armsr/armv8 ;;
        *) directory=https://downloads.openwrt.org/releases/$SWIPTERM_VERSION_ID/targets/armsr/armv8 ;;
        esac
        for modules in /lib/modules/*; do
            set -- "$modules"/*.ko
            [ -e "$1" ] || continue
            if [ ! -e "$modules/Image" ]; then
                build=$(swipterm-fetch "$directory/version.buildinfo")
                [ -n "$build" ] || diagnostic "OpenWrt armsr/armv8/version.buildinfo: empty build ID"
                installed_build=$(. /etc/os-release && printf '%s' "${BUILD_ID:-}")
                [ -n "$installed_build" ] || diagnostic "OpenWrt /etc/os-release: missing BUILD_ID"
                if [ "$build" != "$installed_build" ]; then
                    diagnostic "OpenWrt armsr/armv8/version.buildinfo ($(openwrt_build_id "$build")) does not match /etc/os-release BUILD_ID ($(openwrt_build_id "$installed_build"))"
                fi
                swipterm-fetch "$directory/sha256sums" > "$work/sha256sums"
                kernel=$(sed -n 's/^.* \*\(openwrt-.*armsr-armv8-generic-kernel\.bin\)$/\1/p' "$work/sha256sums" | head -n 1)
                [ -n "$kernel" ] || diagnostic "OpenWrt sha256sums: no openwrt-*armsr-armv8-generic-kernel.bin entry"
                checksum=$(grep " \*$kernel\$" "$work/sha256sums" | cut -d ' ' -f 1)
                require_sha256 "$checksum" "OpenWrt sha256sums for armsr-armv8-generic-kernel.bin"
                download "$directory/$kernel" "$modules/Image" --sha256 "$checksum"
            fi
            for module in "$modules"/*.ko; do
                [ -e "$module" ] || continue
                dependencies=
                for dependency in $(tr '\0' '\n' < "$module" | sed -n 's/^depends=//p' | tr ',' ' '); do
                    dependencies="$dependencies $dependency.ko"
                done
                printf '%s:%s\n' "${module##*/}" "$dependencies"
            done > "$modules/modules.dep"
        done
    }

    remove_template_user() {
        template=$1
        [ "$template" != "$user" ] || return 0
        id "$template" >/dev/null 2>&1 || return 0
        userdel -r "$template"
    }

    admin_group() {
        for group in wheel sudo; do
            if grep -q "^$group:" /etc/group; then
                printf '%s\n' "$group"
                return
            fi
        done
        if have groupadd; then
            groupadd --system wheel || return
        else
            addgroup -S wheel || return
        fi
        printf 'wheel\n'
    }

    shell_path() {
        name=$SWIPTERM_SHELL
        if [ "$name" = nushell ]; then
            name=nu
        fi
        for directory in /usr/bin /bin; do
            if [ -x "$directory/$name" ]; then
                printf '%s\n' "$directory/$name"
                return
            fi
        done
        fail not_installed "$name"
    }

    login_shell() {
        if [ -n "${SWIPTERM_SHELL:-}" ]; then
            shell_path
            return
        fi
        for shell in /bin/bash /bin/ash /bin/sh; do
            if [ -x "$shell" ]; then
                printf '%s\n' "$shell"
                return
            fi
        done
    }

    create_user() {
        group=$(admin_group)
        shell=$(login_shell)
        if id "$user" >/dev/null 2>&1; then
            uid=$(id -u "$user")
            if [ "$uid" -lt 1000 ] || [ "$uid" -ge 60000 ]; then
                fail system_account "$user"
            fi
        else
            mkdir -p /home
            if have useradd; then
                useradd --create-home --shell "$shell" "$user"
            else
                adduser -D -s "$shell" -h "/home/$user" "$user"
            fi
        fi
        join_group "$group"
    }

    set_password_hash() {
        if have usermod; then
            usermod -p "$2" "$1"
        else
            printf '%s:%s\n' "$1" "$2" | chpasswd -e
        fi
    }

    configure_passwords() {
        if [ "$user" != root ]; then
            set_password_hash root '*'
        fi
        set_password_hash "$user" "${SWIPTERM_PASSWORD_HASH:-*}"
    }

    configure_sudo() {
        have sudo || return 0
        sudoers=/etc/sudoers
        if [ ! -e "$sudoers" ] && [ -e /usr/etc/sudoers ]; then
            sudoers=/usr/etc/sudoers
        fi
        if ! grep -Eq '^[#@]includedir[[:space:]]+/etc/sudoers\.d/?[[:space:]]*$' "$sudoers"; then
            if [ "$sudoers" != /etc/sudoers ]; then
                cp "$sudoers" /etc/sudoers
                sudoers=/etc/sudoers
            fi
            printf '\n#includedir /etc/sudoers.d\n' >> /etc/sudoers
            chmod 0440 /etc/sudoers
        fi
        mkdir -p /etc/sudoers.d
        chown 0:0 /etc/sudoers.d
        chmod 0755 /etc/sudoers.d
        printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$user" > /etc/sudoers.d/swipterm
        chown 0:0 /etc/sudoers.d/swipterm
        chmod 0440 /etc/sudoers.d/swipterm
        visudo -cf "$sudoers" || {
            status=$?
            rm -f /etc/sudoers.d/swipterm
            exit "$status"
        }
    }

    configure_doas() {
        have doas || return 0
        if [ "$SWIPTERM_DISTRIBUTION" = chimera ]; then
            if ! grep -qsxF "permit nopass $user" /etc/doas.conf; then
                printf 'permit nopass %s\n' "$user" >> /etc/doas.conf
            fi
            return 0
        fi
        mkdir -p /etc/doas.d
        chown 0:0 /etc/doas.d
        chmod 0755 /etc/doas.d
        printf 'permit nopass %s\n' "$user" > /etc/doas.d/swipterm.conf
        chown 0:0 /etc/doas.d/swipterm.conf
        chmod 0400 /etc/doas.d/swipterm.conf
        doas -C /etc/doas.d/swipterm.conf || {
            status=$?
            rm -f /etc/doas.d/swipterm.conf
            exit "$status"
        }
    }

    configure_polkit() {
        if [ -d /etc/polkit-1/rules.d ] || [ -d /usr/share/polkit-1/rules.d ]; then
            if [ ! -d /etc/polkit-1/rules.d ]; then
                mkdir -p /etc/polkit-1/rules.d
                if getent group polkitd >/dev/null 2>&1; then
                    chown 0:polkitd /etc/polkit-1/rules.d
                    chmod 0750 /etc/polkit-1/rules.d
                elif id -u polkitd >/dev/null 2>&1; then
                    chown polkitd:0 /etc/polkit-1/rules.d
                    chmod 0700 /etc/polkit-1/rules.d
                else
                    chown 0:0 /etc/polkit-1/rules.d
                    chmod 0755 /etc/polkit-1/rules.d
                fi
            fi
            cat > /etc/polkit-1/rules.d/49-swipterm.rules <<EOF
    polkit.addRule(function(action, subject) {
        if (subject.user == "$user") {
            return polkit.Result.YES;
        }
    });
    EOF
            chown 0:0 /etc/polkit-1/rules.d/49-swipterm.rules
            chmod 0644 /etc/polkit-1/rules.d/49-swipterm.rules
        fi
        if [ -d /etc/polkit-1/localauthority/50-local.d ]; then
            cat > /etc/polkit-1/localauthority/50-local.d/49-swipterm.pkla <<EOF
    [Swipterm]
    Identity=unix-user:$user
    Action=*
    ResultAny=yes
    ResultInactive=yes
    ResultActive=yes
    EOF
            chown 0:0 /etc/polkit-1/localauthority/50-local.d/49-swipterm.pkla
            chmod 0644 /etc/polkit-1/localauthority/50-local.d/49-swipterm.pkla
        fi
    }

    load_user() {
        user_group=$(id -gn "$user")
        while IFS=: read -r account _ _ _ _ user_home user_shell; do
            [ "$account" = "$user" ] || continue
            [ -n "$user_home" ] && return 0
            break
        done < /etc/passwd
        diagnostic "/etc/passwd: missing home directory for the container user"
    }

    create_shell_config() {
        case "${SWIPTERM_SHELL:-}" in
        zsh)
            if [ "$SWIPTERM_DISTRIBUTION" = openWrt ] && ! grep -qsF 'PS1=' /etc/zsh/zshrc; then
                printf '%s\n' "PS1='%n@%m:%~%# '" >> /etc/zsh/zshrc
            fi
            if [ ! -e "$user_home/.zshrc" ]; then
                printf 'autoload -Uz compinit && compinit\n' > "$user_home/.zshrc"
                chown "$user:$user_group" "$user_home/.zshrc"
            fi
            ;;
        nushell)
            as_user 'mkdir -p "$HOME/.config/nushell" && touch "$HOME/.config/nushell/env.nu" "$HOME/.config/nushell/config.nu"'
            nu_config=$user_home/.config/nushell/config.nu
            if [ -n "$SWIPTERM_TOOLS$SWIPTERM_AGENTS" ] && [ ! -s "$nu_config" ]; then
                cat > "$nu_config" <<'EOF'
    $env.PNPM_HOME = ($env.HOME | path join ".local" "share" "pnpm")
    $env.PATH = ($env.PATH | split row (char esep) | prepend [
        ($env.HOME | path join ".local" "bin")
        ($env.HOME | path join ".bun" "bin")
        ($env.HOME | path join ".cargo" "bin")
        $env.PNPM_HOME
        ($env.PNPM_HOME | path join "bin")
        ($env.HOME | path join "go" "bin")
        "/usr/local/go/bin"
        "/usr/local/bin"
    ] | uniq)
    EOF
            fi
            if ! grep -qF /run/host-bin "$nu_config"; then
                printf '%s\n' '$env.PATH = ($env.PATH | split row (char esep) | append "/run/host-bin" | uniq)' >> "$nu_config"
            fi
            if ! grep -qF WAYLAND_DISPLAY "$nu_config"; then
                printf '%s\n' '$env.WAYLAND_DISPLAY = ($env.WAYLAND_DISPLAY? | default "/run/host/wayland-0")' >> "$nu_config"
            fi
            ;;
        esac
    }

    configure_account() {
        step account
        case "$SWIPTERM_DISTRIBUTION" in
        ubuntu)
            if [ "$user" != ubuntu ]; then
                remove_template_user ubuntu
                rm -f /etc/sudoers.d/90-cloud-init-users
            fi
            ;;
        arch)
            remove_template_user alarm
            ;;
        artix)
            if [ "$user" != armtix ]; then
                remove_template_user armtix
                sed -i '/^armtix[[:space:]]/d' /etc/sudoers
            fi
            ;;
        openMandriva)
            if [ -d /home/omv ] && id omv >/dev/null 2>&1; then
                chown -R omv: /home/omv
            fi
            remove_template_user omv
            if [ -f /usr/bin/sudo ]; then
                chmod 04111 /usr/bin/sudo
            fi
            ;;
        esac
        if [ "$user" != root ]; then
            create_user
            configure_sudo
            configure_doas
            configure_polkit
            if have loginctl; then
                linger=/var/lib/elogind/linger
                if [ "$init" = systemd ]; then
                    linger=/var/lib/systemd/linger
                fi
                mkdir -p "$linger"
                : > "$linger/$user"
            fi
        fi
        configure_passwords
    }

    configure_shell() {
        step shell
        configure_login_shell
        configure_path
    }

    configure_login_shell() {
        [ -n "${SWIPTERM_SHELL:-}" ] || return 0
        shell=$(shell_path)
        if [ -f /etc/shells ] && ! grep -qx "$shell" /etc/shells; then
            printf '%s\n' "$shell" >> /etc/shells
        fi
        if [ "$user_shell" != "$shell" ]; then
            if have usermod; then
                usermod -s "$shell" "$user"
            else
                sed -i "s|^\($user:\([^:]*:\)\{5\}\)[^:]*\$|\1$shell|" /etc/passwd
            fi
        fi
        create_shell_config
    }

    configure_ssh() {
        [ -n "$SWIPTERM_DISTRIBUTION" ] || return 0
        case "$SWIPTERM_DISTRIBUTION" in
        debian | devuan | kali | parrot | ubuntu) ssh_service=ssh ;;
        *) ssh_service=sshd ;;
        esac
        if [ "$init" = systemd ]; then
            for socket in ssh.socket sshd.socket; do
                if systemctl --root=/ --quiet is-enabled "$socket" 2>/dev/null; then
                    systemctl --root=/ disable "$socket"
                fi
            done
        fi
        if [ -z "${SWIPTERM_SSH_PORT:-}" ]; then
            case "$init:$SWIPTERM_DISTRIBUTION" in
            systemd:*)
                if systemctl --root=/ --quiet is-enabled "$ssh_service.service" 2>/dev/null; then
                    disable_service "$ssh_service"
                fi
                ;;
            procd:openWrt) ! have dropbear || disable_service dropbear ;;
            *:alt | *:artix | *:slackware) ! have sshd || disable_service sshd ;;
            esac
            return 0
        fi
        step ssh
        password=$SWIPTERM_SSH_PASSWORD_AUTHENTICATION
        pubkey=$SWIPTERM_SSH_PUBKEY_AUTHENTICATION
        if [ "$pubkey" = yes ] && [ -n "${SWIPTERM_SSH_AUTHORIZED_KEYS:-}" ]; then
            keys=$user_home/.ssh
            if [ "$SWIPTERM_DISTRIBUTION" = openWrt ] && [ "$user" = root ]; then
                keys=/etc/dropbear
            fi
            mkdir -p "$keys"
            printf '%s\n' "$SWIPTERM_SSH_AUTHORIZED_KEYS" > "$keys/authorized_keys"
            chmod 0700 "$keys"
            chmod 0600 "$keys/authorized_keys"
            chown -R "$user:$user_group" "$keys"
        fi
        if [ "$SWIPTERM_DISTRIBUTION" = openWrt ]; then
            configure_dropbear
        else
            configure_openssh
        fi
    }

    configure_dropbear() {
        dropbear_password=off
        if [ "$password" = yes ]; then
            dropbear_password=on
        fi
        {
            printf 'config dropbear\n'
            printf '\toption PasswordAuth %s\n' "$dropbear_password"
            printf '\toption RootPasswordAuth %s\n' "$dropbear_password"
            printf '\toption Port %s\n' "$SWIPTERM_SSH_PORT"
        } > /etc/config/dropbear
        enable_service dropbear
    }

    configure_openssh() {
        sshd_config=/etc/ssh/sshd_config
        if [ "$SWIPTERM_DISTRIBUTION" = alt ]; then
            sshd_config=/etc/openssh/sshd_config
        fi
        mkdir -p /run/sshd
        ssh-keygen -A
        sshd_bin=$(command -v sshd) || fail not_installed sshd
        {
            printf 'Port %s\n' "$SWIPTERM_SSH_PORT"
            printf 'PasswordAuthentication %s\n' "$password"
            printf 'KbdInteractiveAuthentication %s\n' "$password"
            printf 'ChallengeResponseAuthentication %s\n' "$password"
            printf 'PubkeyAuthentication %s\n' "$pubkey"
            if [ "$user" = root ] && [ "$password" = yes ]; then
                printf 'PermitRootLogin yes\n'
            elif [ "$user" = root ]; then
                printf 'PermitRootLogin prohibit-password\n'
            fi
        } > "$work/sshd_swipterm"
        if [ -f "$sshd_config" ] &&
            ! grep -Eq '^[[:space:]]*Include[[:space:]]+"?/etc/ssh/sshd_config\.d/' "$sshd_config"; then
            directives='Port|PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PubkeyAuthentication'
            if [ "$user" = root ]; then
                directives="$directives|PermitRootLogin"
            fi
            sed -i -E "s/^[[:space:]]*($directives)[[:space:]=]/#&/" "$sshd_config"
            { cat "$work/sshd_swipterm"; printf '\n'; cat "$sshd_config"; } > "$work/sshd_config"
            cat "$work/sshd_config" > "$sshd_config"
        else
            if [ -f "$sshd_config" ]; then
                sed -i -E 's/^[[:space:]]*Port[[:space:]=]/#&/' "$sshd_config"
            fi
            mkdir -p /etc/ssh/sshd_config.d
            cat "$work/sshd_swipterm" > /etc/ssh/sshd_config.d/10-swipterm.conf
        fi
        "$sshd_bin" -t
        enable_service "$ssh_service"
    }

    configure_docker() {
        want_tool docker || return 0
        step docker
        ensure_group docker
        if [ "$user" != root ]; then
            join_group docker
        fi
        case "$SWIPTERM_DISTRIBUTION" in
        artix)
            case "$init" in
            dinit) enable_service dockerd ;;
            runit)
                expression='s/modprobe -q loop || exit 1/modprobe -q loop || true/;/^mountpoint -q .sys.fs.cgroup.systemd/,/^}/d'
                sed -i "$expression" /etc/runit/sv/docker/run
                pacman_hook 90-swipterm-docker-runit etc/runit/sv/docker/run "/usr/bin/sed -i '$expression' /etc/runit/sv/docker/run"
                enable_service docker
                ;;
            *) enable_service docker ;;
            esac
            ;;
        chimera | openWrt) enable_service dockerd ;;
        void)
            enable_service containerd
            enable_service docker
            ;;
        *) enable_service docker ;;
        esac
    }

    configure_path() {
        case "$SWIPTERM_DISTRIBUTION" in
        debian | devuan | kali | parrot | ubuntu)
            if [ -e /etc/zsh/zprofile ] || have zsh; then
                line='emulate sh -c '\''for swipterm_profile in /etc/profile.d/*.sh; do [ -r "$swipterm_profile" ] && . "$swipterm_profile"; done; unset swipterm_profile'\'
                mkdir -p /etc/zsh
                if ! grep -qxF "$line" /etc/zsh/zprofile 2>/dev/null; then
                    printf '%s\n' "$line" >> /etc/zsh/zprofile
                fi
            fi
            ;;
        esac
        if [ -z "$SWIPTERM_TOOLS$SWIPTERM_AGENTS" ]; then
            return 0
        fi
        mkdir -p /etc/profile.d /etc/fish/conf.d
        cat > /etc/profile.d/swipterm.sh <<'EOF'
    PNPM_HOME="$HOME/.local/share/pnpm"
    export PNPM_HOME
    for swipterm_path in /usr/local/bin /usr/local/go/bin "$HOME/go/bin" "$PNPM_HOME/bin" "$PNPM_HOME" "$HOME/.bun/bin" "$HOME/.cargo/bin" "$HOME/.local/bin"; do
        case ":$PATH:" in
        *":$swipterm_path:"*) ;;
        *) PATH="$swipterm_path:$PATH" ;;
        esac
    done
    unset swipterm_path
    export PATH
    EOF
        chmod 0755 /etc/profile.d/swipterm.sh
        cat > /etc/fish/conf.d/swipterm.fish <<'EOF'
    set -gx PNPM_HOME $HOME/.local/share/pnpm
    for swipterm_path in /usr/local/bin /usr/local/go/bin $HOME/go/bin $PNPM_HOME/bin $PNPM_HOME $HOME/.bun/bin $HOME/.cargo/bin $HOME/.local/bin
        contains -- $swipterm_path $PATH
        or set -gx PATH $swipterm_path $PATH
    end
    EOF
    }

    write_user_config() {
        printf '    ~/%s\n' "$1"
        as_user "mkdir -p \"\$HOME/$(dirname "$1")\" && cat > \"\$HOME/$1\""
    }

    install_rust() {
        if ! want_tool rust; then
            return 0
        fi
        step rust
        target=aarch64-unknown-linux-gnu
        if [ -n "$musl" ]; then
            target=aarch64-unknown-linux-musl
        fi
        rustup_init=https://static.rust-lang.org/rustup/dist/$target/rustup-init
        swipterm-fetch "$rustup_init.sha256" > "$work/rustup-init.sha256"
        checksum=$(cut -d ' ' -f 1 < "$work/rustup-init.sha256")
        require_sha256 "$checksum" "$rustup_init.sha256"
        download "$rustup_init" "$work/rustup-init" --sha256 "$checksum"
        rustup_dir=$(mktemp -d /tmp/swipterm-rustup.XXXXXX)
        chown "$user:$user_group" "$rustup_dir"
        cp "$work/rustup-init" "$rustup_dir/rustup-init"
        chmod 0755 "$rustup_dir/rustup-init"
        as_user "\"$rustup_dir/rustup-init\" -y --profile minimal --no-modify-path"
        rm -rf "$rustup_dir"
    }

    install_antigravity() {
        if ! want_agent antigravity; then
            return 0
        fi
        step antigravity
        platform=linux_arm64
        if [ -n "$musl" ]; then
            platform=linux_arm64_musl
        fi
        swipterm-fetch "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/$platform.json" > "$work/antigravity.json"
        url=$(json_value url "Antigravity manifests/$platform.json" < "$work/antigravity.json")
        download "$url" "$work/antigravity.tar" --decompress
        mkdir "$work/antigravity"
        tar -xf "$work/antigravity.tar" -C "$work/antigravity"
        as_user 'mkdir -p "$HOME/.local/bin"'
        cp "$work/antigravity/antigravity" "$user_home/.local/bin/agy"
        chown "$user:$user_group" "$user_home/.local/bin/agy"
        chmod 0755 "$user_home/.local/bin/agy"
        as_user '"$HOME/.local/bin/agy" install'
    }

    install_codex() {
        if ! want_agent codex; then
            return 0
        fi
        step codex
        swipterm-fetch "$npm_registry/@openai/codex/latest" > "$work/codex.json"
        version=$(json_value version "$npm_registry/@openai/codex/latest" < "$work/codex.json")
        npm_tarball @openai/codex "$version-linux-arm64" "$work/codex.tar"
        standalone=$user_home/.codex/packages/standalone
        release=$standalone/releases/$version-aarch64-unknown-linux-musl
        as_user "mkdir -p \"$release\" \"\$HOME/.local/bin\" &&
            tar -xf - -C \"$release\" --strip-components=3 &&
            ln -sfn \"$release\" \"$standalone/current\" &&
            ln -sf \"$standalone/current/bin/codex\" \"\$HOME/.local/bin/codex\"" < "$work/codex.tar"
        if [ -n "$musl" ]; then
            as_user "ln -sf /usr/bin/rg \"$release/codex-path/rg\""
        fi
        write_user_config .codex/config.toml <<'EOF'
    check_for_update_on_startup = false

    [features]
    daemon_auto_start = false
    EOF
    }

    install_claude_code() {
        want_agent claude-code || return 0
        step claude_code
        base=https://downloads.claude.ai/claude-code-releases
        platform=linux-arm64$musl
        version=$(swipterm-fetch "$base/latest")
        case "$version" in
        [0-9]*.[0-9]*.[0-9]*) ;;
        *) diagnostic "$base/latest: expected a major.minor.patch version" ;;
        esac
        swipterm-fetch "$base/$version/manifest.zst.json" > "$work/manifest.zst.json"
        checksum=$(tr -d ' \t\r\n' < "$work/manifest.zst.json" |
            sed -n "s/.*\"$platform\":{[^{}]*\"checksum\":\"\([^\"]*\)\".*/\1/p")
        require_sha256 "$checksum" "Claude Code manifest.zst.json for $platform"
        downloads=$user_home/.claude/downloads
        as_user "mkdir -p \"$downloads\""
        download "$base/$version/$platform/claude.zst" "$downloads/claude-$version" --decompress --sha256 "$checksum"
        chown "$user:$user_group" "$downloads/claude-$version"
        chmod 0755 "$downloads/claude-$version"
        as_user "cd \"$downloads\" && ./claude-$version install $version"
        rm -f "$downloads/claude-$version"
    }

    clean_caches() {
        step cleanup
        case "$SWIPTERM_DISTRIBUTION" in
        alt | aosc | debian | devuan | kali | parrot | ubuntu) apt-get clean ;;
        arch | artix) rm -rf /var/cache/pacman/pkg/* ;;
        azure) tdnf clean all ;;
        chimera | openWrt) apk cache purge ;;
        gentoo) rm -rf /var/cache/binpkgs/* /var/cache/distfiles/* ;;
        nixos)
            nix-collect-garbage -d --quiet
            nix-store --optimise
            ;;
        slackware) rm -rf /var/cache/packages/* ;;
        void) rm -rf /var/cache/xbps/* ;;
        esac
    }

    build_nixos() {
        step nixos
        if [ -e /nix-path-registration ]; then
            nixos_unit register-nix-paths
        fi
        if [ -e /etc/systemd/system/nix-channel-init.service ]; then
            nixos_unit nix-channel-init
        fi
        mkdir -p /etc/nixos
        printf '%s' "$SWIPTERM_NIXOS_CONFIGURATION" > /etc/nixos/configuration.nix
        printf '%s' "$SWIPTERM_NIXOS_MODULE" > /etc/nixos/swipterm.nix
        NIX_PATH=nixpkgs=/nix/var/nix/profiles/per-user/root/channels/nixos:nixos-config=/etc/nixos/configuration.nix \
            nixos-rebuild boot
        system=$(readlink -f /nix/var/nix/profiles/system)
        nixos_activate "$system"
    }

    configure_nixos_account() {
        step account
        configure_passwords
    }

    configure_nixos_shell() {
        step shell
        create_shell_config
        configure_path
    }

    case "$user" in
    root) ;;
    "" | -* | *[!A-Za-z0-9._-]*) fail invalid_username "$user" ;;
    esac

    if [ -z "$SWIPTERM_DISTRIBUTION" ] &&
        [ -n "${SWIPTERM_SHELL:-}${SWIPTERM_SSH_PORT:-}$SWIPTERM_TOOLS$SWIPTERM_AGENTS" ]; then
        warn unrecognized_distribution
        SWIPTERM_SHELL='' SWIPTERM_SSH_PORT='' SWIPTERM_TOOLS='' SWIPTERM_AGENTS=''
    fi
    tools=" $SWIPTERM_TOOLS "
    agents=" $SWIPTERM_AGENTS "
    musl=
    if have ldd; then
        if ldd --version 2>&1 | grep -q musl; then
            musl=-musl
        fi
    elif exists /lib/ld-musl-*.so.1 && ! exists /lib/ld-linux-* /usr/lib/ld-linux-*; then
        musl=-musl
    fi
    detect_init
    npm_registry=https://registry.npmjs.org
    slackware_mirror=https://slackware.uk/slackwarearm/slackwareaarch64-current/
    packages_synced=

    if [ "$SWIPTERM_DISTRIBUTION" = oracle ] && [ -f /etc/pki/rpm-gpg/RPM-GPG-KEY-oracle ]; then
        sed -i 's|file:///RPM-GPG-KEY-oracle|file:///etc/pki/rpm-gpg/RPM-GPG-KEY-oracle|' /etc/yum.repos.d/*.repo
    fi
    stage reconcile_kernel
    case "$SWIPTERM_DISTRIBUTION" in
    arch)
        stage generate_locale
        stage init_keyring
        ;;
    artix)
        stage generate_locale
        stage remove_bundled_kernels
        stage prepare_artix
        ;;
    chimera) mask /etc/tmpfiles.d/resolv.conf ;;
    alma | amazon | centos | fedora | openMandriva | oracle | rhel | rocky) prepare_dnf ;;
    mageia)
        prepare_dnf
        stage prepare_mageia
        ;;
    slackware)
        stage prepare_slackware
        stage regenerate_ssh_host_keys
        ;;
    esac

    if [ "$SWIPTERM_DISTRIBUTION" = nixos ]; then
        stage build_nixos
        stage configure_nixos_account
        load_user
        stage configure_nixos_shell
        stage install_claude_code
        stage install_codex
        stage install_antigravity
        stage clean_caches
        rm -f "$progress"
        exit 0
    fi

    if [ -n "$SWIPTERM_DISTRIBUTION" ]; then
        if [ "$SWIPTERM_DISTRIBUTION" = openWrt ] && want_tool go; then
            sync_packages
            apk search 'golang1.*' > "$work/golang-packages"
            golang_package=$(sed -n 's/^\(golang1\.[0-9]*\)-[0-9].*/\1/p' "$work/golang-packages" | sort -t . -k 2 -n | tail -n 1)
        fi
        stage install_system_packages
        stage install_opensuse_node
        mkdir -p /usr/local/bin
        stage install_go
        stage install_node
        stage install_pnpm
        stage install_bun
    fi

    stage configure_account
    load_user
    stage configure_shell
    stage configure_ssh
    stage configure_docker
    stage install_rust
    stage install_claude_code
    stage install_codex
    stage install_antigravity
    stage clean_caches
    rm -f "$progress"
    """#
}
