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
| Nintendo DS | .nds | melonds (hoặc desmume nếu buildbot không có melonds) |
| Arcade | .zip (bộ ROM FBNeo) | fbneo (hoặc mame2003_plus) |
| Sega Genesis / Mega Drive | .md .gen .smd .bin | genesis_plus_gx |
| Sega Master System / Game Gear | .sms .gg | genesis_plus_gx |

Game nén `.zip` của mọi hệ máy đều chạy được. Nintendo DS: chạm vào màn hình dưới để điều khiển cảm ứng.

Arcade: để nguyên file zip của bộ ROM (không giải nén), tốt nhất trong thư mục có tên `arcade`, `fbneo`,
`mame` hoặc `neogeo`. Game Neo Geo cần thêm `neogeo.zip` (BIOS) đặt cùng thư mục với game hoặc trong
`Documents/system/fbneo/`. Nút SELECT là COIN (bỏ xu).

Cheat: menu tạm dừng → Cheat. Nhập mã tay hoặc nhập file `.cht` của RetroArch; lưu tại `Documents/cheats/`.
iOS không cho app dùng JIT nên DS chạy bằng trình thông dịch, máy đời cũ có thể chậm. Nếu core báo thiếu BIOS,
chép `bios7.bin`, `bios9.bin`, `firmware.bin` vào thư mục `system` của app.

## Build (không cần máy Mac)

Mỗi lần push lên GitHub, workflow **Build iOS IPA (SideStore)** sẽ:
1. Tải các core iOS chính thức từ buildbot libretro.
2. Build app (chưa ký).
3. Xuất `LemuroidiOS.ipa` vào mục **Releases** (tải thẳng trên iPhone) và vào Artifacts.

## Cài lên iPhone

1. Trên iPhone mở trang **Releases** của repo bằng Safari, tải `LemuroidiOS.ipa`.
2. Mở SideStore → **My Apps** → nút **+** → chọn file `.ipa` vừa tải.

## Thêm game và save

- **+ → Liên kết thư mục game**: chọn một thư mục bất kỳ trong app Tệp, game trong đó (kể cả thư mục con) được
  mở tại chỗ, không cần chép. Dùng được cả khi chạy trong LiveContainer.
- **+ → Chép file game / save vào app**: chép file game hoặc file save (`.srm`, `.sav`) vào thư mục của app.
- Đọc được game nén `.zip` (lấy file game đầu tiên trong zip). Save vẫn đặt theo tên file zip, giống Android.
- Hoặc dùng app **Tệp**: *Trên iPhone → Lemuroid* có các thư mục `roms`, `saves`, `states`, `state-previews`.
  Chạy trong LiveContainer thì các thư mục này nằm trong dữ liệu của LiveContainer.
- Save dùng tên giống Lemuroid Android: `saves/<tên file game>.srm`. Muốn chơi tiếp save từ Android:
  mở thư mục OneDrive `Apps/<tên app>/saves` trong app Tệp và chép file `.srm` vào `saves`.

## Đồng bộ save (OneDrive / Google Drive)

Đồng bộ với **cùng tài khoản và cùng thư mục** mà Lemuroid Android dùng:
- `saves/<tên file game bỏ đuôi>.srm`: save trong game (OneDrive và Google Drive).
- `states/<core>/<tên file game>.slot1…4` và `.state` (tự lưu khi thoát game), kèm ảnh trong
  `state-previews/<core>/`: save state, chỉ với OneDrive. State của Android được nén gzip, app iOS đọc được;
  app iOS ghi state không nén, Android cũng đọc được. State chỉ dùng chung được khi core hai bên tương thích.
 Đăng nhập bằng mã
(giống trên Android TV): app hiện mã → mở trang đăng nhập → dán mã.

Bản build cần mã ứng dụng, đặt ở repo iOS: **Settings → Secrets and variables → Actions → New repository secret**.
Thiếu secret nào thì dịch vụ đó chỉ bị ẩn, app vẫn build bình thường.

| Secret | Lấy ở đâu |
|---|---|
| `ONEDRIVE_CLIENT_ID` | Giống hệt secret cùng tên ở repo Lemuroid Android (Azure → App registrations → Application (client) ID). |
| `GOOGLE_CLIENT_ID` | Google Cloud Console, **cùng project** với bản Android → APIs & Services → Credentials → Create credentials → OAuth client ID → loại **TVs and Limited Input devices**. |
| `GOOGLE_CLIENT_SECRET` | Client secret của client vừa tạo ở trên. |

