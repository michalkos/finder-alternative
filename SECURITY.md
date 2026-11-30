# Security policy

## Reporting a vulnerability

Please don't open a public issue for security problems. Report them privately through
[GitHub's private vulnerability reporting](https://github.com/michalkos/finder-alternative/security/advisories/new)
(*Security → Report a vulnerability*). Include the FinderAlt version, your macOS version and steps to
reproduce.

You'll get a reply within a week. Fixes ship in a new release and reach installed copies through the
in-app updater (Sparkle).

## Supported versions

Only the latest release gets security fixes.

## Scope

Of particular interest: anything that lets an update, a file or a folder run code or bypass macOS
protections, problems in the update chain (appcast, EdDSA signatures, Developer ID signing,
notarization), and file operations that can touch items the user didn't select.
