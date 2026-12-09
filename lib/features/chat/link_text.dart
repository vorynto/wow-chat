import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/storage/app_lock.dart';

/// Renders message text and turns URLs (and bare domains like instagram.com/…) into tappable
/// links that open in the browser / the matching app. Long-press / selection still works via
/// the surrounding bubble's gesture handling.
class LinkText extends StatefulWidget {
  const LinkText(this.text, {super.key, this.style, this.linkColor});

  final String text;
  final TextStyle? style;
  final Color? linkColor;

  @override
  State<LinkText> createState() => _LinkTextState();
}

class _LinkTextState extends State<LinkText> {
  final _recognizers = <TapGestureRecognizer>[];

  // http(s)://… , www.… , or a bare domain.tld[/path]. Labels must be non-empty, so runs of dots
  // inside a sentence ("wait...what") are NOT mistaken for a link.
  static final _urlRe = RegExp(
    r'((https?:\/\/|www\.)[^\s]+|(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}(?:\/[^\s]*)?)',
    caseSensitive: false,
  );

  void _clear() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  Future<void> _open(String raw) async {
    // Trim trailing punctuation that commonly follows a pasted link.
    final cleaned = raw.replaceAll(RegExp(r'''[)\]}>.,!?;:'"]+$'''), '');
    final uri = Uri.tryParse(
        cleaned.startsWith(RegExp(r'https?://', caseSensitive: false)) ? cleaned : 'https://$cleaned');
    if (uri == null) return;
    // Opening a link sends us to the browser/app; don't let that trip the auto-lock.
    AppLockService.instance.suppressNextLeave();
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Fall back to an in-app web view if no external handler took it.
      try {
        await launchUrl(uri);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    _clear(); // rebuild recognizers for the current text
    final base = widget.style ?? DefaultTextStyle.of(context).style;
    final linkStyle = base.copyWith(
      color: widget.linkColor ?? const Color(0xFF8ED0FF),
      decoration: TextDecoration.underline,
      decorationColor: widget.linkColor ?? const Color(0xFF8ED0FF),
    );

    final text = widget.text;
    final spans = <InlineSpan>[];
    var last = 0;
    for (final m in _urlRe.allMatches(text)) {
      if (m.start > last) spans.add(TextSpan(text: text.substring(last, m.start)));
      final url = m.group(0)!;
      final rec = TapGestureRecognizer()..onTap = () => _open(url);
      _recognizers.add(rec);
      spans.add(TextSpan(text: url, style: linkStyle, recognizer: rec));
      last = m.end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));

    if (spans.isEmpty) return Text(text, style: base);
    return Text.rich(TextSpan(style: base, children: spans));
  }
}
