# LemuroidiOS

Trình giả lập game cổ điển cho iPhone/iPad, cài qua **SideStore**. Dựa trên ý tưởng của
[Lemuroid](https://github.com/Swordfish90/Lemuroid) (GPLv3) và dùng **cùng core libretro** với bản Android,
nên file save `.srm` dùng chung được giữa hai bên.

## Hệ máy hỗ trợ

| Hệ máy | Đuôi file | Core |
|---|---|---|
| NES | .nes | fceumm |
| SNES | .sfc .smc | snes9x |
| Game Boy / Game Boy Color | .gb .gbc | gambatte |
| Game Boy Advance | .gba | mgba |
| Sega Genesis / Mega Drive | .md .gen .smd .bin | genesis_plus_gx |
| Sega Master System / Game Gear | .sms .gg | genesis_plus_gx |

## Build (không cần máy Mac)

Mỗi lần push lên GitHub, workflow **Build iOS IPA (SideStore)** sẽ:
1. Tải các core iOS chính thức từ buildbot libretro.
2. Build app (chưa ký).
3. Xuất `LemuroidiOS.ipa` vào mục **Releases** (tải thẳng trên iPhone) và vào Artifacts.

## Cài lên iPhone

1. Trên iPhone mở trang **Releases** của repo bằng Safari, tải `LemuroidiOS.ipa`.
2. Mở SideStore → **My Apps** → nút **+** → chọn file `.ipa` vừa tải.

## Thêm game và save

- Trong app bấm **+** để chọn file game hoặc file save (`.srm`, `.sav`).
- Hoặc dùng app **Tệp**: *Trên iPhone → Lemuroid* có các thư mục `roms`, `saves`, `states`.
- Save dùng tên giống Lemuroid Android: `saves/<tên file game>.srm`. Muốn chơi tiếp save từ Android:
  mở thư mục OneDrive `Apps/<tên app>/saves` trong app Tệp và chép file `.srm` vào `saves`.

## Điều khiển

- Nút ảo trên màn hình (tự ẩn khi kết nối tay cầm hoặc bàn phím Bluetooth; bật lại trong menu).
- Tay cầm MFi / Xbox / PlayStation (bố cục kiểu Nintendo: dưới = B, phải = A).
- Bàn phím: mũi tên = D-pad, X = A, Z = B, S = X, A = Y, Q = L, W = R, Enter = Start, Space = Select.
- Menu (nút ☰ góc trên): lưu nhanh, tải nhanh, tăng tốc, ẩn/hiện nút ảo, hình mịn/sắc nét, khởi động lại, thoát.

## Giấy phép

GPLv3 (xem `COPYING`). Các core libretro thuộc giấy phép của từng dự án.
