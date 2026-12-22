import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Whether [passphrase] is the key the SQLCipher 4 database at [path] was encrypted with, or null
/// if that can't be determined. Decided from the authentication tag of the first page, so `false`
/// is proof, not a guess. Slow by design (key stretching); only used after an open has failed.
Future<bool?> sqlCipherKeyFits(String path, String passphrase) =>
    Isolate.run(() => _check(path, passphrase));

const _pageSize = 4096, _saltSize = 16, _tagSize = 64;

Future<bool?> _check(String path, String passphrase) async {
  final Uint8List page;
  try {
    final f = await File(path).open();
    try {
      page = await f.read(_pageSize);
    } finally {
      await f.close();
    }
  } on FileSystemException {
    return null;
  }
  if (page.length < _pageSize) return null;

  // SQLCipher 4 defaults: the file starts with the salt; the page ends with the IV and the tag.
  final salt = page.sublist(0, _saltSize);
  final key = await _stretch(utf8.encode(passphrase), salt, 256000);
  final macKey = await _stretch(key, [for (final b in salt) b ^ 0x3a], 2);
  final mac = await Hmac.sha512().calculateMac(
    [...page.sublist(_saltSize, _pageSize - _tagSize), 1, 0, 0, 0], // page number 1
    secretKey: SecretKey(macKey),
  );
  return mac == Mac(page.sublist(_pageSize - _tagSize));
}

Future<List<int>> _stretch(List<int> secret, List<int> salt, int iterations) async {
  final k = await Pbkdf2(macAlgorithm: Hmac.sha512(), iterations: iterations, bits: 256)
      .deriveKey(secretKey: SecretKey(secret), nonce: salt);
  return k.extractBytes();
}
