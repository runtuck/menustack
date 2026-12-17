# AGENTS.md

Notes for AI coding agents (and humans) working on MenuStack. Start with `README.md` and `docs/SPEC.md`.

- Stack: Swift 6 + AppKit/SwiftUI, no Xcode project and no dependencies. `./build.sh` (build), `./build.sh install`, `./build.sh test`, `./build.sh release`, `./build.sh snapshot`.
- Keep pure logic (allow-list format, matching, filtering, versions, release checks) in `Source/Logic.swift` with tests in `Tests/main.swift`.
- Never write allow-list entries from scratch or change any field but `isAllowed`: the system ignores entries it did not make.
- Keep it small and private: the update check in `Source/Updater.swift` is the only network code. No Screen Recording, no new permissions.
- Release builds are signed on the maintainer's Mac with a stable self-signed certificate (keeps the Accessibility grant across updates) and not notarized; CI only tests and verifies checksums. Version lives in `build.sh` (`VERSION`, `BUILD`) and `CHANGELOG.md`.
- `-D SNAPSHOT` builds render the real views with demo data (`Source/Snapshot.swift`). Never ship them.
- Release zips are signed (Ed25519) by `tools/sign_release.swift`; the private key lives outside the repo at `~/.config/runtuck/menustack-signing.key`. Never commit it. The public key is `ReleaseCheck.publicKey`.
