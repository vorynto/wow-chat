/// MIME type for a file name. [vaultType] ('image' | 'video' | 'document') is the fallback for
/// names with a missing or unknown extension, so the receiver still shows a preview.
String mimeForName(String name, {String? vaultType}) {
  final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
  final known = switch (ext) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'bmp' => 'image/bmp',
    'heic' => 'image/heic',
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'webm' => 'video/webm',
    'mkv' => 'video/x-matroska',
    '3gp' => 'video/3gpp',
    'avi' => 'video/x-msvideo',
    'pdf' => 'application/pdf',
    'txt' => 'text/plain',
    _ => null,
  };
  if (known != null) return known;
  return switch (vaultType) {
    'image' => 'image/jpeg',
    'video' => 'video/mp4',
    _ => 'application/octet-stream',
  };
}