Lưu ý Google: phải tạo trong cùng project thì mới thấy được save của bản Android. Nếu màn hình đồng ý OAuth đang ở
chế độ *Testing*, Google bắt đăng nhập lại sau mỗi 7 ngày; chuyển sang *In production* để hết bị hỏi lại.

Trong app: ⚙ Cài đặt → Đồng bộ save:
- **Tự đồng bộ**: chạy khi mở app và khi thoát game, bản sửa sau cùng được giữ.
- **Đồng bộ, giữ bản trên máy này** / **giữ bản trên đám mây**: dùng khi hai máy bị lệch dữ liệu.

Chỉ đồng bộ file save trong game (`.srm`). Lưu nhanh (save state) chỉ nằm trên máy vì không tương thích giữa các
phiên bản core.

## Ngôn ngữ giao diện

⚙ Cài đặt → Ngôn ngữ → **Ngôn ngữ giao diện**: Theo hệ thống / Tiếng Việt / English. Chuỗi chữ nằm ở `Sources/Resources/<mã ngôn ngữ>.lproj/Localizable.strings` (khoá là câu tiếng Việt gốc). Muốn thêm ngôn ngữ khác: tạo thư mục `.lproj` mới (sao chép `en.lproj` rồi dịch), thêm mã vào `AppLanguage` trong `Sources/App/Localization.swift` và vào `CFBundleLocalizations` trong `project.yml`.

## Dịch chữ trong game

Trong game, mở menu (☰) → **Dịch màn hình** (hoặc nhấn **F9** trên bàn phím). App chụp khung hình đang chạy, nhận diện chữ ngay trên máy bằng Apple Vision, rồi gửi các đoạn chữ đó tới dịch vụ dịch và hiện bản dịch đè lên game (game tạm dừng trong lúc xem). Bản dịch giữ kèm câu gốc, có nút sao chép.

Thiết lập ở ⚙ Cài đặt → **Dịch trong game**:

- **Dịch vụ**: Google Cloud Translation (Basic v2) hoặc DeepL. Bạn tự nhập API key (lưu trong Keychain, không nằm trong repo hay bản build). Khoá DeepL Free có đuôi `:fx` được nhận tự động.
- **Dịch sang**: mặc định Tiếng Việt, có thêm Anh, Nhật, Trung, Hàn, Pháp, Đức, Tây Ban Nha, Ý, Bồ Đào Nha, Nga, Thái, Indonesia.
- **Chữ trong game**: chọn đúng ngôn ngữ của game giúp nhận diện chính xác hơn (tiếng Nhật và Hàn cần iOS 16 trở lên).
- Nút **Thử dịch** để kiểm tra key.

Lưu ý: chỉ đoạn chữ nhận diện được mới được gửi đi, không gửi ảnh. Font pixel nhỏ hoặc nền nhiễu có thể nhận diện sai; kết quả không hoàn hảo như dịch tay.

## Điều khiển

- Nút ảo trên màn hình (tự ẩn khi kết nối tay cầm hoặc bàn phím Bluetooth; bật lại trong menu).
- Tay cầm MFi / Xbox / PlayStation và bàn phím: đổi phím trong ⚙ Cài đặt → Map phím.
- Phím tắt 1 nút: mở menu (Esc), bật/tắt tăng tốc (Tab), lưu nhanh ô 1 (F5), tải nhanh ô 1 (F8), dịch màn hình (F9). Trên tay cầm:
  bấm cần trái = menu, bấm cần phải = tăng tốc.
- Bàn phím mặc định: mũi tên = D-pad, X = A, Z = B, S = X, A = Y, Q = L, W = R, Enter = Start, Space = Select.
- Menu (nút ☰): lưu nhanh / tải nhanh (4 ô, có ảnh chụp), tăng tốc, dịch màn hình, tuỳ chỉnh core, ẩn/hiện nút ảo,
  hình mịn/sắc nét, khởi động lại, thoát.

## Giấy phép

GPLv3 (xem `COPYING`). Các core libretro thuộc giấy phép của từng dự án.
