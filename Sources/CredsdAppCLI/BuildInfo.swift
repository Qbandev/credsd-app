import Foundation

/// The build version, stamped from the release git tag at build time by `scripts/build-app.sh`
/// (which the release workflow drives in `release.yml`). The committed default marks an unversioned
/// local or development build; it is never the version of a published release.
enum BuildInfo {
    static let version = "0.0.0-dev"
}
