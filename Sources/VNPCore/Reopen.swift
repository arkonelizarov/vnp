import Foundation

/// Opens the new copy of VNP after an update has replaced the old one.
public enum Reopen {
    /// Run by `/bin/sh` with the app, the process that is ending and an argument for the new copy.
    ///
    /// For about a second macOS may still take the ended copy for a running one. `open` then starts nothing and
    /// reports no error, so the script looks whether this user's VNP really runs and tries again. The network
    /// extension has another process name and another user. `wait` is how long one try may take, in tenths of a second.
    public static func script(open: String = "/usr/bin/open", isRunning: String = isRunning(), wait: Int = 30) -> String {
        """
        while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
        for try in 1 2 3 4 5 6 7 8 9 10; do
          \(open) -g "$0" --args "$2"
          tenth=0
          while [ "$tenth" -lt \(wait) ]; do
            \(isRunning) >/dev/null && exit 0
            /bin/sleep 0.1
            tenth=$((tenth + 1))
          done
        done
        exit 1
        """
    }

    /// Looks for the app itself. The process that Claude talks to has the same name and may outlive an update.
    public static func isRunning(list: String = "/bin/ps -ww -U \"$(/usr/bin/id -u)\" -o ucomm=,args=") -> String {
        "\(list) | /usr/bin/awk '$1 == \"VNP\" && !/ --mcp *$/ { found = 1 } END { exit !found }'"
    }
}
