import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The prepared body of the exercise guides (tool/guide_body/), read the way
/// its README describes it.
class _Body {
  _Body(Uint8List file) {
    final bytes = Uint8List.fromList(gzip.decode(file));
    _data = ByteData.sublistView(bytes);
    mark = ascii.decode(bytes.sublist(0, 8));
    final length = _data.getUint32(8, Endian.little);
    _start = 12 + length;
    header =
        jsonDecode(utf8.decode(bytes.sublist(12, _start)))
            as Map<String, dynamic>;
  }

  late final ByteData _data;
  late final int _start;
  late final String mark;
  late final Map<String, dynamic> header;

  List<String> names(String key) => (header[key] as List).cast<String>();

  Map<String, dynamic> part(String name) => (header['parts'] as List)
      .cast<Map<String, dynamic>>()
      .singleWhere((part) => part['name'] == name);

  List<int> list(String part, String name) {
    final [at, count] = (this.part(part)[name] as List).cast<int>();
    int read(int i) => switch (name) {
      'position' ||
      'normal' => _data.getInt16(_start + at + i * 2, Endian.little),
      'index' => _data.getUint16(_start + at + i * 2, Endian.little),
      _ => _data.getUint8(_start + at + i),
    };
    return List.generate(count, read);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late int size;
  late _Body body;
  setUpAll(() async {
    final file = await rootBundle.load('assets/guide/body.bin');
    size = file.lengthInBytes;
    body = _Body(Uint8List.sublistView(file));
  });

  test('is packed in the app and stays small', () {
    expect(body.mark, 'PTBODY01');
    expect(size, lessThan(2.5 * 1024 * 1024));
  });

  test('has every muscle the five exercises may light up', () {
    expect(
      body.names('muscles'),
      containsAll([
        'chest', 'triceps', 'frontShoulder', 'abs', 'lowerBack', // push-up
        'glutes', 'thighs', 'hamstrings', 'calves', // squat and lunge
        'sideShoulder', 'neckShoulder', // arm abduction
        'outerHip', // leg abduction
      ]),
    );
  });

  test('each muscle is there on both sides of the body', () {
    final position = body.list('muscles', 'position');
    final muscle = body.list('muscles', 'muscle');
    final names = body.names('muscles');
    final left = <int>{}, right = <int>{};
    for (var i = 0; i < muscle.length; i += 4) {
      expect(muscle[i], lessThan(names.length));
      (position[i] > 0 ? left : right).add(muscle[i]);
    }
    expect(left, hasLength(names.length));
    expect(right, hasLength(names.length));
  });

  for (final name in ['muscles', 'bones', 'skin']) {
    test('the $name are whole', () {
      final part = body.part(name);
      final points = part['points'] as int;
      expect(points, greaterThan(0));

      final index = body.list(name, 'index');
      expect(index, hasLength((part['triangles'] as int) * 3));
      expect(index.every((i) => i < points), isTrue);

      for (final list in ['position', 'normal', 'bone', 'share']) {
        expect(body.list(name, list), hasLength(points * 4), reason: list);
      }
      final bones = body.names('bones').length;
      expect(body.list(name, 'bone').every((b) => b < bones), isTrue);

      // Anything else would shrink or stretch the body as it moves.
      final share = body.list(name, 'share');
      for (var i = 0; i < share.length; i += 4) {
        final total = share[i] + share[i + 1] + share[i + 2] + share[i + 3];
        if (total != 255) fail('point ${i ~/ 4} follows its bones by $total');
      }
    });
  }

  test('three.js is packed too, with its licence', () async {
    final code = await rootBundle.loadString('assets/guide/three.min.js');
    expect(code, contains('SPDX-License-Identifier: MIT'));
    final licence = await rootBundle.loadString(
      'assets/guide/three.LICENSE.txt',
    );
    expect(licence, contains('The MIT License'));
  });
}
