# PRBar

A macOS menu bar app that shows your open GitHub pull requests, grouped by repository.
Click the icon, get a panel; click any row to open that PR in your browser — and if you
already have a tab open on that PR, it switches you to that tab instead of opening another.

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
The button in the panel's top-right cycles the appearance between matching your system,
always light, and always dark — independently of the rest of macOS. Your choice is
remembered.

It polls every 5 minutes, and again when you open the panel if the data is more than a
minute old.

## Starting at login

PRBar adds itself to Login Items the first time it runs, so the icon is always in the menu
bar and clicking it is all you ever need to do. It also remembers its position in the menu
bar between launches.

If you'd rather it didn't start automatically, remove it under System Settings → General →
Login Items. It won't add itself back — that's a one-time thing on first launch, not
something it re-checks.

## Jumping to an existing tab

Clicking a PR asks each browser you already have running whether it has a tab on that PR,
and switches to it if so. A tab parked on the Files or Commits view of the same PR counts as
a match; `/pull/12` correctly won't match `/pull/123`.

Safari and the Chromium browsers (Chrome, Brave, Edge, Arc, Vivaldi, Opera, Chromium) are
supported. Browsers that aren't running are never consulted, so nothing gets launched just
to be searched.

The first time you click a PR, macOS asks for permission to control your browser — that's
what makes tab lookup possible. Decline it and PRBar falls back to opening a new tab, which
is the old behaviour, so nothing breaks.

## Things you might want to change

Everything lives in `PRBar.swift`:

- **Which PRs show up** — the search string in `GitHubClient.query`. GitHub's search syntax
  works here, so adding `org:your-org` narrows it to one organization, and swapping
  `author:@me` for `review-requested:@me` shows PRs waiting on you instead.
- **Refresh rate** — `Config.refreshInterval` and `Config.staleAfter`.
- **Colours** — `Palette`, which is where the light and dark values for each status live.
- **Default appearance** — `AppearanceSetting`, which starts at "matching system".
- **Row contents** — `PRRow`. The GraphQL fragment already fetches more than it shows, so
  add fields there for things like mergeable state or comment counts.
- **Grouping** — `PRStore.repositories`.

## Known quirks

The refresh button sits in the window's drag region, so a click works but a click-and-drag
moves the panel instead of pressing the button.

Firefox has no AppleScript API for tabs, so PRs always open in a new tab there. Nothing to
be done about that from this end.

The app is signed ad-hoc, and its signature changes every time you rebuild, so macOS may
ask for browser permission again after a rebuild.

GitHub's search index lags actual repository state by a few seconds, so a PR you just
opened can take a moment to appear.

Reading the token from the Keychain shells out to `/usr/bin/security`, so macOS may ask for
permission the first time.

## License

MIT — see [LICENSE](LICENSE).
