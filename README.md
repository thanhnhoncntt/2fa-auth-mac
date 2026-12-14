# 2FA Auth for macOS

**English** · [Tiếng Việt](README.vi.md)

A small Mac app for 2FA codes that scans QR codes from **anywhere on screen**: any Chrome profile, Safari, a chat
app, an image. Keys stay in your Keychain, offline.

<p>
  <img src="docs/screenshots/list.png" width="260" alt="Account list">
  <img src="docs/screenshots/add.png" width="260" alt="Add an account">
</p>

## Install

1. Download **2FA-Auth-0.4.zip** from [Releases](https://github.com/thanhnhoncntt/2fa-auth-mac/releases/latest)
   (macOS 14+, Apple Silicon and Intel) and drag **2FA Auth.app** into **Applications**.
2. The app is not notarized, so the first launch is blocked: click **Done**, then
   **System Settings → Privacy & Security → Open Anyway**. Once only.
   Or: `xattr -dr com.apple.quarantine "/Applications/2FA Auth.app"`
3. On the first QR scan, allow **Screen Recording**.

## Use

- **⌥⇧A** shows or hides the window; **⌥⇧Q** scans a QR code (drag a box around it, `Esc` cancels).
- Click a row to copy its code, or type to search and press **Enter**. The clipboard is cleared after 30 seconds.
- **Profiles** (⚙ Settings → Profiles): separate account lists, like Chrome profiles. Switch with the menu at the
  top or ⌘1, ⌘2…; the menu only shows once you have a second profile.
- Right-click a row to edit or delete; right-click the menu bar icon for a quick menu.
- **Moving from another app?** ⚙ Settings → **Import from File…** reads exports of the Authenticator Chrome extension,
  Aegis, 2FAS, andOTP, Bitwarden, Ente Auth and otpauth:// lists. For Google Authenticator, scan its export QR codes.
- ⚙ Settings also has the password-protected backup of 2FA Auth itself (every profile or only some; restore picks
  which profiles come back and where, and never deletes anything), language, Touch ID lock and open at login.

## Local API (for test tools)

Off by default. It lets a test tool on this Mac read the current code of accounts you choose, for example for
end-to-end tests that sign in with 2FA.

1. ⚙ Settings → **Local API (for test tools)**. The first time, the app writes a random token to
   `~/.config/2fa-auth/api-token` (folder `0700`, file `0600`) and reuses it afterwards.
2. Right-click an account → Edit → tick **Allow local API**. Other accounts stay invisible to the API.

```sh
TOKEN=$(cat ~/.config/2fa-auth/api-token)
curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:47321/v1/accounts
# {"accounts":[{"account":"qa@example.com","digits":6,"issuer":"Example","period":30}]}
curl -s -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:47321/v1/code?account=qa%40example.com"
# {"account":"qa@example.com","code":"123456","expiresIn":17}
```

- Use `http://127.0.0.1:47321`. The API does not listen on IPv6, so `localhost` can fail in clients that try `::1`
  first.
- `account` is the name shown in the list (the account name, or the service name when there is none), matched
  exactly and decoded like a form: send `+` in a name as `%2B` (a bare `+` means a space).
- Answers: `401` wrong or missing token, `403` a browser request (`Origin` header) or a `Host` other than
  `127.0.0.1:47321` / `localhost:47321`, `404` unknown or not allowed, `409` two allowed accounts with that name,
  `423` the Touch ID lock is on and the app is locked, `405` anything but `GET`.
- Security: it listens on `127.0.0.1` only, never on the network. It never returns a key, only the current code.
  The log (Console, subsystem `local.twofa-auth`) holds method, path, account name and status, never the code or the
  token. Anyone who can read the token file can read the codes of the allowed accounts: allow only test accounts.
  To change the token, delete the file and turn the API off and on.

Full setup guide, client example and troubleshooting: [docs/local-api.md](docs/local-api.md).

## Build

```sh
swift test
./scripts/build-app.sh --install   # build and install to ~/Applications
./scripts/build-app.sh --release   # dist/2FA-Auth-<version>.zip for Releases
```

## License

[MIT](LICENSE)
