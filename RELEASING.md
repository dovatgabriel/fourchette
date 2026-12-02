# Releasing Fourchette

How to ship a new version: a notarized `Fourchette.dmg` attached to a GitHub release, which the README's
**Download** link (`releases/latest/download/Fourchette.dmg`) always points to. The app checks that release at
launch and shows **Update x.y.z** in its top bar when it's newer than itself.

The **Release** workflow (`.github/workflows/release.yml`) builds it on GitHub's macOS runners: test, universal
build, Developer ID signature, notarization, staple, then the GitHub release with notes generated from the commits.

## TL;DR

```sh
git switch main && git pull
scripts/release.sh 0.2.0      # tags HEAD as v0.2.0 and pushes it; the workflow does the rest
gh run watch                  # optional: follow the build
scripts/bump-cask.sh 0.2.0    # once the release is published: PR pointing the Homebrew cask at it
```

Or from GitHub: **Actions → Release → Run workflow**, pick `main`, type `0.2.0`. The workflow tags the commit itself.

Then download the DMG from the README link and open it once to check.

## One-time setup: the `release` environment

The secrets live in the `release` environment (**Settings → Environments → release**), not at the repository
level: a workflow only gets them from `main` or a `v*` tag, after Gabriel approves the run. `main` needs a reviewed
pull request and `.github/` is owned by Gabriel (CODEOWNERS). Anyone with write access can still push a `v*` tag on
any commit (a tag ruleset would also block the workflow's own tag on manual runs), so approve only runs you started,
on `main` or a tag you made.

The workflow refuses to publish an unsigned DMG, so these secrets must exist
(`gh secret set NAME --env release`):

| Secret | What |
| --- | --- |
| `DEVELOPER_ID_P12_BASE64` | The Developer ID Application certificate with its private key, exported as .p12, then `base64 -i id.p12 \| pbcopy` |
| `DEVELOPER_ID_P12_PASSWORD` | The password chosen when exporting the .p12 |
| `NOTARY_API_KEY_BASE64` | An App Store Connect API key (appstoreconnect.apple.com → Users and Access → Integrations → Team Keys, role Developer), `base64 -i AuthKey_XXXX.p8 \| pbcopy` |
| `NOTARY_API_KEY_ID` | That key's ID |
| `NOTARY_API_ISSUER_ID` | The Issuer ID shown above the key list |

Export the .p12 from Keychain Access (My Certificates → the Developer ID identity → Export), or with
`security export -k login.keychain-db -t identities -f pkcs12 -o id.p12`. Delete the .p12 and .p8 once the secrets
are set. A leaked API key is revoked from the same page, without touching the Apple ID.

## One-time setup for local builds (already done on Gabriel's Mac)

Only needed to build a notarized DMG on a Mac, when GitHub is down or to debug the workflow.

| What | Check | How to set it up |
| --- | --- | --- |
| Developer ID Application certificate (team `3QRRJY4K9G`) | `security find-identity -v -p codesigning` lists `Developer ID Application: Gabriel Dovat (3QRRJY4K9G)` | developer.apple.com → Certificates → **+** → Developer ID Application, with a CSR. See *Renewing the certificate*. |
| Notarization credentials, keychain profile `fourchette` | `xcrun notarytool history --keychain-profile fourchette` | `xcrun notarytool store-credentials fourchette --apple-id <apple-id-email> --team-id 3QRRJY4K9G --password <app-specific-password>`. The app-specific password comes from account.apple.com → Sign-In and Security. |
| GitHub CLI logged in as `dovatgabriel` | `gh auth status` | `gh auth login` |
| `origin` remote | `git remote -v` shows `git@github.com:dovatgabriel/fourchette.git` | `git remote add origin git@github.com:dovatgabriel/fourchette.git` |
| Xcode 16+ / Swift 6 toolchain | `swift --version` | App Store or developer.apple.com/download |

## Releasing a version, step by step

### 1. Pick the version number

[Semantic versioning](https://semver.org): `MAJOR.MINOR.PATCH`.

- **Patch** (`0.1.0 → 0.1.1`): bug fixes only.
- **Minor** (`0.1.1 → 0.2.0`): new features. Most releases.
- **Major** (`0.x → 1.0.0`): when it's ready for everyone, or a breaking change.

The version isn't stored in the code. The release script passes it to the build, which writes it into
`Info.plist` (`CFBundleShortVersionString`) and the DMG volume name, then tags the commit `v<version>`.

### 2. Get `main` ready

```sh
git switch main
git pull
git status            # must be clean: the script refuses otherwise
swift test            # all green
```

Optionally try the exact build you're about to ship:

```sh
scripts/bundle.sh && open build/Fourchette.app
```

### 3. Run the release

```sh
scripts/release.sh 0.2.0
```

The script checks the version format and that the working tree is clean, then tags `v0.2.0` and pushes it.
The **Release** workflow then, in order (`make-dmg.sh` → `bundle.sh`):

1. Runs the tests.
2. Builds a release **universal binary** (Apple silicon + Intel).
3. Assembles `build/Fourchette.app` (Info.plist with the version, icon, Cascadia Code).
4. Signs the app with the Developer ID certificate and the **hardened runtime**.
5. Wraps it in `build/Fourchette.dmg` (app + Applications shortcut) and signs the DMG.
6. Sends the DMG to Apple's **notary service** and waits. Usually 2–10 minutes, sometimes longer.
7. **Staples** the notarization ticket to the DMG, so it opens even offline.
8. Verifies the staple; stops here if the DMG wouldn't pass Gatekeeper.
9. Creates the GitHub release `Fourchette 0.2.0` with `Fourchette.dmg` attached and notes generated from the commits.

If the workflow fails, nothing is published: fix it, delete the tag (`git push origin --delete v0.2.0 && git tag -d v0.2.0`)
and release again.

From that moment the README's **Download** link serves the new DMG.

### 4. Update the Homebrew cask

`Casks/fourchette.rb` (this repository is its own tap) names the version and the DMG's sha256, so Homebrew users
only see the release once it points at it. When the release is published:

```sh
scripts/bump-cask.sh 0.2.0
```

It downloads the DMG, computes its sha256, and opens a pull request on a `chore/cask-0.2.0` branch. Merge it and
`brew upgrade` picks the new version up.

### 5. Check it like a user would

1. Open the README on GitHub and click **Download for macOS**.
2. Open the DMG, drag Fourchette onto Applications, launch it. No Gatekeeper warning should appear.
3. Optional checks in a terminal:

   ```sh
   spctl --assess --type open --context context:primary-signature -v ~/Downloads/Fourchette.dmg
   # → accepted, source=Notarized Developer ID
   spctl --assess -v /Applications/Fourchette.app
   # → accepted, source=Notarized Developer ID
   ```

4. Edit the release notes on GitHub if the generated list needs a human summary:
   `gh release edit v0.2.0 --notes-file notes.md`, or the web UI.

## When something goes wrong

### Notarization is `Invalid`

The workflow stops before publishing; its log shows the submission id. Get Apple's report from a Mac with the
local setup:

```sh
xcrun notarytool history --keychain-profile fourchette        # find the submission id
xcrun notarytool log <submission-id> --keychain-profile fourchette
```

Common causes: a binary without the hardened runtime or without a secure timestamp (both set by
`bundle.sh`), or an unsigned nested binary. Fix it, commit, delete the tag and release the same version again.

### Notarization takes forever

The submission keeps going on Apple's side even if you stop the script. Check it later with
`xcrun notarytool info <submission-id> --keychain-profile fourchette`. Once it's `Accepted`, either rerun the
release, or staple and publish by hand:

```sh
xcrun stapler staple build/Fourchette.dmg
xcrun stapler validate build/Fourchette.dmg
git tag -a v0.2.0 -m "Fourchette 0.2.0" && git push origin HEAD v0.2.0
gh release create v0.2.0 build/Fourchette.dmg --title "Fourchette 0.2.0" --generate-notes
```

### A submission is stuck, but an earlier one of the same app was accepted

This happened for 0.1.0: the DMG was built twice, the first submission was accepted and the second hung. The
build is reproducible, so the app inside is the same and the accepted ticket covers it. Check that the app's
`CDHash` is listed in the accepted ticket:

```sh
xcrun notarytool log <accepted-submission-id> --keychain-profile fourchette   # ticketContents → cdhash
codesign -dvvv build/Fourchette.app 2>&1 | grep '^CDHash='
```

If it matches, staple the app and wrap it in a fresh, unsigned DMG. An unsigned DMG isn't checked by
Gatekeeper; the stapled app is checked at first launch and passes.

```sh
xcrun stapler staple build/Fourchette.app
spctl --assess --type execute -vv build/Fourchette.app      # → source=Notarized Developer ID
staging=$(mktemp -d); cp -R build/Fourchette.app "$staging/"; ln -s /Applications "$staging/Applications"
rm -f build/Fourchette.dmg
hdiutil create -volname "Fourchette 0.2.0" -srcfolder "$staging" -fs HFS+ -format UDZO build/Fourchette.dmg
```

Then tag, push and `gh release create` by hand, as in *Notarization takes forever*.

### "working tree not clean"

Commit or stash your changes. `build/` is ignored, so build output never blocks a release.

### The tag was pushed but `gh release create` failed

Don't rerun the whole script: the tag already exists. Just create the release:

```sh
gh release create v0.2.0 build/Fourchette.dmg --title "Fourchette 0.2.0" --generate-notes
```

### Replace the DMG of an existing release

For example after rebuilding a broken DMG for the same version:

```sh
gh release upload v0.2.0 build/Fourchette.dmg --clobber
```

The asset must keep the name `Fourchette.dmg`, or the README link breaks.

### Withdraw a release

```sh
gh release delete v0.2.0 --yes
git push origin --delete v0.2.0
git tag -d v0.2.0
```

The README link then falls back to the previous release.

### `errSecInternalComponent` or a keychain prompt during signing

The login keychain is locked, or codesign isn't allowed to use the key. Unlock it
(`security unlock-keychain ~/Library/Keychains/login.keychain-db`) and click **Always Allow** if prompted.

## Renewing the certificate

The Developer ID Application certificate expires on **2027-12-18**. Apps signed and notarized before that keep
working after it expires. You only need a new certificate to ship new versions.

1. Create a CSR:
   `openssl req -new -newkey rsa:2048 -nodes -keyout developer-id.key -out developer-id.csr -subj "/CN=Gabriel Dovat/C=CH"`
2. developer.apple.com/account/resources/certificates/add → **Developer ID Application** → G2 Sub-CA → upload
   the CSR → download `developerID_application.cer`.
3. Import key and certificate into the login keychain. The macOS keychain can't read OpenSSL 3+ default
   PKCS#12 encryption, so force the legacy algorithms:

   ```sh
   openssl x509 -inform der -in developerID_application.cer -out cert.pem
   openssl pkcs12 -export -inkey developer-id.key -in cert.pem -out id.p12 -passout pass:tmp \
     -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1
   security import id.p12 -k ~/Library/Keychains/login.keychain-db -P tmp -T /usr/bin/codesign
   security find-identity -v -p codesigning     # the new identity must be listed
   rm developer-id.key id.p12 cert.pem developer-id.csr
   ```

4. If several Developer ID identities are valid at once, pick one explicitly:
   `SIGN_IDENTITY="Developer ID Application: Gabriel Dovat (3QRRJY4K9G)" VERSION=0.3.0 scripts/make-dmg.sh`. On GitHub, re-export the new identity and update the `DEVELOPER_ID_P12_*` secrets.

## Building without releasing

| Command | Result |
| --- | --- |
| `scripts/bundle.sh` | `build/Fourchette.app`, signed (Developer ID if available, else ad-hoc) |
| `VERSION=0.2.0 scripts/make-dmg.sh` | `build/Fourchette.dmg`, signed, notarized and stapled when credentials exist. Nothing is published. |
| `scripts/release.sh 0.2.0` | Tag and push; the Release workflow builds and publishes |
| `scripts/bump-cask.sh 0.2.0` | Pull request pointing the Homebrew cask at the published 0.2.0 |
