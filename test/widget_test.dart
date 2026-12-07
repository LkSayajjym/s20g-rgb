import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:s20g_rgb/src/protocol.dart';

class _FlakyBus extends EneBus {
  _FlakyBus(this.answers);
  final List<List<int>> answers;
  int reads = 0;

  @override
  Uint8List read(int reg, int len) => Uint8List.fromList(answers[reads++]);

  @override
  void write(int reg, List<int> data) {}
}

void main() {
  helperTests();

  test('RgbState.fromJson limita valores e recusa formatos errados', () {
    final s = RgbState.fromJson({
      'effect': 99,
      'speed': -5,
      'direction': 3,
      'colors': List.filled(8, [300, -1, 1e3]),
    });
    expect((s.effect, s.speed, s.direction), (13, 0, 1));
    expect(s.colors.first, const Rgb(300 & 0xFF, -1 & 0xFF, 1000 & 0xFF));
    expect(() => RgbState.fromJson({'effect': 1, 'colors': List.filled(7, [0, 0, 0])}), throwsArgumentError);
    expect(() => RgbState.fromJson({'effect': 'x', 'colors': []}), throwsA(isA<TypeError>()));
    expect(() => RgbState.fromJson({'colors': List.filled(8, [0, 0, 0])}), throwsA(isA<TypeError>()));
  });

  test('detecção responde 68 02', () {
    expect(S20gController(FakeEneBus()).detect(), isTrue);
  });

  test('modo direto grava 0x8100 (R,B,G), 0x8020 e aplica', () {
    final bus = FakeEneBus();
    S20gController(bus).apply(RgbState.solid(const Rgb(10, 20, 30)));
    expect(bus.writes.map((w) => w.$1), [EneReg.colorsDirect, EneReg.mode, EneReg.apply]);
    expect(bus.writes[0].$2.take(3), [10, 30, 20]);
    expect(bus.writes[0].$2.length, 24);
    expect(bus.writes[1].$2, [1, 0, 0, 0]);
    expect(bus.writes[2].$2, [1]);
  });

  test('efeito grava 0x8160 e [0, efeito, velocidade, direção]', () {
    final bus = FakeEneBus();
    final s = RgbState(effect: 7, colors: List.filled(ledCount, const Rgb(1, 2, 3)), speed: 2, direction: 1);
    S20gController(bus).apply(s);
    expect(bus.writes[0].$1, EneReg.colorsEffect);
    expect(bus.writes[1].$2, [0, 7, 2, 1]);
  });

  test('detecção tenta de novo quando o chip responde ff ff / 68 00', () {
    final bus = _FlakyBus([
      [0xff, 0xff],
      [0x68, 0x00],
      [0x68, 0x02],
    ]);
    expect(S20gController(bus).detect(), isTrue);
    expect(bus.reads, 3);
  });

  test('detecção desiste depois de 5 tentativas', () {
    final bus = _FlakyBus(List.filled(10, [0xff, 0xff]));
    expect(S20gController(bus).detect(), isFalse);
    expect(bus.reads, 5);
  });

  test('JSON ida e volta', () {
    final s = RgbState(effect: 5, colors: List.filled(ledCount, const Rgb(9, 8, 7)), speed: 0);
    expect(RgbState.fromJson(s.toJson()).toJson(), s.toJson());
  });

  test('findS20g acha o S20G mesmo fora de nvme0 e ignora outros SSDs', () {
    final root = Directory.systemTemp.createTempSync('s20g_sys');
    void disk(String n, String model, String ven, String dev) {
      Directory('${root.path}/$n/device').createSync(recursive: true);
      File('${root.path}/$n/model').writeAsStringSync('$model\n');
      File('${root.path}/$n/device/vendor').writeAsStringSync('$ven\n');
      File('${root.path}/$n/device/device').writeAsStringSync('$dev\n');
    }

    disk('nvme0', 'Samsung SSD 980', '0x144d', '0xa809');
    disk('nvme1', 'XPG SPECTRIX S20G', '0x10ec', '0x5765');
    disk('nvme2', 'XPG SPECTRIX S20G', '0x1234', '0x5765'); // controlador errado
    expect(findS20g(sysRoot: root.path)?.device, '/dev/nvme1');
    root.deleteSync(recursive: true);
    expect(findS20g(sysRoot: root.path), isNull);
  });
}

