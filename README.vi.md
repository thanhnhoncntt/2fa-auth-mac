# 2FA Auth cho macOS

[English](README.md) · **Tiếng Việt**

App Mac nhỏ tạo mã 2FA, quét được mã QR ở **bất kỳ đâu trên màn hình**: mọi profile Chrome, Safari, app chat, ảnh.
Khóa nằm trong Keychain của máy, không lên mạng.

<p>
  <img src="docs/screenshots/list-vi.png" width="260" alt="Danh sách tài khoản">
  <img src="docs/screenshots/add-vi.png" width="260" alt="Thêm tài khoản">
</p>

## Cài đặt

1. Tải **2FA-Auth-0.4.zip** ở [Releases](https://github.com/thanhnhoncntt/2fa-auth-mac/releases/latest)
   (macOS 14+, chip Apple và Intel), kéo **2FA Auth.app** vào **Applications**.
2. App chưa được Apple công chứng nên lần đầu bị chặn: bấm **Xong**, rồi
   **Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Vẫn mở**. Chỉ một lần.
   Hoặc: `xattr -dr com.apple.quarantine "/Applications/2FA Auth.app"`
3. Lần đầu quét QR, cho phép **Ghi màn hình**.

## Dùng

- **⌥⇧A** hiện hoặc ẩn cửa sổ; **⌥⇧Q** quét mã QR (kéo khung quanh mã, `Esc` để huỷ).
- Bấm vào dòng để copy mã, hoặc gõ để tìm rồi **Enter**. Clipboard tự xoá sau 30 giây.
- **Profile** (⚙ Thiết lập → Profile): mỗi profile một danh sách tài khoản riêng, như profile Chrome. Đổi bằng menu
  ở trên cùng hoặc ⌘1, ⌘2…; menu chỉ hiện khi có từ 2 profile.
- Chuột phải vào dòng để sửa hoặc xoá; chuột phải vào icon trên thanh menu để mở menu nhanh.
- **Chuyển từ app khác?** ⚙ Thiết lập → **Nhập từ file…** đọc file xuất từ extension Authenticator trên Chrome,
  Aegis, 2FAS, andOTP, Bitwarden, Ente Auth và danh sách otpauth://. Với Google Authenticator, quét mã QR xuất tài khoản.
- ⚙ Thiết lập còn có sao lưu có mật khẩu của riêng 2FA Auth (tất cả hoặc vài profile; khi khôi phục chọn profile nào
  lấy lại và vào đâu, không xoá gì), ngôn ngữ, khoá Touch ID và mở khi đăng nhập.

## API cục bộ (cho công cụ test)

Mặc định tắt. Cho một công cụ test trên máy Mac này đọc mã hiện tại của các tài khoản bạn chọn, ví dụ để test
end-to-end có bước đăng nhập 2FA.

1. ⚙ Thiết lập → **API cục bộ (cho công cụ test)**. Lần đầu bật, app ghi một token ngẫu nhiên vào
   `~/.config/2fa-auth/api-token` (thư mục `0700`, file `0600`), các lần sau dùng lại.
2. Chuột phải vào tài khoản → Sửa → tick **Cho phép API cục bộ**. Các tài khoản khác API không thấy.

```sh
TOKEN=$(cat ~/.config/2fa-auth/api-token)
curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:47321/v1/accounts
# {"accounts":[{"account":"qa@example.com","digits":6,"issuer":"Example","period":30}]}
curl -s -H "Authorization: Bearer $TOKEN" "http://127.0.0.1:47321/v1/code?account=qa%40example.com"
# {"account":"qa@example.com","code":"123456","expiresIn":17}
```

- Dùng `http://127.0.0.1:47321`. API không nghe trên IPv6, nên `localhost` có thể lỗi với client thử `::1` trước.
- `account` là tên hiện trong danh sách (tên tài khoản, hoặc tên dịch vụ khi không có tên tài khoản), so khớp
  chính xác và giải mã như form: dấu `+` trong tên gửi thành `%2B` (`+` trần là dấu cách).
- Mã trả về: `401` thiếu hoặc sai token, `403` request từ trình duyệt (có header `Origin`) hoặc `Host` khác
  `127.0.0.1:47321` / `localhost:47321`, `404` không có hoặc chưa cho phép, `409` hai tài khoản được phép trùng tên,
  `423` đang bật khoá Touch ID và app đang khoá, `405` mọi method khác `GET`.
- Bảo mật: chỉ nghe trên `127.0.0.1`, không ra mạng. Không bao giờ trả khóa, chỉ trả mã hiện tại. Log (Console,
  subsystem `local.twofa-auth`) chỉ có method, path, tên tài khoản và status, không có mã hay token. Ai đọc được file
  token thì đọc được mã của các tài khoản đã cho phép: chỉ cho phép tài khoản test. Muốn đổi token, xoá file rồi tắt
  và bật lại API.

Hướng dẫn đầy đủ, ví dụ client và xử lý lỗi: [docs/local-api.md](docs/local-api.md).

## Build

```sh
swift test
./scripts/build-app.sh --install   # build và cài vào ~/Applications
./scripts/build-app.sh --release   # dist/2FA-Auth-<phiên bản>.zip để đăng Releases
```

## Giấy phép

[MIT](LICENSE)
