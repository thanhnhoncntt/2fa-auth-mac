# Local API setup

**English** · Tiếng Việt below

The local API lets a test tool on the same Mac read the **current code** of accounts you choose, for end-to-end tests
that sign in with 2FA. It is off by default, listens on `127.0.0.1` only and never returns a key.

## 1. Turn it on

1. Install 2FA Auth 0.4 or later. When you update, quit the old app first, then replace it.
2. Open ⚙ Settings (⌘,) and turn on **Local API (for test tools)**.
   - The first time, the app writes a random token to `~/.config/2fa-auth/api-token`. The folder gets mode `0700` and the file `0600`.
   - Later launches reuse the same token.
3. Right-click a **test** account → Edit → tick **Allow local API** → Save. Do this only for accounts a test tool should use.
   Accounts without the tick stay invisible to the API.

Tip: give API accounts a clear name prefix (for example `test-` or `stg-`), so a client can refuse anything else.

## 2. Check it

```sh
lsof -nP -iTCP:47321 -sTCP:LISTEN          # should show TwoFAAuth on 127.0.0.1:47321
TOKEN=$(cat ~/.config/2fa-auth/api-token)
curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:47321/v1/accounts
curl -s -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:47321/v1/code?account=test-admin"
```

## 3. Endpoints

All requests are `GET` and need the header `Authorization: Bearer <token>`.

| Endpoint | Answer |
|---|---|
| `GET /v1/accounts` | `{"accounts":[{"account":"test-admin","digits":6,"issuer":"Example","period":30}]}`. Lists only allowed accounts and never includes a code |
| `GET /v1/code?account=<name>` | `{"account":"test-admin","code":"123456","expiresIn":17}` |

- `account` must equal the name shown in the list: the account name, or the service name when there is no account name. The match is exact.
- URL-encode the name. A bare `+` is read as a space, so send it as `%2B`.
- `expiresIn` is the number of seconds left for this code. If only a few seconds are left, wait for the next code before you type it.

| Status | Meaning |
|---|---|
| 400 | `account` missing, empty, repeated or badly encoded |
| 401 | Token missing or wrong |
| 403 | A browser request (it has an `Origin` header), or a `Host` other than `127.0.0.1:47321` / `localhost:47321` |
| 404 | Unknown name, or the account does not have **Allow local API** |
| 405 | Any method except `GET` |
| 409 | Two allowed accounts have the same name: rename one |
| 413 | The request head is larger than 8 KB |
| 423 | The Touch ID lock is on and the app is locked. Unlock the app and retry |

## 4. Client example (Node 18+)

```js
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';

const token = readFileSync(`${homedir()}/.config/2fa-auth/api-token`, 'utf8').trim();
async function code(name) {
  const r = await fetch(`http://127.0.0.1:47321/v1/code?account=${encodeURIComponent(name)}`,
    { headers: { authorization: `Bearer ${token}` } });
  if (!r.ok) throw new Error(`2FA Auth API ${r.status}`);
  let b = await r.json();
  if (b.expiresIn < 5) {                                  // too close to expiry: take the next code
    await new Promise((s) => setTimeout(s, (b.expiresIn + 1) * 1000));
    b = await (await fetch(r.url, { headers: { authorization: `Bearer ${token}` } })).json();
  }
  return b.code;                                         // type it; never log or print it
}
```

## Troubleshooting

| You see | Fix |
|---|---|
| Connection refused | The app is not running, or the API is off. With `localhost`, the client may have tried IPv6 (`::1`) first: use `127.0.0.1` |
| The toggle turns itself off and a message says the port is in use | Another program holds port 47321. Quit it, then turn the API on again |
| 401 after you reinstalled or moved the token | Read the token file again. To get a new token, delete the file, then turn the API off and on |
| 423 during an unattended run | The Touch ID lock locks the app after launch and after 5 minutes away. Unlock it before the run, or turn the lock off on a test machine |
| An account restored from a backup is missing from `/v1/accounts` | Backups and imports bring accounts back with the API off. Tick **Allow local API** again |

## Security

- The API listens on `127.0.0.1` only, never on the network. It refuses browser requests and foreign `Host` headers (DNS rebinding).
- It returns codes only, never a key.
- The log (Console, subsystem `local.twofa-auth`) holds method, path, account name and status. It never holds a code or the token.
- Any program running as your macOS user can read the token file, and with it the codes of the allowed accounts.
  Allow only test accounts, and turn the API off when you don't need it.

---

## Tiếng Việt (tóm tắt)

1. Cài 2FA Auth 0.4 trở lên. ⚙ Thiết lập → bật **API cục bộ (cho công cụ test)**. App tạo token ở `~/.config/2fa-auth/api-token` (quyền `0600`).
2. Chuột phải vào tài khoản **test** → Sửa → tick **Cho phép API cục bộ** → Lưu. Chỉ tick tài khoản dùng để test.
3. Kiểm tra: `curl -s -H "Authorization: Bearer $(cat ~/.config/2fa-auth/api-token)" http://127.0.0.1:47321/v1/accounts`.
4. Lấy code: `GET /v1/code?account=<tên>`. Tên phải mã hoá URL và khớp chính xác với tên hiển thị trong danh sách.
5. Một số lỗi hay gặp:
   - `423`: app đang khoá Touch ID, cần mở khoá.
   - `404`: tài khoản chưa được tick, hoặc sai tên.
   - Không kết nối được: app chưa chạy hoặc API đang tắt. Dùng `127.0.0.1`, không dùng `localhost`.
6. API chỉ nghe trên máy này, không bao giờ trả key. Mọi chương trình chạy dưới user của bạn đều đọc được token, nên chỉ cho phép tài khoản test.
