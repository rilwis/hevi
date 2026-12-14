# Hevi – Gõ tiếng Việt bằng giọng nói trên Mac

Giữ phím **Option bên phải**, nói, thả ra: chữ hiện ngay tại vị trí con trỏ, trong bất kỳ ứng dụng nào (Word, Chrome, Slack, Zalo, Notes…).

- Miễn phí, mã nguồn mở, rất nhẹ (dưới 1 MB, ~50 MB RAM).
- Chất lượng nhận dạng tiếng Việt rất cao, hiểu cả từ tiếng Anh xen kẽ, tự thêm dấu câu.
- Dùng API key của chính bạn (OpenAI hoặc ElevenLabs). Hevi không có máy chủ riêng, không thu thập dữ liệu.
- Chạy trên macOS 13 trở lên, cả máy Apple Silicon (M1/M2/M3…) và Intel.

## Cài đặt

1. Tải **Hevi.zip**, giải nén, kéo **Hevi.app** vào thư mục **Applications**.
2. Mở Hevi. Lần đầu macOS sẽ báo *"không thể mở vì không xác minh được nhà phát triển"* (Hevi miễn phí nên chưa đăng ký với Apple). Bấm **Done**, rồi vào **System Settings → Privacy & Security**, kéo xuống, bấm **Open Anyway** cạnh dòng Hevi, nhập mật khẩu máy.
3. Dán API key khi Hevi hỏi (xem phần dưới).
4. Cấp quyền **Accessibility**: System Settings → Privacy & Security → Accessibility → bật **Hevi**. Quyền này để Hevi nhận phím tắt và dán chữ vào ứng dụng khác.
5. Cấp quyền **Microphone** khi được hỏi.

Biểu tượng micro 🎙 xuất hiện trên thanh menu là xong.

## Lấy API key

Chọn **một** trong hai:

| | OpenAI | ElevenLabs |
|---|---|---|
| Lấy key | [platform.openai.com/api-keys](https://platform.openai.com/api-keys) | [elevenlabs.io](https://elevenlabs.io) → Developers → API Keys (bật quyền *Speech to Text*) |
| Chất lượng tiếng Việt | Rất tốt | Tốt nhất, đặc biệt với từ tiếng Anh xen kẽ |
| Chi phí ước tính | ~0,003 USD/phút nói | ~0,0035 USD/phút nói, có gói miễn phí hằng tháng |

Nói 30 phút mỗi ngày tốn khoảng 2–3 USD/tháng. Hevi tự nhận ra loại key (key OpenAI bắt đầu bằng `sk-`, key ElevenLabs bắt đầu bằng `sk_`). Đổi key: bấm biểu tượng micro → **Nhập API key…**. Key được lưu trong Keychain của máy.

## Cách dùng

- **Giữ Option phải** → nói → **thả ra**: chữ được chèn vào chỗ con trỏ.
- **Nhấn nhanh hai lần Option phải**: ghi âm rảnh tay. **Nhấn thêm một lần** để kết thúc.
- Biểu tượng: 🎙 sẵn sàng · đỏ = đang ghi · ⋯ = đang chuyển thành chữ · ⚠ = có lỗi (bấm vào để xem).
- Lỗi mạng? Bấm biểu tượng → **Thử lại bản ghi cuối**, không cần nói lại.

Hevi dùng clipboard để dán chữ rồi trả lại nội dung clipboard cũ của bạn.

## Câu hỏi thường gặp

**Bấm phím không có gì xảy ra?** Kiểm tra Hevi đã bật trong Accessibility. Nếu vừa cập nhật Hevi, hãy tắt rồi bật lại Hevi trong danh sách đó.

**Dữ liệu giọng nói đi đâu?** Đoạn ghi âm được gửi thẳng từ máy bạn tới OpenAI hoặc ElevenLabs (theo key bạn dùng) để chuyển thành chữ. Hevi không gửi đi đâu khác. Bản ghi cuối cùng được giữ tạm trên máy để dùng cho nút "Thử lại".

**Gỡ cài đặt?** Thoát Hevi, xoá Hevi.app khỏi Applications.

## Dành cho lập trình viên

```sh
./build.sh   # cần Xcode Command Line Tools; tạo Hevi.app và Hevi.zip
```

- `Sources/hevi/main.swift`: ghi âm, gọi API, dán chữ, menu.
- `Sources/hevi/Hotkey.swift`: logic phím tắt (`hevi --selftest` để kiểm tra).
- `bench/bench.py`: script so sánh độ chính xác các dịch vụ trên file ghi âm của bạn.

Giấy phép MIT.
