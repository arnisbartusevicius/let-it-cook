import Foundation

/// One sudoers file per account, restricted to the commands in allowedCommands.
public enum Sudoers {
    public static func filePath(forUID uid: UInt32) -> String {
        "/etc/sudoers.d/let-it-cook-\(uid)"
    }

    /// The app normally cannot read the rule. Use only a conservative metadata hint here.
    /// The privileged scripts check the actual bytes and the controller verifies every change.
    public static func isInstalled(forUID uid: UInt32) -> Bool {
        guard let info = try? FileManager.default.attributesOfItem(atPath: filePath(forUID: uid)) else { return false }
        return info[.type] as? FileAttributeType == .typeRegular &&
            info[.ownerAccountID] as? Int == 0 && info[.groupOwnerAccountID] as? Int == 0 &&
            info[.posixPermissions] as? Int == 0o440 && info[.size] as? Int == fileContent(forUID: uid).utf8.count
    }

    public static var allowedCommands: [[String]] {
        [
            [Pmset.path] + Pmset.arguments(disableSleep: false),
            [Pmset.path] + Pmset.arguments(disableSleep: true),
            [Pmset.path] + Pmset.sleepNowArguments,
        ]
    }

    // A numeric UID survives account renames and needs no sudoers escaping.
    public static func ruleLine(forUID uid: UInt32) -> String {
        let commands = allowedCommands.map { $0.joined(separator: " ") }.joined(separator: ", ")
        return "#\(uid) ALL=(root) NOPASSWD: \(commands)"
    }

    public static func fileContent(forUID uid: UInt32) -> String {
        "# Installed by Let It Cook. Delete this file to revoke.\n" + ruleLine(forUID: uid) + "\n"
    }

    // Both privileged operations must reject symlinks, changed rules and unexpected ownership.
    private static func checkRule(forUID uid: UInt32) -> String {
        """
        set -eu
        rule=\(shellQuote(filePath(forUID: uid)))
        content=\(shellQuote(fileContent(forUID: uid)))
        if [ -e "$rule" ] || [ -L "$rule" ]; then
            [ ! -L "$rule" ] && [ -f "$rule" ] &&
                [ "$(/usr/bin/stat -f '%u:%g:%OLp' "$rule")" = '0:0:440' ] &&
                /usr/bin/printf '%s' "$content" | /usr/bin/cmp -s - "$rule" ||
                { echo "Refusing to change an unexpected file at $rule." >&2; exit 1; }
        fi

        """
    }

    /// Sudo ignores dotted staging names. Link the validated file into place atomically
    /// without overwriting a file created concurrently, then drop the temporary link.
    public static func installScript(forUID uid: UInt32) -> String {
        checkRule(forUID: uid) + """
        if [ -e "$rule" ]; then exit 0; fi
        umask 077
        tmp=$(/usr/bin/mktemp "$rule.XXXXXXXX")
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/printf '%s' "$content" > "$tmp"
        /usr/sbin/chown root:wheel "$tmp"
        /bin/chmod 0440 "$tmp"
        /usr/sbin/visudo -cf "$tmp" >/dev/null
        /bin/ln "$tmp" "$rule"
        """
    }

    // Keep the rule until we verify that our sleep override has been cleared.
    public static func uninstallScript(forUID uid: UInt32, restore: Bool) -> String {
        let check = checkRule(forUID: uid)
        let remove = #"/bin/rm -f "$rule""#
        guard restore else { return check + remove }
        let enable = ([Pmset.path] + Pmset.arguments(disableSleep: false)).joined(separator: " ")
        return check + """
        \(enable)
        settings=$(\(Pmset.path) -g)
        /usr/bin/printf '%s\\n' "$settings" | /usr/bin/awk '
            $1 == "SleepDisabled" { count++; valid = NF == 2 && $2 ~ /^0$/ }
            END { exit !(count == 1 && valid) }
        ' || { echo "Could not verify normal sleep. Keeping the rule for recovery." >&2; exit 1; }
        \(remove)
        """
    }

    public static func adminAppleScript(_ script: String, prompt: String) -> String {
        "do shell script \(appleScriptString(script)) with prompt \(appleScriptString(prompt)) with administrator privileges"
    }
}

public func shellQuote(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

public func appleScriptString(_ s: String) -> String {
    let escaped = s
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: "\\n")
        .replacingOccurrences(of: "\r", with: "\\r")
    return "\"" + escaped + "\""
}
