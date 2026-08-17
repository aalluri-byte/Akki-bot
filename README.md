# PRBar

A macOS menu bar app that shows your open GitHub pull requests, grouped by repository.
Click the icon, get a panel; click any row to open that PR in your browser.

The menu bar badge is the number of PRs you have open. The panel is resizable — drag any
edge — and remembers the size you chose.

One Swift file, no dependencies, no Xcode project. Requires **macOS 13 or later**.

## Install

You need the Xcode command line tools. If you don't have them:

```bash
xcode-select --install
```

Then:

```bash
git clone https://github.com/aalluri-byte/Akki-bot.git
cd Akki-bot
chmod +x build.sh
./build.sh --install
```

That compiles a universal binary (Apple Silicon and Intel), wraps it in an app bundle,
installs it to `/Applications`, and launches it. Look for the pull request icon in your
menu bar.

Drop the `--install` to build into `./build/` without touching `/Applications`.

Because you're building it yourself, macOS doesn't quarantine it and there's no Gatekeeper
warning to click through. Re-running `./build.sh --install` quits the running copy before
replacing it, so your changes actually take effect.

## Give it a token

PRBar looks for a GitHub token in three places, in this order:

1. The `PRBAR_GITHUB_TOKEN` environment variable
2. Your login Keychain, under the service name `prbar-github-token`
3. The GitHub CLI's token, if `gh` is installed and you're signed in

**If you already use `gh`, there's nothing to do.** Run `gh auth login` if you haven't, and
PRBar picks that token up.

**Otherwise, store one in the Keychain.** Create a token at
<https://github.com/settings/tokens> with the `repo` scope. Classic tokens are simplest;
fine-grained tokens need "Pull requests: read" and "Metadata: read" on every repository you
care about. Then run:

```bash
security add-generic-password -a "$USER" -s prbar-github-token -w
```

It prompts for the value, so your token never lands in your shell history. Paste it there,
then click refresh in the panel. To replace it later, add `-U` to that same command.

If your organization uses SAML SSO, you'll also need to authorize the token for that org on
the token settings page, or GitHub will return an empty list rather than an error.

## Reading the panel

PRs are grouped under repository subheadings, most recently updated repository first. Each
row has a coloured rail on the left and a matching status line:

| Colour | Means |
|---|---|
| Sage green | Approved, ready to merge |
| Terracotta | Checks failing, or changes requested |
| Ochre | Checks still running |
| Periwinkle | Waiting on review |
| Slate grey | Draft |

Every colour is defined separately for light and dark mode, so it stays legible in both.

It polls every 5 minutes, and again when you open the panel if the data is more than a
minute old.

## Start it at login

System Settings → General → Login Items → **+** → pick PRBar. Or:

```bash
osascript -e 'tell application "System Events" to make login item at end \
  with properties {path:"/Applications/PRBar.app", hidden:true}'
```

## Things you might want to change

Everything lives in `PRBar.swift`:

- **Which PRs show up** — the search string in `GitHubClient.query`. GitHub's search syntax
  works here, so adding `org:your-org` narrows it to one organization, and swapping
  `author:@me` for `review-requested:@me` shows PRs waiting on you instead.
- **Refresh rate** — `Config.refreshInterval` and `Config.staleAfter`.
- **Colours** — `Palette`, which is where the light and dark values for each status live.
- **Row contents** — `PRRow`. The GraphQL fragment already fetches more than it shows, so
  add fields there for things like mergeable state or comment counts.
- **Grouping** — `PRStore.repositories`.

## Known quirks

The refresh button sits in the window's drag region, so a click works but a click-and-drag
moves the panel instead of pressing the button.

GitHub's search index lags actual repository state by a few seconds, so a PR you just
opened can take a moment to appear.

Reading the token from the Keychain shells out to `/usr/bin/security`, so macOS may ask for
permission the first time.

## License

MIT — see [LICENSE](LICENSE).
