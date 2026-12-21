<p align="center">
  <img src="assets/readme/icon.svg" alt="" width="160">
</p>

<h1 align="center">Swipterm</h1>

<p align="center">A Linux environment and Ghostty-based terminal for iOS.</p>

## Features

- **Any distribution, any Linux kernel**: Boots unmodified ARM64 Linux kernels from built-in distros or your own rootfs.
- **Fast out of the box**: Powered by a custom ARM64 emulator in [SwiptermKit](https://github.com/swipt-automation/SwiptermKit) that stays fast even without JIT.
- **Optional automatic JIT**: Automatically enables native ARM64 JIT via Swipt on sideloaded builds.
- **Native Ghostty terminal**: Built on `libghostty` with native iOS host integration.

## Installation

> Swipterm and LocalDevVPN were removed from the App Store at the same time.
> I'll try to get Swipterm reinstated, but the odds are slim.
> If you can help, please [contact me](https://sekai.icu/about/).

### ~~App Store~~

~~Download Swipterm on the [App Store](https://apps.apple.com/us/app/swipterm/id6838384156).~~

### ~~TestFlight~~

~~Join the [Swipterm public beta](https://testflight.apple.com/join/Sqgw9nc5) on TestFlight.~~

### Sideload

AltStore source:

```text
https://github.com/swipt-automation/Swipterm/releases/latest/download/altstore.json
```

Or download [Swipterm.ipa](https://github.com/swipt-automation/Swipterm/releases/latest/download/Swipterm.ipa).

### TrollStore

TrollApps source:

```text
https://github.com/swipt-automation/Swipterm/releases/latest/download/trollapps.json
```

### Jailbreak

APT repository (rootless and roothide):

```text
https://apt.swipt.io/
```

### Nightly builds

Nightly builds are available from the [Nightly release](https://github.com/swipt-automation/Swipterm/releases/tag/nightly).

AltStore source:

```text
https://github.com/swipt-automation/Swipterm/releases/download/nightly/altstore.json
```

TrollApps source:

```text
https://github.com/swipt-automation/Swipterm/releases/download/nightly/trollapps.json
```

APT repository:

```text
https://apt.swipt.io/nightly/
```

## Run in the background

To run in the background using low-precision location (which does not actually activate your GPS or drain your battery), run `swipterm caffeinate` in the terminal. This turns on background execution and shows a toggle in Settings.

## Benchmarks

| Benchmark                                     | Swipterm (with JIT) | Swipterm | iSH-arm64           | iSH                  |
|-----------------------------------------------|---------------------|----------|---------------------|----------------------|
| Lua 5.4.9 (`make -j6`)                        | **10.39s**          | 26.60s   | 39.86s              | 88.21s               |
| Git 2.52.0 (`tar -xf` + `git add`)            | **3.44s**           | 6.06s    | 19.52s              | 48.38s               |
| sing-box 1.14.4 (`go build -p 6`, cold cache) | **138.03s**         | 291.38s  | Crashed (`SIGSEGV`) | Crashed (`SIGSEGV`)  |
| Ninja 1.12.1 (CMake Release, `-j6`)           | **32.71s**          | 82.40s   | 126.15s             | Crashed (`SIGILL`)   |
| ripgrep 14.1.1 (`cargo build --release -j6`)  | **416.14s**         | 773.68s  | Crashed (`ENOMEM`)  | Crashed (Cargo hang) |

## License

```text
Copyright (C) 2026 by nekohasekai <i@sekai.icu>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <http://www.gnu.org/licenses/>.

In addition, no derivative work may use the name or imply association
with this application without prior consent.
```
