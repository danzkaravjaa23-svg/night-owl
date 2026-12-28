/// NightOwl брэндийн 🦉 шар шувуу sticker-ууд (DM + story-д хэрэглэнэ).
/// A sticker travels as its text, so a build without the artwork still shows
/// it (as a pill) and a build with it draws the picture: see [OwlSticker].
const kOwlStickers = [
  '🦉 ГАЛ ГАЛ 🔥',
  '🦉 ха ха ха 😂',
  '🦉 ШӨНӨ ЭХЭЛЛЭЭ ✨',
  '🦉 ПАТИ! 🎉',
  '🦉 Уулзъя 🍻',
  '🦉 Гоё шүү 😎',
  '🦉 Хөөе! 👀',
  '🦉 GG 🔥🔥',
  '🦉 Дэмжиж байна 💯',
  '🦉 Love 💜',
  '🦉 Баярлалаа 🙏',
  '🦉 Уучлаарай 🥺',
  '🦉 Сайхан амраарай 🌙',
  '🦉 ОК 👌',
  '🦉 Хаана байна? 📍',
  '🦉 Явж байна 🚕',
  '🦉 Юу?! 😱',
  '🦉 Уйдаж байна 🥱',
  '🦉 Төрсөн өдрийн мэнд! 🎂',
  '🦉 Бүжиглэе! 💃',
  '🦉 Уурлалаа 😤',
  '🦉 Үгүй! 🙅',
];

/// The artwork of each sticker, by its text: `assets/stickers/owl_<name>.webp`.
const _owlStickerArt = <String, String>{
  '🦉 ГАЛ ГАЛ 🔥': 'fire',
  '🦉 ха ха ха 😂': 'haha',
  '🦉 ШӨНӨ ЭХЭЛЛЭЭ ✨': 'night',
  '🦉 ПАТИ! 🎉': 'party',
  '🦉 Уулзъя 🍻': 'meet',
  '🦉 Гоё шүү 😎': 'cool',
  '🦉 Хөөе! 👀': 'hey',
  '🦉 GG 🔥🔥': 'gg',
  '🦉 Дэмжиж байна 💯': 'support',
  '🦉 Love 💜': 'love',
  '🦉 Баярлалаа 🙏': 'thanks',
  '🦉 Уучлаарай 🥺': 'sorry',
  '🦉 Сайхан амраарай 🌙': 'sleep',
  '🦉 ОК 👌': 'ok',
  '🦉 Хаана байна? 📍': 'where',
  '🦉 Явж байна 🚕': 'coming',
  '🦉 Юу?! 😱': 'what',
  '🦉 Уйдаж байна 🥱': 'bored',
  '🦉 Төрсөн өдрийн мэнд! 🎂': 'birthday',
  '🦉 Бүжиглэе! 💃': 'dance',
  '🦉 Уурлалаа 😤': 'angry',
  '🦉 Үгүй! 🙅': 'no',
};

bool isOwlSticker(String s) => kOwlStickers.contains(s.trim());

/// The picture of a sticker, or null when [s] is not a sticker with artwork.
String? owlStickerAsset(String s) {
  final name = _owlStickerArt[s.trim()];
  return name == null ? null : 'assets/stickers/owl_$name.webp';
}

/// The moving picture of a sticker (a looping animated WebP), or null.
String? owlStickerAnimation(String s) {
  final name = _owlStickerArt[s.trim()];
  return name == null ? null : 'assets/stickers/animated/owl_$name.webp';
}
