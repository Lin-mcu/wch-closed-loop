# third_party/wlink

`wlink.exe` 0.1.3 (Windows x64) is bundled unmodified from the open-source project **ch32-rs/wlink**
(<https://github.com/ch32-rs/wlink>, <https://crates.io/crates/wlink>), a third-party command line
flashing / debugging tool for WCH-Link(RV) probes. It is **not** a WCH official tool. The upstream
README notes that the tool is still in development; this skill therefore pins version 0.1.3, checks
`SHA256` in `doctor.ps1`, and keeps the flash/verify/reset steps replaceable through profile
`custom_cmd` hooks.

- Upstream README (as shipped in the 0.1.3 release archive): `README-upstream.md`
- License: dual-licensed **MIT OR Apache-2.0** (see `LICENSE-MIT`, `LICENSE-APACHE`)
- Binary: `wlink.exe` (1,573,888 bytes), sha256 in `SHA256`

The WCH-LinkE / WCH-Link USB driver is **not** part of this package; install it from WCH
(or the driver shipped with an existing MounRiver Studio installation, `...\others\LinkDrv\WCHLink`).
