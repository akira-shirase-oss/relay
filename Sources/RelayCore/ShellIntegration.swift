import Foundation

/// Installs Relay's zsh integration and builds the environment for a shell.
///
/// The integration uses the same trick as other terminals: Relay points
/// `ZDOTDIR` at its own directory, whose `.zshenv` restores the user's
/// `ZDOTDIR`, sources the user's `.zshenv`, then loads `relay.zsh` for
/// interactive shells. zsh reads every later startup file (`.zprofile`,
/// `.zshrc`, `.zlogin`) from the restored `ZDOTDIR`, so the user's own setup
/// runs unchanged. The integration only adds hooks; it never edits prompts
/// beyond appending one invisible mark.
public enum ShellIntegration {
    public static let zshenv = #"""
    # Relay shell integration bootstrap. Generated; do not edit.
    if [[ -n "${RELAY_ORIG_ZDOTDIR+x}" ]]; then
      ZDOTDIR="$RELAY_ORIG_ZDOTDIR"
      unset RELAY_ORIG_ZDOTDIR
    else
      unset ZDOTDIR
    fi
    if [[ -r "${ZDOTDIR:-$HOME}/.zshenv" ]]; then
      source "${ZDOTDIR:-$HOME}/.zshenv"
    fi
    if [[ -o interactive && -r "$RELAY_SHELL_INTEGRATION" ]]; then
      source "$RELAY_SHELL_INTEGRATION"
    fi
    """#

    /// Emits OSC 133 marks (A prompt, B input, C command with its text,
    /// D exit status) and OSC 7 (working directory).
    public static let relayZsh = #"""
    # Relay shell integration for zsh. Generated; do not edit.
    [[ -n "$RELAY_INTEGRATION_LOADED" ]] && return
    typeset -g RELAY_INTEGRATION_LOADED=1
    typeset -gi __relay_running=0
    autoload -Uz add-zsh-hook

    __relay_urlencode() {
      emulate -L zsh
      setopt localoptions nomultibyte
      local s="$1" out="" c hex
      local -i i
      for (( i = 1; i <= ${#s}; i++ )); do
        c="${s[i]}"
        case "$c" in
          [a-zA-Z0-9._~/-]) out+="$c" ;;
          *) printf -v hex '%%%02X' "'$c"; out+="$hex" ;;
        esac
      done
      REPLY="$out"
    }

    __relay_precmd() {
      local ret=$?
      if (( __relay_running )); then
        printf '\e]133;D;%d\a' "$ret"
        __relay_running=0
      fi
      __relay_urlencode "$PWD"
      printf '\e]7;file://%s%s\a' "${HOST}" "$REPLY"
      printf '\e]133;A\a'
      # Prompt themes may rebuild PS1 on every prompt, so re-append the
      # input mark when it is missing.
      if [[ "$PS1" != *$'\e]133;B\a'* ]]; then
        PS1="${PS1}%{"$'\e]133;B\a'"%}"
      fi
    }

    __relay_preexec() {
      # An alias (`cc`, `claude-personal`): send what it expands to, so the
      # agent behind it is recognised. zsh gives the expanded line as $2.
      local line="$1"
      (( ${+aliases[${${(z)1}[1]}]} )) && line="$2"
      __relay_urlencode "$line"
      printf '\e]133;C;cmdline_url=%s\a' "$REPLY"
      __relay_running=1
    }

    # Settings > Agent Permissions: agents started here get the flags for the
    # current mode (asked from Relay each time, so changes apply at once).
    if [[ -n "$RELAY_CLI" && -x "$RELAY_CLI" ]]; then
      # One flag per line (the Relay primer has spaces); empty lines dropped.
      claude() { local -a f; f=(${(f)"$("$RELAY_CLI" flags --lines claude 2>/dev/null)"}); command claude "${f[@]}" "$@"; }
      codex() { local -a f; f=(${(f)"$("$RELAY_CLI" flags --lines codex 2>/dev/null)"}); command codex "${f[@]}" "$@"; }
      grok() { local -a f; f=(${(f)"$("$RELAY_CLI" flags --lines grok 2>/dev/null)"}); command grok "${f[@]}" "$@"; }
    fi

    # Run first so $? is still the command's exit status.
    precmd_functions=(__relay_precmd ${precmd_functions:#__relay_precmd})
    add-zsh-hook preexec __relay_preexec
    """#

    /// Writes the integration files into `directory` (created if needed)
    /// and returns the path of `relay.zsh`.
    @discardableResult
    public static func install(in directory: URL) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("relay.zsh")
        try write(zshenv + "\n", to: directory.appendingPathComponent(".zshenv"))
        try write(relayZsh + "\n", to: script)
        return script
    }

    private static func write(_ text: String, to url: URL) throws {
        let data = Data(text.utf8)
        if (try? Data(contentsOf: url)) == data { return }
        try data.write(to: url, options: .atomic)
    }

    static let scrubbedPrefixes = ["WARP_", "ITERM_", "KITTY_", "WEZTERM_", "GHOSTTY_", "VSCODE_",
                                   "ALACRITTY_", "RELAY_"]
    static let scrubbedKeys: Set<String> = ["TERM_SESSION_ID", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT",
                                            "ZDOTDIR"]

    /// The environment for a new shell. `base` is the app's environment.
    ///
    /// - Parameters:
    ///   - integrationDirectory: where `install(in:)` wrote the files, or nil
    ///     to start the shell without integration.
    public static func environment(
        base: [String: String],
        shell: String,
        integrationDirectory: URL?,
        loginPath: String?
    ) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Relay"
        env["TERM_PROGRAM_VERSION"] = RelayVersion.current
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        if let loginPath, !loginPath.isEmpty { env["PATH"] = loginPath }
        // Variables from a parent terminal (when Relay is started from
        // one) must not leak into Relay's shells.
        for key in env.keys where scrubbedPrefixes.contains(where: key.hasPrefix) || scrubbedKeys.contains(key) {
            env[key] = nil
        }
        if let original = base["ZDOTDIR"] { env["ZDOTDIR"] = original }
        if let integrationDirectory, URL(fileURLWithPath: shell).lastPathComponent == "zsh" {
            if let original = base["ZDOTDIR"] { env["RELAY_ORIG_ZDOTDIR"] = original }
            env["ZDOTDIR"] = integrationDirectory.path
            env["RELAY_SHELL_INTEGRATION"] = integrationDirectory.appendingPathComponent("relay.zsh").path
        }
        return env
    }
}

/// This process's own executable, absolute and with symlinks resolved.
/// (`CommandLine.arguments[0]` is just "relay" when run by name from PATH.)
public var executableURL: URL {
    (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
}

public enum RelayVersion {
    /// Used when no app bundle is around (tests, `swift run`).
    public static let fallback = "0.0.0"

    /// The version from Relay.app's Info.plist (stamped from VERSION by
    /// scripts/bundle.sh), for the app and for `relay` inside it.
    public static let current: String = {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String { return v }
        // The relay command lives in Relay.app/Contents/Helpers.
        let exe = executableURL
        let plist = exe.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        if let dict = NSDictionary(contentsOf: plist), let v = dict["CFBundleShortVersionString"] as? String { return v }
        return fallback
    }()
}
