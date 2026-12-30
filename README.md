# Murph

Ứng dụng tải video, ảnh và âm thanh all-in-one cá nhân cho iPhone (**iOS 26+**, giao diện tự theo Light/Dark hệ thống).

- **Không Python**, **không JIT** (cài qua Sideloadly / AltStore / SideStore).
- **FFmpeg 9.1.1 (`converter-gpl` + VideoToolbox)** nhúng trực tiếp trong app — hỗ trợ MP4, H.264/HEVC, VP9, AV1, WebM, Opus, AAC, MP3 (`libmp3lame`), WebP, gắn ảnh bìa & metadata ID3/MP4.
- **Giới hạn nhân & an toàn RAM cho iPhone SE 2020 (A13, 3GB RAM):**
  - Hàng đợi FFmpeg chạy **tuần tự (1 tác vụ/lúc)**, `-threads 1` mặc định (tối đa `2`), QoS `.utility`.
  - Ưu tiên **remux (`-c copy`)**; khi cần convert VP9/AV1/WebM → MP4 thì dùng phần cứng **VideoToolbox**.
  - Tự hủy FFmpeg & dọn `Caches/MurphTemp` khi iOS gửi cảnh báo thiếu RAM.
- **YouTube (`YouTubeExtractor` + `YouTubeSignatureSolver`):** InnerTube nhiều profile + bộ giải mã JS `signatureCipher` & `n`-param chạy trong **`JavaScriptCore` (no JIT)**.
- **GalleryEngine (`gallery-dl` kiểu iOS):** Tải album ảnh tuần tự từng ảnh một, lọc watermark RedNote/X `:orig`, retry + bỏ qua ảnh lỗi để không dừng cả album.
- **RedNote (`RedNoteExtractor` kiểu `XHS-Downloader`):** Giữ `xsec_token`, đọc `window.__INITIAL_STATE__`, lọc URL sạch khỏi đoạn text chia sẻ, fallback `WKWebView` smart-polling.
- **7 nền tảng:** YouTube, TikTok, X (Twitter), RedNote (Xiaohongshu), SoundCloud, Instagram, Facebook.
- **Tải không cần đăng nhập** cho mọi nội dung công khai. Mục **Đăng nhập Cookie** trong Cài đặt chỉ dùng tùy chọn cho video ẩn/18+ hoặc nền tảng ép `/login`.

## Build `.ipa` bằng GitHub Actions
1. Vào tab **Actions** trên GitHub repo `HaiNguyen-09/Murph`.
2. Chọn lần chạy **Build Unsigned IPA** (chạy trên `ubuntu-24.04-arm` + `iDroid` Xcode 27.3).
3. Tải artifact **`Murph-unsigned-ipa`** → giải nén lấy `Murph.ipa`.
