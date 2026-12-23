# Security

Please report security problems privately, not in a public issue:
[report a vulnerability](https://github.com/Bump521/Mold/security/advisories/new).

Include the Mold version, your macOS version, and a file or steps that show the problem. Fixes go into the latest release only.

## Good to know

- Mold isn't sandboxed, because it runs system tools and FFmpeg on the files you pick.
- Releases are signed with Mold's own certificate, not notarized by Apple. Each release has a SHA-256 checksum. To check your download, run `shasum -a 256 ~/Downloads/Mold.dmg` and compare.
