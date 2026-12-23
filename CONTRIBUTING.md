# Contributing to Kvote

Bug reports and small pull requests are welcome. For a larger change, open an issue first.

## What Kvote is

Kvote shows how much is left of each quota and when it resets. That is all it does.

These are out of scope:

- advice on which account to use, or switching between accounts
- taking a saved reset, or changing anything on an account
- reading quotas directly from a provider. [CodexBar](https://github.com/steipete/CodexBar) does that, so a wrong or
  missing number usually belongs there. Run `codexbar usage --provider <id> --json` to check.
- sending data anywhere

## Before you open a pull request

The tests need Xcode. The command line tools alone do not have XCTest.

```bash
swift test
./build.sh --no-install
```

- Add a test for new logic.
- Write the text in the app in English through `T("…")`, and add the Norwegian text to
  `Resources/nb.lproj/Localizable.strings`. A test fails if one is missing. If you do not know Norwegian, say so in the
  pull request.
- Quota labels are saved in the history. A renamed label splits the chart of everyone who has the old one.
- Remove emails, tokens and account names from logs and screenshots.
