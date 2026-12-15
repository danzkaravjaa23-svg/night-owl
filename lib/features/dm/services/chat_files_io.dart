import 'dart:io';

import 'package:http/http.dart' as http;

/// Saves the file at [url] as [name] in a new temporary folder and returns
/// its path, or null when the server does not give it.
Future<String?> downloadToTemporaryFile(String url, String name) async {
  final response =
      await http.get(Uri.parse(url)).timeout(const Duration(minutes: 2));
  if (response.statusCode != 200) return null;
  final folder = await Directory.systemTemp.createTemp('night_owl_file_');
  final file = File('${folder.path}/${name.replaceAll(RegExp(r'[\\/]'), '_')}');
  await file.writeAsBytes(response.bodyBytes);
  return file.path;
}
