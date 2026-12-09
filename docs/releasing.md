# Releasing Blurt

Pushing a version tag such as `v1.2` to GitHub runs
[`.github/workflows/release.yml`](../.github/workflows/release.yml). It builds the
Release on a macOS runner, signs it with Developer ID, notarizes and staples the
DMG, and attaches `Blurt-<version>.dmg` and its `.sha256` to a GitHub Release.

The workflow runs [`scripts/release.sh`](../scripts/release.sh), the same script
used for local releases, so a local `bash scripts/release.sh` and the CI build
produce the same thing.

## One-time setup: repository secrets

The workflow needs six secrets (GitHub → the repository → **Settings → Secrets and
variables → Actions → New repository secret**). Create and paste them yourself;
they never need to pass through anyone else.

| Secret | What it is |
| --- | --- |
| `APPLE_TEAM_ID` | Your 10-character Apple Developer team ID |
| `DEVELOPER_ID_P12_BASE64` | The Developer ID Application certificate **with its private key**, exported as `.p12`, base64-encoded |
| `DEVELOPER_ID_P12_PASSWORD` | The password you chose when exporting the `.p12` |
| `NOTARY_KEY_P8_BASE64` | An App Store Connect API key (`AuthKey_XXXX.p8`), base64-encoded |
| `NOTARY_KEY_ID` | That key's Key ID |
| `NOTARY_ISSUER_ID` | The Issuer ID shown above the keys list |

**Certificate.** In Keychain Access, open *My Certificates*, expand
"Developer ID Application: …", select the certificate and its private key, and
choose *Export 2 items…* → `.p12` with a strong password. Then:

```sh
base64 -i developer-id.p12 | pbcopy   # paste as DEVELOPER_ID_P12_BASE64
rm developer-id.p12
```

**Notary API key.** In App Store Connect → *Users and Access → Integrations → App
Store Connect API → Team Keys*, generate a key with the **Developer** role and
download it (it can be downloaded only once). Then:

```sh
base64 -i AuthKey_XXXXXXXXXX.p8 | pbcopy   # paste as NOTARY_KEY_P8_BASE64
```

Keep the `.p8` somewhere safe or delete it; you can always revoke the key and
create a new one.

The signed app shows the team ID in its signature, as every Developer ID app does.

## Publishing a version

1. Bump and tag locally: `bash scripts/release.sh 1.2` (or edit
   `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` and commit). The tag name must
   be `v` + `MARKETING_VERSION`; the workflow refuses a mismatch.
2. Push the commit and the tag. The workflow starts on the tag push and takes
   roughly 15–30 minutes, most of it the build and notarization.
3. The release appears under *Releases* with generated notes. A tag with a
   suffix (`v1.3-beta1`) becomes a pre-release.

To rebuild an existing tag (after fixing a secret, say), run the workflow by hand
from the *Actions* tab and enter the tag. It replaces the release's files.

If notarization is rejected, the run keeps `notary-result.json` and
`notary-log.json` as an artifact named `notary-log`.
