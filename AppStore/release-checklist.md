# Release checklist (1.0.0)

Steps that need the owner's Apple account are marked **[owner]**; everything else can be run from this repo.

## Before archiving
- [ ] Decide the app name; if it changes, update `App/*/InfoPlist.strings`, `INFOPLIST_KEY_CFBundleDisplayName` in `project.yml`, `AppStore/listing.md` and the site. The bundle ID `money.bsv.vault` stays.
- [ ] `MARKETING_VERSION` is `1.0.0`; raise `CURRENT_PROJECT_VERSION` (build number) for every upload.
- [ ] `scripts/build-kernel.sh` (Go tests, then `Frameworks/Kernel.xcframework`).
- [ ] `scripts/check-offline.sh`: no network code in the cold wallet or kernel.
- [ ] Unit tests: `xcodebuild test -project BSVVault.xcodeproj -scheme Vault -destination 'platform=iOS Simulator,name=iPhone 17'`.
- [ ] `scripts/check-listing.py`: listing copy within App Store limits.
- [ ] On a real device in Release: create a cold wallet with Airplane Mode on, check that turning Wi-Fi on locks it, import the account on a second device, sign and broadcast a small transaction.

## Archive and upload
```bash
xcodegen generate
xcodebuild -project BSVVault.xcodeproj -scheme Vault -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/Vault.xcarchive archive
```
- [ ] **[owner]** Xcode → Organizer → the archive → Distribute App → App Store Connect → Upload (signs with team 7P836S9V56).
- [ ] Release builds do not define `TESTNET`: the network picker, the debug paste field and the network-guard bypass are compiled out. Check the archive's app has no "Paste UR text" field.

## App Store Connect **[owner]**
- [ ] Create the app record: bundle ID `money.bsv.vault`, primary language Simplified Chinese (or English), SKU of your choice.
- [ ] Listing text from `AppStore/listing.md` for zh-Hans and en-US; screenshots from `AppStore/screenshots/`.
- [ ] URLs: support https://bsv.money/support/, privacy https://bsv.money/privacy/, marketing https://bsv.money/. These pages go live when `polish/release-prep` is merged into `main`.
- [ ] App Privacy: Data Not Collected.
- [ ] Export compliance: uses encryption, exempt only (see the end of `AppStore/review-notes.md`); `ITSAppUsesNonExemptEncryption = NO` means the question is not asked per build.
- [ ] Age rating questionnaire: all "None" → 4+.
- [ ] App Review Information: notes from `AppStore/review-notes.md`, no sign-in required, contact details.
- [ ] Submit, with manual release so the site and listing go public together.

## After approval
- [ ] Tag the release: `git tag v1.0.0 && git push origin v1.0.0`.
- [ ] Add the App Store link to the site (`site/index.html`, `site/en/index.html`).
