import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:http/http.dart' as http;

import 'message_content.dart';

/// Builds an Open Graph link preview on the SENDER's device and embeds it in the E2E message,
/// so the recipient never has to fetch the URL (the target site can't see the reader). Entirely
/// best-effort: any failure returns null and the message is sent as a plain link.
class LinkPreviewService {
  static final _urlReg = RegExp(
    r'((https?:\/\/|www\.)[^\s]+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?:\/[^\s]*)?)',
    caseSensitive: false,
  );

  /// The first URL in [text], normalized to https, or null.
  static String? firstUrl(String text) {
    final m = _urlReg.firstMatch(text);
    if (m == null) return null;
    var u = m.group(0)!.replaceAll(RegExp(r'''[)\]}>.,!?;:'"]+$'''), '');
    if (!u.startsWith(RegExp(r'https?://', caseSensitive: false))) u = 'https://$u';
    return u;
  }

  static Future<LinkPreview?> fetch(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || !uri.hasScheme) return null;
    try {
      final resp = await http.get(uri, headers: {
        'User-Agent': 'Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile',
        'Accept': 'text/html,application/xhtml+xml',
      }).timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return null;
      final html = resp.body;

      String? meta(String prop) {
        final a = RegExp(
          '<meta[^>]+(?:property|name)=["\\\']' + prop + '["\\\'][^>]+content=["\\\']([^"\\\']*)["\\\']',
          caseSensitive: false,
        ).firstMatch(html)?.group(1);
        if (a != null) return a;
        return RegExp(
          '<meta[^>]+content=["\\\']([^"\\\']*)["\\\'][^>]+(?:property|name)=["\\\']' + prop + '["\\\']',
          caseSensitive: false,
        ).firstMatch(html)?.group(1);
      }

      String? titleTag() => RegExp(r'<title[^>]*>([^<]*)</title>', caseSensitive: false)
          .firstMatch(html)
          ?.group(1);

      final title = _decode(meta('og:title') ?? meta('twitter:title') ?? titleTag());
      final desc = _decode(meta('og:description') ?? meta('twitter:description') ?? meta('description'));
      final rawImage = meta('og:image') ?? meta('twitter:image') ?? meta('og:image:url');
      final imageUrl = (rawImage != null && rawImage.isNotEmpty) ? _absolute(uri, rawImage) : null;

      String? thumb;
      if (imageUrl != null) {
        thumb = await _thumb(imageUrl, referer: rawUrl);
      }
      if (title == null && desc == null && thumb == null && imageUrl == null) return null;
      // Keep imageUrl as a fallback so the preview still shows an image when byte-embed fails.
      return LinkPreview(
        url: rawUrl,
        title: title,
        description: desc,
        thumbB64: thumb,
        imageUrl: imageUrl,
      );
    } catch (_) {
      return null;
    }
  }

  static String _absolute(Uri base, String ref) {
    try {
      return base.resolve(ref).toString();
    } catch (_) {
      return ref;
    }
  }

  /// Download an image and downscale to a small PNG thumbnail (base64). Caps the source size.
  static Future<String?> _thumb(String imageUrl, {String? referer}) async {
    try {
      final uri = Uri.tryParse(imageUrl);
      if (uri == null) return null;
      final resp = await http.get(uri, headers: {
        'User-Agent': 'Mozilla/5.0 (Linux; Android) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Mobile',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
        if (referer != null) 'Referer': referer,
      }).timeout(const Duration(seconds: 6));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
      if (resp.bodyBytes.length > 8 * 1024 * 1024) return null; // skip huge images
      final codec = await ui.instantiateImageCodec(
          Uint8List.fromList(resp.bodyBytes), targetWidth: 480);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      if (data == null) return null;
      return base64.encode(data.buffer.asUint8List());
    } catch (_) {
      return null;
    }
  }

  static String? _decode(String? s) {
    if (s == null) return null;
    return s
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .trim();
  }
}
