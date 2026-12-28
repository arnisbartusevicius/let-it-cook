# Let It Cook

Keep your MacBook awake with the lid closed while coding agents work.

**Auto** allows sleep two minutes after work ends. Choose **End delay** to skip the countdown. Use **On** for a timer or quiet tasks, and **Off** for normal sleep.

## Install

[Download the latest DMG](https://github.com/arnisbartusevicius/let-it-cook/releases/latest) for macOS 14 or later. Open it, drag **Let It Cook** into **Applications**, then launch it. Look for the moon in the menu bar.

The app is ad hoc signed. If macOS blocks it, [review Apple’s guidance](https://support.apple.com/en-us/102445) or build from source.

Wait for **Staying awake** before closing the lid. Keep your Mac ventilated.

## Permissions

Administrator approval adds a per-user sudoers rule for toggling sleep and requesting immediate sleep. Before uninstalling, remove it in **Settings → General → Sleep Control** and disable any Claude hooks in **Auto Mode**. To recover if sleep stays disabled, run `sudo pmset -a disablesleep 0`.

Auto checks process arguments and session status locally. After ten quiet minutes, a Codex turn can stay active if the desktop app still lists the same unfinished turn or Codex still owns a matching command. For silent jobs with no verifiable signal, use **On** with a timer.

Auto also checks Claude Code session status, the current step in Antigravity and `agy`, and sustained CPU activity for other tools. Optional Claude Code hooks back up and edit `~/.claude/settings.json`.

## Build

With Swift 6 and the macOS SDK, run `swift test` and `Scripts/build-app.sh`. For a universal DMG and checksum in `dist/`, run `Scripts/release.sh`.
