<img src="icon.svg" width="128" alt="AAADock">

# AAADock

[English](README.md) | Tiếng Việt

Thanh dock cho macOS, mã nguồn mở, viết bằng Swift. Ô nhạc, tìm kiếm, trạng thái máy và số agent AI đang chạy mọc ra ngay từ thanh dock.

## Có gì

- 9 kiểu nền (kính, chuyển màu, theo ảnh bìa, ảnh của bạn...), 3 dáng dock, lưu nhiều bộ giao diện.
- Ô nhạc có sóng âm, thẻ điều khiển bài đang phát.
- Ô tìm kiếm app và file.
- Pin, Wi-Fi, âm lượng, CPU/RAM.
- Số agent Claude Code, Codex và Cursor đang làm việc.
- Giao diện tiếng Anh và tiếng Việt, đổi trong **Cài đặt → Hệ thống**.
- Số thông báo trên icon, kéo thả để sắp xếp và ghim, tự ẩn, nhiều màn hình, hiện trên Launchpad.

## Cài đặt

Cần macOS 13 trở lên. Mới được dùng thử trên macOS 15, máy Apple Silicon.

1. Tải file zip ở trang Releases, giải nén, kéo `AAADock.app` vào thư mục Applications.
2. App chưa được Apple xác nhận nên lần đầu mở sẽ bị chặn. Vào **System Settings → Privacy & Security**, kéo xuống và chọn **Open Anyway**.
3. Cấp quyền khi được hỏi:
   - **Accessibility**: hiện số thông báo, thu cửa sổ để không bị dock che.
   - **Screen & System Audio Recording**: vẽ sóng nhạc. Không cấp thì chỉ mất phần sóng.

Chuột phải vào dock → **Cài đặt AAADock...** để chỉnh giao diện hoặc ẩn Dock gốc. Trước khi gỡ app, hãy tắt mục ẩn Dock gốc.

## Tự build

```bash
./build.sh                 # build và mở
./build.sh release 0.1.0   # tạo dist/AAADock-0.1.0.zip
```

Cần Xcode Command Line Tools (`xcode-select --install`).

## Riêng tư

Mọi thứ chạy trên máy, app không gửi dữ liệu đi đâu. Âm thanh chỉ được phân tích trong bộ nhớ để vẽ sóng. File phiên của các agent chỉ được đọc để biết lúc bắt đầu và kết thúc, không hiện hay lưu nội dung chat.

## Giấy phép

[MIT](LICENSE)
