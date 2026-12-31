# Releasing BloodFlow

The newest release on GitHub is the only source of truth. The website and the installed apps read one file from it,
`release.json`, and nothing else has to be changed or deployed for a new version.

## Make a release

On the Mac that has the release key and the signing certificate, with `gh` signed in:

1. Set the version in `package.blood` and in `src/update/trust.blood`.
2. Write `docs/releases/<version>.md`: what is new, and what was not tried.
3. Commit and push.
4. `packaging/release/release.sh`

The script opens a draft release, has GitHub build and test the Windows files, meanwhile tests, builds and signs the Mac app
here, signs `release.json` and publishes everything at once. Until then nobody sees anything. If a step fails, fix it and
run the script again. `--draft` stops before publishing. `--mac-only` leaves Windows at the version it has.

Releases say "(alpha)" in their title. They are not marked as GitHub pre-releases, because the address the apps and the
website read, `releases/latest`, leaves pre-releases out.

A bad release: publish a fixed, higher version. The apps refuse to go back to a lower one.

## How the apps update

- 30 seconds after the start and every 12 hours they load `release.json`. The address is `FEED` in `src/update/trust.blood`.
- The file holds the release data as text and a signature over that text (ECDSA P-256, SHA-256). The app knows the public
  key (`KEYS`). A wrong signature, another product, or a version that is not higher ends it there.
- The download must have exactly the size and SHA-256 of the signed data. On the Mac the new app must also meet the
  designated requirement of the running one, so it comes from the same certificate, and macOS keeps its permissions.
- It is installed when nobody touched the computer for five minutes, the window is closed, and no dictation or meeting runs. The old app is kept until the
  new one is in place. After three failed tries the version is left alone until the next one.
- `packaging/release/update_test.py build`, then `run`, does all this for real with a separate test app, a separate data
  folder, a key made for the test and a server on this computer.

## The release key

It is in the login keychain under the name **BloodFlow release key**, only on the Mac that made it, and never in the
repository. Whoever has it can sign updates that every installed app accepts. If it is lost, installed apps take no more
updates, and everybody has to install the next version by hand.

**Keep a copy:** open Keychain Access, search for "BloodFlow release key", open it, tick "Show password", and copy the text
into a password manager as a secure note. Never into a file, chat or mail.

**Put it back** on another Mac: in Keychain Access choose File > New Password Item. Keychain Item Name:
`BloodFlow release key`. Account Name: `bloodflow`. Password: the text. `packaging/release/key.sh public` must then print the
key that is in `src/update/trust.blood`.

**Change it:** add the new public key to `KEYS`, and publish that version signed with the old key. Once people have it,
sign with the new one, and later remove the old one. `site/src/config.js` holds the same list; `npm test` there compares them.

## The Mac certificate

`packaging/mac/sign.sh` signs with an Apple Development certificate or with `BLOODFLOW_SIGN_IDENTITY`. Installed apps only
take updates that meet their own designated requirement, so `release.sh` stops when that changes. To move to a Developer ID
certificate, `release.json` can carry `signer_changes`: see `src/update/feed.blood`. macOS will ask for the permissions once more.

## The website

`site/` is one page on Cloudflare. It needs a deployment only when the page itself changes:

    cd site
    npm ci
    npm test
    npm run deploy

A small Worker, `bloodflow-site`, serves the page and fills in the newest release after checking its signature. The public
address belongs to the Pages project `bloodflow-app`, which only passes requests on (`site/pages/_worker.js`). To see the page
with made-up release data, set `TEST_FEED` and `TEST_KEY` for `npm run dev`.
