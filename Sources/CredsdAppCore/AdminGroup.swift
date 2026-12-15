import Foundation

/// The `admin` group multi-admin warning. `doctor` warns when the macOS `admin` group has
/// members other than the current user, because a Homebrew prefix is only as trustworthy as the set
/// of people who can write it. `root` is always a member of `admin` on macOS and is not a human
/// co-admin, so it must never trigger the warning. Pure so a test can inject a member list.
public enum AdminGroup {
    public static func otherMembers(_ members: [String], currentUser: String?) -> [String] {
        members.filter { $0 != currentUser && $0 != "root" }
    }
}
