# Mac status and agent usage

Click the CPU and memory numbers in SketchyBar. **Top CPU** names the busiest process at the last popup refresh. Click that row to open Activity Monitor. Process usage is per core. A process at 150% is using roughly one and a half cores. The compact CPU number combines all cores. The Mac can be mostly idle while one process shows 100%.

The daemon measures changes in CPU ticks. The standalone helper now uses the same counters during a short interval. If that helper is unavailable, the shell reads the interval row of iostat. Load average in the optional detail row measures demand over time. It can stay high while the CPU cools. Missing measurements are shown as dashes.

Open **Agents → Codex** for the account window. A label such as **7d 35% left** means there is about a third of the reported weekly allowance left. A session count is separate from this number. A price is shown only when supported by a recorded rate or measured charge. A missing price is unknown.

## Updating the meter on its own

The one-shot meter can run a separately built CLI without restarting the Dock, Barista Files, or Pocket Hub. From this repository, use the same package and a dedicated build folder.

    swift build --package-path native/BaristaAgent --scratch-path "$HOME/.cache/barista-sessions" -c release -j 2 --product barista-agent
    bash tests/test_agent_sessions_plugin.sh
    bash plugins/agents.sh refresh
    sketchybar --query agents.tool.codex

The plugin prefers the dedicated binary only when it is newer than the main agent. Explicit launcher and session-script settings still take priority. A normal agent upgrade supersedes the dedicated build. To return to the prior version, move the dedicated binary out of its release directory and run the last two commands. Follow the repository's separate disposable-account instructions before testing or replacing the full Files app.

## Native checks

Run the checks below from a Mac. They use disposable data, stub launchers or payload dumps. The scripts do not open an editor or launch a user session.

    bash tests/test_system_info_widget.sh
    bash tests/test_system_info_memory.sh
    bash tests/test_agent_sessions_plugin.sh