// ---------------------------------------------------------------------------
// Helper (processo real, em modo simulado).

/// O `flutter test` define FLUTTER_ROOT; usa o dart do próprio SDK, sem depender do PATH.
/// Sem ele (ou fora da raiz do projeto), os testes do helper são pulados em vez de falhar.
final String? _dart = () {
  final root = Platform.environment['FLUTTER_ROOT'];
  for (final p in [if (root != null) '$root/bin/dart', ...?Platform.environment['PATH']?.split(':').map((d) => '$d/dart')]) {
    if (File(p).existsSync()) return p;
  }
  return null;
}();
final _skipHelper = _dart == null
    ? 'dart não encontrado'
    : !File('bin/s20g_helper.dart').existsSync()
        ? 'rode a partir da raiz do projeto'
        : null;

Future<List<Map<String, Object?>>> _talk(List<int> input) async {
  final p = await Process.start(_dart!, ['run', 'bin/s20g_helper.dart', '--fake']);
  p.stdin.add(input);
  await p.stdin.close();
  final out = await p.stdout.transform(utf8.decoder).transform(const LineSplitter()).toList();
  expect(await p.exitCode, 0);
  return [for (final l in out) jsonDecode(l) as Map<String, Object?>];
}

void helperTests() {
  final colors = List.filled(8, [1, 2, 3]);
  test('helper responde uma linha por pedido, inclusive aos inválidos', () async {
    final r = await _talk([
      ...utf8.encode('{"cmd":"detect"}\nnão é json\n[1,2]\n'),
      0xff, 0xfe, 10, // bytes que não são UTF-8
      ...utf8.encode('{"cmd":"apply","state":{"effect":2,"colors":${jsonEncode(colors)}}}\n'),
      ...utf8.encode('{"cmd":"apply","state":{"effect":2,"colors":${jsonEncode(colors.sublist(1))}}}\n'),
      ...utf8.encode('{"cmd":"${'x' * 1000}"}\n'),
    ]);
    expect([for (final m in r) m['ok']], [true, false, false, false, true, false, false]);
    expect((r.last['error'] as String).length, lessThan(200));
  }, timeout: const Timeout(Duration(minutes: 2)), skip: _skipHelper);

  test('helper recusa argumentos desconhecidos e --apply com outro arquivo', () async {
    for (final args in [
      ['--bogus'],
      ['--apply', '/tmp/x'],
      ['--apply'],
    ]) {
      final r = await Process.run(_dart!, ['run', 'bin/s20g_helper.dart', '--fake', ...args]);
      expect(r.exitCode, 2, reason: '$args');
    }
  }, timeout: const Timeout(Duration(minutes: 2)), skip: _skipHelper);

  test('boot simulado lê S20G_STATE e falha limpo com estado inválido', () async {
    final dir = Directory.systemTemp.createTempSync('s20g_boot');
    final f = File('${dir.path}/s.json')..writeAsStringSync(jsonEncode({'effect': 0, 'colors': colors}));
    var r = await Process.run(_dart!, ['run', 'bin/s20g_helper.dart', '--fake', '--boot'],
        environment: {'S20G_STATE': f.path});
    expect(r.exitCode, 0, reason: '${r.stderr}');
    f.writeAsStringSync('{');
    r = await Process.run(_dart!, ['run', 'bin/s20g_helper.dart', '--fake', '--boot'],
        environment: {'S20G_STATE': f.path});
    expect(r.exitCode, 1);
    dir.deleteSync(recursive: true);
  }, timeout: const Timeout(Duration(minutes: 2)), skip: _skipHelper);
}
