import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nfile/services/remote/on_phone_files.dart';

void main() {
  test('text sniff: a character cut at 4 KB still counts as text', () {
    for (final unit in ['中', 'é', '😀', 'a']) {
      for (var pad = 0; pad < 4; pad++) {
        final bytes = utf8.encode('${'x' * pad}${unit * 5000}').sublist(0, 4096);
        expect(OnPhoneFiles.isTextBytes(bytes), isTrue, reason: '$unit pad $pad');
      }
    }
    expect(OnPhoneFiles.isTextBytes([0xff, 0xfe, ...List.filled(4094, 0x41)]), isFalse);
  });
}
