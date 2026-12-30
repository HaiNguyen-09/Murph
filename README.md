# Albino

Ứng dụng tải video, ảnh và âm thanh all-in-one cá nhân cho iPhone (tối thiểu **iOS 26**, giao diện **Liquid Glass**).

- **Không Python**, **không JIT** (chạy thẳng trên iPhone thường qua Sideloadly / AltStore / SideStore).
- Tối ưu riêng cho **iPhone SE 2020 (A13, 3GB RAM)**: chế độ 1 tác vụ nhẹ, ưu tiên H.264/MP4 để remux bằng `AVFoundation` (không re-encode), ghi file tạm vào `Caches/` và dọn ngay sau khi xong.
- **7 nền tảng v1:** YouTube, TikTok, X (Twitter), RedNote (Xiaohongshu), SoundCloud, Instagram, Facebook.
- **Share Sheet Extension:** Chia sẻ link thẳng từ ứng dụng khác sang Albino qua App Group `group.com.hainguyen.albino`.
- **Cookie Login (`WKWebView`):** Đăng nhập 1 lần để tải nội dung cần cookie (RedNote, Instagram, Facebook, X 18+, YouTube).
- **Script Extractor tùy chỉnh (No JIT):** Nạp file `.js` qua `JavaScriptCore` để sửa nhanh extractor mà không cần build lại `.ipa`.

## Vị trí lưu mặc định
- **Video & Ảnh:** Tự lưu vào ứng dụng **Ảnh (Photos)**.
- **Âm thanh (M4A/MP3):** Lưu vào **Tệp → Trên iPhone của tôi → Albino → Albino Audio**.

## Build `.ipa` bằng GitHub Actions
1. Vào tab **Actions** trên GitHub repo `HaiNguyen-09/Albino`.
2. Chọn lần chạy **Build Unsigned IPA** mới nhất (hoặc bấm **Run workflow**).
3. Tải artifact **`Albino-unsigned-ipa`** → giải nén lấy `Albino.ipa`.
4. Cài lên iPhone bằng **Sideloadly / AltStore / SideStore**.

> Lưu ý: khi ký bằng tài khoản Apple miễn phí, nếu `ShareExtension` báo giới hạn App Group, bạn có thể bật/tắt tùy chọn App Group tương ứng trong Sideloadly/AltStore khi ký.
