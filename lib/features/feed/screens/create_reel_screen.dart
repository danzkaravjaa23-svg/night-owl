import 'package:flutter/material.dart';

import '../../discovery/widgets/venue_picker.dart';
import '../../post/screens/create_post_screen.dart';
import '../../post/services/content_publication.dart';
import '../../post/utils/post_media.dart';

/// Reel publication shares the post composer's captured account, immutable
/// retry and draft protections. Reels remain single-video posts on the server.
class CreateReelScreen extends StatelessWidget {
  final ContentPublicationService? publicationService;
  final Future<List<PickedMediaFile>> Function({bool multiple})? mediaPicker;
  final VenueCatalogLoader? venueLoader;

  const CreateReelScreen({
    super.key,
    this.publicationService,
    this.mediaPicker,
    this.venueLoader,
  });

  @override
  Widget build(BuildContext context) {
    final picker = mediaPicker;
    return CreatePostScreen(
      videoOnly: true,
      publicationService: publicationService,
      // A reel is one video: the post picker's gallery limit and photos-only
      // flag do not apply, so only `multiple` is passed on.
      mediaPicker: picker == null
          ? null
          : ({bool multiple = false, int? limit, bool imagesOnly = false}) =>
              picker(multiple: multiple),
      venueLoader: venueLoader,
    );
  }
}
