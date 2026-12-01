import ArgumentParser
import Foundation

struct CompletionCommand: ParsableCommand, CLIRunnable {
    static let configuration = CommandConfiguration(
        commandName: "completion",
        abstract: "Print a shell completion script.",
        discussion: """
        zsh:  lightdb completion zsh > "${fpath[1]}/_lightdb"
        bash: lightdb completion bash > /usr/local/etc/bash_completion.d/lightdb
        fish: lightdb completion fish > ~/.config/fish/completions/lightdb.fish
        """
    )

    @Argument(help: ArgumentHelp("bash, zsh or fish.", valueName: "shell"))
    var shell: CLIShell

    func run(in session: CLISession) async throws {
        let script = TableProCommand.completionScript(for: shell.completionShell)
        session.console.out(script.hasSuffix("\n") ? script : script + "\n")
    }
}
