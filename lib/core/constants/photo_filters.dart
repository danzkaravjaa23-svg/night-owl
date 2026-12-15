/// One colour look for a photo: in a story, a post or a chat.
class PhotoFilter {
  final String name;

  /// A 4x5 colour matrix; null keeps the photo as it is.
  final List<double>? matrix;
  const PhotoFilter(this.name, this.matrix);
}

const kPhotoFilters = <PhotoFilter>[
  PhotoFilter('Original', null),
  // Хар цагаан
  PhotoFilter('Mono', [
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0, //
  ]),
  // Sepia / vintage
  PhotoFilter('Vintage', [
    0.393, 0.769, 0.189, 0, 0, //
    0.349, 0.686, 0.168, 0, 0, //
    0.272, 0.534, 0.131, 0, 0, //
    0, 0, 0, 1, 0, //
  ]),
  // Өнгө тодруулсан (saturation +50%)
  PhotoFilter('Vivid', [
    1.3937, -0.3576, -0.0361, 0, 0, //
    -0.1063, 1.1424, -0.0361, 0, 0, //
    -0.1063, -0.3576, 1.4639, 0, 0, //
    0, 0, 0, 1, 0, //
  ]),
  // Хүйтэн / цэнхэр
  PhotoFilter('Cool', [
    0.9, 0, 0, 0, 0, //
    0, 1.0, 0, 0, 0, //
    0, 0, 1.2, 0, 10, //
    0, 0, 0, 1, 0, //
  ]),
  // Дулаан / улбар шар
  PhotoFilter('Warm', [
    1.15, 0, 0, 0, 12, //
    0, 1.0, 0, 0, 4, //
    0, 0, 0.85, 0, 0, //
    0, 0, 0, 1, 0, //
  ]),
  // Контраст ихтэй хар цагаан
  PhotoFilter('Noir', [
    0.2976, 1.0013, 0.1011, 0, -51, //
    0.2976, 1.0013, 0.1011, 0, -51, //
    0.2976, 1.0013, 0.1011, 0, -51, //
    0, 0, 0, 1, 0, //
  ]),
  // Бүдэг / matte
  PhotoFilter('Fade', [
    0.8, 0, 0, 0, 28, //
    0, 0.8, 0, 0, 28, //
    0, 0, 0.8, 0, 40, //
    0, 0, 0, 1, 0, //
  ]),
  // Шөнийн нил ягаан өнгө (NightOwl)
  PhotoFilter('Night', [
    1.1, 0, 0.1, 0, 0, //
    0, 0.92, 0.06, 0, 0, //
    0.12, 0, 1.18, 0, 14, //
    0, 0, 0, 1, 0, //
  ]),
];
