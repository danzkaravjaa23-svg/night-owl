# Google Play: таны хийх алхмууд

2026-12-18. Нууц үг, төлбөр, хувийн мэдээллийг зөвхөн та өөрөө бичнэ. Play Console англи хэлтэй тул товчны нэрийг англиар нь бичив; зарим нэр бага зэрэг өөр байж болно.

Нийт хугацаа: хувийн дансаар эхэлбэл нийтэд гартал ойролцоогоор 4–6 долоо хоног. Үүнээс 14 хоног нь Google-ийн заавал шаарддаг тест.

## 1. Данс нээх

1. <https://play.google.com/console/signup> нээгээд аппаа удаан эзэмших Google хаягаараа нэвтэрнэ.
2. Төрлөө сонгоно:
   - **Yourself (хувийн)**: шууд эхэлнэ. Нийтэд гаргахаас өмнө 12 хүн 14 хоног дараалан турших ёстой.
   - **An organization (компани)**: бүртгэлтэй компани, D-U-N-S дугаар (үнэгүй, 30 хүртэл хоног) хэрэгтэй. 12 хүний дүрэм үйлчлэхгүй.
3. 25 доллар нэг удаа төлнө (Visa эсвэл Mastercard, урьдчилсан төлбөрт карт болохгүй).
4. Иргэний үнэмлэх эсвэл паспортоор баталгаажуулна. Хувийн данс бол Play Console аппыг Samsung утсандаа суулгаж, утсаа мөн баталгаажуулна.

## 2. Гарын үсгийн түлхүүр үүсгэх

Аппын шинэчлэл танаас гарсныг батална. Нэг л удаа хийнэ. Терминалд:

```powershell
powershell -ExecutionPolicy Bypass -File tools\deployment\android_upload_key.ps1
```

Нууц үгээ өөрөө сонгож хоёр удаа бичнэ. Дараа нь `NightOwlKeys` хавтсыг USB дээр хуулж, нууц үгээ тэмдэглэж авна. Хэнд ч бүү өг, чатад бүү бич.

## 3. Аппаа үүсгэх

Play Console → **Create app**:

| Талбар | Утга |
|---|---|
| App name | Night Owl UB |
| Default language | Mongolian (mn-MN) |
| App or game | App |
| Free or paid | Free |
| Declarations | Уншаад чагтална |

## 4. Анхны файл (өөрийн утсаар турших)

1. **Test and release → Testing → Internal testing → Create new release**.
2. Гарын үсгийн асуулт гарвал Google-ийн санал болгосон сонголтыг (Google-generated key) үлдээнэ.
3. `C:\Users\pc\NightOwlBuilds` дахь `.aab` файлыг чирж оруулна.
4. Release notes дээр `listing/mn-MN/release_notes.txt`-ийг хуулна. **Next → Save**.
5. **Testers** хэсэгт өөрийнхөө Gmail-ийг нэмээд **Copy link** дарж, холбоосыг утсан дээрээ нээнэ.

Энд зөвхөн өөрийгөө, эсвэл 1–2 хүнийг нэмээрэй. Энэ тестэд байгаа хүн 12 хүний тестэд орох боломжгүй.

Утсанд өмнө нь APK-аар суулгасан "Night Owl UB" байвал эхлээд устгана ("Night Owl Test" саад болохгүй). Хуучин апп дахь бүртгэл тань серверт хэвээр үлдэнэ.

Туршилтын хувилбар iPhone-ы TestFlight-тай нэг тест серверт холбогдоно. Тиймээс TestFlight, "Night Owl Test" дээр ашигладаг бүртгэлээрээ нэвтэрнэ.

## 5. Маягтууд

**Policy and programs → App content** дотор нэг нэгээр нь:

| Маягт | Хариулт |
|---|---|
| Privacy policy | `https://nightowl-ub.netlify.app/privacy.html` |
| App access | All or some functionality is restricted. Apple-д өгсөн шалгагчийн бүртгэлийн имэйл, нууц үгийг та өөрөө бичнэ. Тайлбарыг [APP_CONTENT.md](APP_CONTENT.md)-ээс хуулна |
| Ads | No |
| Content rating | Social or communication. Баримтууд нь [APP_CONTENT.md](APP_CONTENT.md)-д |
| Target audience | Зөвхөн 18 and over |
| Data safety | **Import from CSV** → `data_safety.csv` |
| Advertising ID | No |
| Government, Financial features, Health, News | No / None |
| Child safety standards | `https://nightowl-ub.netlify.app/child-safety.html`, холбоо барих: өөрийн нэр, `osokhe@gmail.com`. Чагтлахаасаа өмнө хуудсыг уншаарай: зөрчлийг цагдаад мэдээлнэ гэж та амлаж байгаа |
| Location permissions (гарч ирвэл) | Precise, зөвхөн апп нээлттэй үед. Шалтгаан нь [APP_CONTENT.md](APP_CONTENT.md)-д |
| Foreground service permissions | Microphone: апп доторх дуут болон видео дуудлага. Дэлгэц унтарсан ч үргэлжилж буй дуудлагын богино видеоны холбоос хэрэгтэй. Тайлбар нь [APP_CONTENT.md](APP_CONTENT.md)-д |

**Grow users → Store presence**:

- **Store settings**: Category **Social**, имэйл `osokhe@gmail.com`, сайт `https://nightowl-ub.netlify.app`.
- **Main store listing**: текст, зургууд `listing/mn-MN` хавтсанд, айкон нь `listing/icon-512.png`. Дараа нь **Manage translations**-оор English (en-US) нэмж, `listing/en-US`-ийг оруулна.

## 6. 12 хүний тест (хувийн данс бол)

1. Android утастай 15–20 хүний Gmail хаягийг одооноос цуглуулаарай. Цөөрвөл тоолол тасардаг тул илүү хүн авсан нь дээр.
2. **Closed testing** → улсаар Mongolia сонгож, хаягуудыг нэмээд тест нээнэ. Google эхлээд шалгана.
3. Хүн бүр холбоосоор орж зөвшөөрөөд аппаа суулгана. Дор хаяж 12 хүн 14 хоног дараалан тестэд үлдэх ёстой. Энэ хугацаанд аппаа үнэхээр хэрэглүүлээрэй: дараа нь Google юу туршсаныг асууна.
4. 14 хоногийн дараа **Apply for production** дарна. Хариу ихэвчлэн 7 хоногт ирнэ.

## 7. Нийтэд гаргахаас өмнө

Claude-тай хамт: үндсэн серверийг шинэчлэх (нөөц хуулбартай), Android мэдэгдэл (Firebase данс хэрэгтэй), Google-ийн түлхүүрийн SHA-1-ийг Google Cloud-д нэмэх.
